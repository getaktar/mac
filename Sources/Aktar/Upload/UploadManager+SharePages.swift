import Foundation

/// What an upload's link is besides the file: its share page, and for an
/// encrypted upload the key.
struct ShareOutcome {
    let pageKey: String
    /// The file's own link (public, or presigned with the page's).
    let fileLink: URL
    /// The link's fragment (`k=...`), never sent to a shortener.
    let fragment: String?
    let keys: ShareEncryption.KeyMaterial?

    var isEncrypted: Bool { keys != nil }
}

/// Share pages, galleries and encrypted links in the upload pipeline
/// (docs/share-pages.md).
extension UploadManager {
    static let pageTemplate = SharePages.bundledTemplate()

    /// The page's language: the app's UI language.
    static var pageLanguage: String {
        Bundle.main.preferredLocalizations.first ?? "en"
    }

    // MARK: - What an upload gets

    /// Whether a job gets a share page of its own: a file (or a folder as
    /// a ZIP) uploaded by hand to a key Aktar makes, on a destination with
    /// Share Page on. Not a watched folder's file, a file of a group (it's
    /// in the gallery), a file request's, an exact key, or one sent by the
    /// local API or Shortcuts. Replace File keeps the page the upload had.
    func wantsOwnPage(_ job: UploadJob, destination: DestinationConfig) -> Bool {
        // A link copied before the upload finished already says.
        if let early = job.earlyLink { return early.pageKey != nil }
        // A limited upload never gets one (docs/aktar-edge.md, E2).
        if job.input.edgeLimit != nil || job.input.objectKey.map(EdgeLimits.isLimited) == true { return false }
        if job.input.replacing != nil { return replacedPageKey(of: job) != nil }
        if job.input.isNote { return destination.encryption == nil && destination.capabilities.sharePages }
        return destination.writesSharePages && job.input.watch == nil && job.input.group == nil
            && job.input.request == nil && job.input.objectKey == nil && job.input.folderKey == nil
            && !job.input.isUnattended && !job.isWaitedFor
    }

    /// The page a replaced upload had (not a gallery's, which isn't
    /// rewritten in v1).
    func replacedPageKey(of job: UploadJob) -> String? {
        guard let id = job.input.replacing?.recordID, let record = repository.record(id: id),
              let key = record.sharePageKey, !key.hasSuffix(".gallery.html"), !record.isEncrypted else { return nil }
        return key
    }

    /// The key an encrypted upload is sealed with, or nil when the upload
    /// isn't encrypted. A write to an exact key keeps the encryption of the
    /// upload it replaces (Replace File, a watched folder keeping its
    /// link); a new upload to an encrypted destination gets a new key,
    /// from the password typed for it, or in the link when nobody could be
    /// asked.
    func encryptionKeys(for job: UploadJob, destination: DestinationConfig) async -> ShareEncryption.KeyMaterial? {
        if let key = job.input.objectKey {
            let record = job.input.replacing?.recordID.flatMap { repository.record(id: $0) }
                ?? repository.records(key: key, destinationID: destination.id).max { $0.writtenAt < $1.writtenAt }
            guard let record, let encoded = record.encryptionKey,
                  let raw = ShareEncryption.base64URLDecoded(encoded), raw.count == ShareEncryption.keyLength else { return nil }
            return ShareEncryption.KeyMaterial(key: raw, salt: record.encryptionSalt.flatMap { ShareEncryption.data(hex: $0) })
        }
        guard destination.encryption != nil, job.input.folderKey == nil else { return nil }
        if let keys = job.encryptionKeys { return keys }
        let keys: ShareEncryption.KeyMaterial
        if destination.encryption == .password, let password = job.password, !password.isEmpty {
            keys = await Task.detached(priority: .userInitiated) { ShareEncryption.KeyMaterial.fromPassword(password) }.value
        } else {
            keys = .newLinkKey()
        }
        job.password = nil
        job.encryptionKeys = keys
        return keys
    }

    /// Asks for each file's password before files go to a destination that
    /// encrypts with one. A file whose prompt is cancelled (or left empty)
    /// isn't uploaded. Uploads nobody is there for get the key in the link.
    func askPasswords(_ inputs: [UploadInput], for destination: DestinationConfig) -> [(UploadInput, String?)] {
        guard destination.encryption == .password else { return inputs.map { ($0, nil) } }
        return inputs.compactMap { input in
            guard input.watch == nil, input.request == nil, !input.isUnattended,
                  input.objectKey == nil, input.folderKey == nil, input.replacing == nil else { return (input, nil) }
            guard let password = PasswordPrompt.ask(filename: input.originalFilename) else {
                TempFiles.removeIfOwned(input.fileURL)
                return nil
            }
            return (input, password)
        }
    }

    /// The `syntax` in an encrypted text file's metadata: its language,
    /// left out for plain text.
    nonisolated static func encryptedSyntax(_ filename: String) -> String? {
        let syntax = SharePages.syntax(forFilename: filename)
        return syntax == "text" ? nil : syntax
    }

    // MARK: - Links

    /// The link to `key`: its public URL, or a presigned one when the
    /// destination copies temporary links, with when it stops working.
    func link(toKey key: String, destination: DestinationConfig, provider: any StorageBackend) async throws -> (URL, Date?) {
        if let duration = destination.temporaryLink, let s3 = provider.s3(for: \.temporaryLinks),
           let signed = try? await s3.temporaryURL(for: key, expiresIn: duration.rawValue) {
            return (signed, Date.now.addingTimeInterval(TimeInterval(duration.rawValue)))
        }
        guard let url = PublicURLResolver.resolve(baseURL: destination.publicBaseURL, objectKey: key) else {
            throw StorageError.invalidPublicBaseURL
        }
        return (url, nil)
    }

    /// What's copied for an upload with a share page: the page link as
    /// "Copy as" says (images, videos and audio embed the file), or for an
    /// encrypted one always the plain link, with its key after any short
    /// link.
    /// `copied` picks the page's or the file's link (`CopiedLink`); an
    /// encrypted file only opens through its page, so that's always it.
    func shareText(link: URL, shortURL: URL?, filename: String, destination: DestinationConfig, share: ShareOutcome, copied: CopiedLink = .best) -> String {
        if share.isEncrypted {
            return UploadRecord.appendingFragment(share.fragment, to: copied.shortens ? shortURL ?? link : link).absoluteString
        }
        let chosen = copied.choose(link: link, shortURL: shortURL, fileURL: share.fileLink)
        return OutputFormatter.format(
            publicURL: chosen.link,
            shortURL: chosen.shortURL,
            mode: outputMode(for: destination),
            filename: filename,
            customTemplate: customTemplate,
            fileURL: chosen.fileURL
        )
    }

    // MARK: - Writing pages

    /// The `expires` of a page: the earliest of Delete after and a
    /// temporary link running out.
    static func pageExpiry(_ dates: [Date?]) -> Date? {
        dates.compactMap { $0 }.min()
    }

    /// Every page goes through here, so each one written for a destination
    /// (file, gallery, text, encrypted, request, closed, Share Once) gets its
    /// look (`DestinationConfig.pageTheme`).
    func writePage(_ page: SharePage, key: String, provider: any StorageBackend, destination: DestinationConfig, cacheControl: String = SharePages.cacheControl) async throws {
        guard let template = Self.pageTemplate else {
            throw StorageError.unknown(String(localized: "The share page template is missing from Aktar."))
        }
        try await SharePagePublisher.write(page.styled(with: destination.pageTheme), key: key, provider: provider, template: template, cacheControl: cacheControl)
    }

    /// The page of one file (kind `file` or `text`), or of an encrypted one.
    func singlePage(
        filename: String,
        fileLink: URL,
        size: Int64,
        contentType: String,
        thumbnailLink: URL?,
        text: String?,
        expires: Date?,
        encrypted: (url: URL, size: Int64, password: Bool)?
    ) -> SharePage {
        if let encrypted {
            return SharePage(
                kind: .encrypted, lang: Self.pageLanguage, created: .now, expires: expires,
                encrypted: .init(url: encrypted.url.absoluteString, size: encrypted.size, password: encrypted.password)
            )
        }
        let type = SharePages.bareType(contentType)
        let thumb = thumbnailLink?.absoluteString
        let file = SharePage.File(
            name: filename, url: fileLink.absoluteString, size: size, type: type, thumb: thumb,
            ogImage: SharePages.ogImage(type: type, size: size, url: fileLink.absoluteString, thumb: thumb)
        )
        if let text {
            return SharePage(kind: .text, lang: Self.pageLanguage, created: .now, expires: expires, files: [file],
                             text: text, syntax: SharePages.syntax(forFilename: filename))
        }
        return SharePage(kind: .file, lang: Self.pageLanguage, created: .now, expires: expires, files: [file])
    }

    /// The link of the bucket thumbnail at `key` (presigned like the page
    /// on a temporary-link destination).
    func thumbnailLink(key: String?, destination: DestinationConfig, provider: any StorageBackend) async -> URL? {
        guard let key else { return nil }
        return try? await link(toKey: key, destination: destination, provider: provider).0
    }

    // MARK: - Galleries

    /// Writes a group's gallery once its last file is done and copies its
    /// one link. A group where only one file made it gets that file's own
    /// page instead; one where none did copies nothing.
    func finishGallery(_ group: UploadGroup, entries: [GalleryEntry], destination: DestinationConfig, action: UploadAction?) async {
        do {
            let provider = StorageBackends.make(config: destination, credentials: try KeychainService.load(for: destination.id))
            let entries = await galleries.notDeleted(entries, provider: provider)
            guard let first = entries.first else { return }
            // A guide stays a gallery (numbered, with its caption) even
            // when only one step made it.
            let guide = group.steps
            let single = entries.count == 1 && guide == nil
            let pageKey = single ? SharePages.pageKey(forFileKey: first.objectKey) : SharePages.galleryKey(forFirstFileKey: first.objectKey)
            let (files, bucketPageLink) = try await galleries.make(GalleryID(destinationID: destination.id, pageKey: pageKey), of: entries.compactMap(\.recordID)) {
                try await writeGroupPage(entries, key: pageKey, isSingle: single, guide: guide, destination: destination, provider: provider)
            }
            // Undo's deletes take the page along.
            if action?.isUndoing == true { return }
            let feedbackOn = turnOnEdgeFeedback(kind: single ? .file : .gallery, pageKey: pageKey, destination: destination)
            let pageLink = edgeFeedbackLink(bucketPageLink, pageKey: pageKey, destination: destination, commentsOn: feedbackOn)
            let title = guide?.title ?? (single ? first.name : "\(first.name) +\(entries.count - 1)")
            let text: String
            if let guide, guide.copyMarkdown {
                text = guide.markdown(pageLink: pageLink.absoluteString, files: entries.indices.map { (entries[$0].position, files[$0].url) })
            } else if single {
                text = OutputFormatter.format(publicURL: pageLink, mode: outputMode(for: destination), filename: first.name,
                                              customTemplate: customTemplate, fileURL: URL(string: files[0].url))
            } else {
                text = OutputFormatter.formatGallery(link: pageLink, title: title, mode: outputMode(for: destination))
            }
            if let action { copy(text, in: action) } else { ClipboardService.copy(text) }
            if showsSuccessNotifications {
                let identifier = "aktar.upload.group.\(group.id.uuidString)"
                let summary = guide != nil ? title : entries.count == group.count
                    ? String(localized: "\(group.name) (\(group.count) files)")
                    : String(localized: "\(group.name) (\(entries.count) of \(group.count) files)")
                NotificationService.notifyUploadSucceeded(filename: single ? first.name : summary, identifier: identifier, actionID: action?.id)
                action?.notificationIDs.insert(identifier)
            }
            if let action { extendUndo(action) }
            closePanelIfWanted()
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            NotificationService.notifySharePageFailed(filename: group.name, reason: reason)
        }
    }

    /// The page of a group's files, noted on their history entries: what
    /// it lists, and its link.
    private func writeGroupPage(
        _ entries: [GalleryEntry], key pageKey: String, isSingle: Bool, guide: StepsGuide?,
        destination: DestinationConfig, provider: any StorageBackend
    ) async throws -> (files: [SharePage.File], link: URL) {
        var files: [SharePage.File] = []
        var expiries: [Date?] = []
        for entry in entries {
            let (url, signedUntil) = try await link(toKey: entry.objectKey, destination: destination, provider: provider)
            let thumb = await thumbnailLink(key: entry.thumbnailKey, destination: destination, provider: provider)?.absoluteString
            files.append(SharePage.File(
                name: entry.name, url: url.absoluteString, size: entry.size, type: entry.type, thumb: thumb,
                ogImage: SharePages.ogImage(type: entry.type, size: entry.size, url: url.absoluteString, thumb: thumb),
                note: guide?.note(at: entry.position)
            ))
            expiries.append(entry.expiresAt)
            expiries.append(signedUntil)
        }
        let (pageLink, pageSignedUntil) = try await link(toKey: pageKey, destination: destination, provider: provider)
        expiries.append(pageSignedUntil)
        var page = SharePage(
            kind: isSingle ? .file : .gallery, lang: Self.pageLanguage, created: .now,
            expires: Self.pageExpiry(expiries), files: files
        )
        if let guide {
            page.title = guide.title
            page.steps = true
        }
        try await writePage(page, key: pageKey, provider: provider, destination: destination)
        for entry in entries {
            guard let id = entry.recordID, let record = repository.record(id: id) else { continue }
            // A reused upload keeps its own link; it only notes that the
            // gallery lists it too.
            if entry.isNew { record.sharePageKey = pageKey }
            if !isSingle { record.markShown(in: GalleryID(destinationID: destination.id, pageKey: pageKey), isMember: false) }
        }
        try? repository.modelContext.save()
        return (files, pageLink)
    }

    /// What the galleries need of the upload manager (`GalleryKeeper`).
    func makeGalleryKeeper() -> GalleryKeeper {
        GalleryKeeper(context: repository.modelContext, library: repository.library, around: .init(
            destination: { [weak self] id in self?.destinationStore.destination(id: id) },
            provider: { destination in
                (try? KeychainService.load(for: destination.id)).map { StorageBackends.make(config: destination, credentials: $0) }
            },
            link: { [weak self] key, host in
                guard let self else { throw CancellationError() }
                return try await link(toKey: key, destination: host.config, provider: host.provider).0
            },
            purge: { [weak self] pageKey, host, title in
                guard let credentials = try? KeychainService.load(for: host.config.id) else { return }
                await self?.purgePage(pageKey, destination: host.config, credentials: credentials, filename: title)
            },
            template: Self.pageTemplate,
            language: Self.pageLanguage
        ))
    }

    // MARK: - Deleting pages

    /// After an upload's file was deleted: its page goes too, unless
    /// another history entry still points at it. A page that's already gone
    /// is fine. A gallery isn't its file's alone: see `GalleryKeeper`.
    func deletePageIfUnused(of record: UploadRecord, provider: any StorageBackend) async {
        guard let key = record.sharePageKey, !SharePages.isGalleryKey(key) else { return }
        let others = repository.records(sharePageKey: key, destinationID: record.destinationID).filter { $0.id != record.id }
        await SharePagePublisher.delete(pageKey: key, stillUsed: !others.isEmpty, provider: provider)
        if record.sharePageClosed == true {
            await SharePagePublisher.delete(pageKey: SharePages.closedKey(of: key), stillUsed: !others.isEmpty, provider: provider)
        }
    }

    // MARK: - Closing a page's link

    enum PageLinkError: LocalizedError {
        case noDestination
        case originalGone
        var errorDescription: String? {
            switch self {
            case .noDestination: String(localized: "This upload's destination was removed.")
            case .originalGone: String(localized: "The original page is gone, so this link can't be reopened.")
            }
        }
    }

    /// Close Link (docs/share-pages.md, "Closing a page's link"): the page
    /// moves aside to `<pageKey>.closed` and a closed page takes its place,
    /// for every record that shares the page.
    func closePageLink(_ record: UploadRecord) async throws {
        guard let pageKey = record.sharePageKey, record.sharePageClosed != true else { return }
        // Its own id: a synced upload's destination can have another one here.
        let destinationID = record.destinationID
        let (destination, credentials, provider) = try pageContext(record)
        try await galleries.exclusively(GalleryID(destinationID: destinationID, pageKey: pageKey)) {
            // Closed twice, the closed page would be the one kept aside.
            guard pageWriteKey(pageKey, destinationID: destinationID) == pageKey else { return }
            try await provider.copy(from: pageKey, to: SharePages.closedKey(of: pageKey))
            let page = SharePage(kind: .closed, lang: Self.pageLanguage, created: .now, expires: nil)
            try await writePage(page, key: pageKey, provider: provider, destination: destination)
            setPageClosed(pageKey: pageKey, destinationID: destinationID, closed: true)
        }
        await purgePage(pageKey, destination: destination, credentials: credentials, filename: record.localFilename)
    }

    /// Reopen Link: the page saved aside goes back over the closed one.
    func reopenPageLink(_ record: UploadRecord) async throws {
        guard let pageKey = record.sharePageKey, record.sharePageClosed == true else { return }
        let destinationID = record.destinationID
        let (destination, credentials, provider) = try pageContext(record)
        let closedKey = SharePages.closedKey(of: pageKey)
        try await galleries.exclusively(GalleryID(destinationID: destinationID, pageKey: pageKey)) {
            guard pageWriteKey(pageKey, destinationID: destinationID) == closedKey else { return }
            guard try await provider.objectExists(key: closedKey) else { throw PageLinkError.originalGone }
            try await provider.copy(from: closedKey, to: pageKey)
            try? await provider.delete(objectKey: closedKey)
            setPageClosed(pageKey: pageKey, destinationID: destinationID, closed: false)
        }
        await purgePage(pageKey, destination: destination, credentials: credentials, filename: record.localFilename)
    }

    /// Where a page is written now: aside while its link is closed.
    func pageWriteKey(_ pageKey: String, destinationID: UUID) -> String {
        let closed = repository.records(sharePageKey: pageKey, destinationID: destinationID).contains { $0.sharePageClosed == true }
        return closed ? SharePages.closedKey(of: pageKey) : pageKey
    }

    private func pageContext(_ record: UploadRecord) throws -> (DestinationConfig, StorageCredentials, any StorageBackend) {
        guard let destination = destinationStore.destination(for: record),
              let credentials = try? KeychainService.load(for: destination.id) else { throw PageLinkError.noDestination }
        return (destination, credentials, StorageBackends.make(config: destination, credentials: credentials))
    }

    /// Uploads in the trash too: restored, their link is as the page's.
    func setPageClosed(pageKey: String, destinationID: UUID, closed: Bool) {
        let trashed = repository.trashedRecords(destinationID: destinationID).filter { $0.sharePageKey == pageKey }
        for record in repository.records(sharePageKey: pageKey, destinationID: destinationID) + trashed {
            record.sharePageClosed = closed ? true : nil
        }
        repository.save()
    }

    func purgePage(_ pageKey: String, destination: DestinationConfig, credentials: StorageCredentials, filename: String) async {
        guard CloudflarePurge.isSetUp(destination, credentials: credentials),
              let zone = destination.cloudflareZoneId, let token = credentials.cloudflareToken,
              let url = PublicURLResolver.resolve(baseURL: destination.publicBaseURL, objectKey: pageKey) else { return }
        do {
            try await CloudflarePurge.purge(urls: [url], zoneID: zone, token: token)
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            NotificationService.notifyPurgeFailed(filename: filename, reason: reason)
        }
    }
}

// MARK: - A page for an upload made without one (local API)

extension UploadManager {
    enum SharePageError: LocalizedError {
        case notAllowed
        case encrypted
        /// A limited upload (docs/aktar-edge.md, E2); only the local API
        /// asks, so its message isn't translated.
        case downloadLimit

        var errorDescription: String? {
            switch self {
            case .notAllowed: String(localized: "This upload\u{2019}s destination can\u{2019}t hold share pages.")
            case .encrypted: String(localized: "An encrypted upload already opens through its own page.")
            case .downloadLimit: EdgeLocalAPI.noSharePage
            }
        }
    }

    /// The upload's share page: the one it has, or one written now next to
    /// the file (docs/screen-recording.md, part 4). `created` says which.
    func ensureSharePage(for record: UploadRecord) async throws -> (url: URL, created: Bool) {
        if EdgeLocalAPI.sharePageProblem(objectKey: record.objectKey, edgeLimit: record.edgeLimit) != nil { throw SharePageError.downloadLimit }
        if let existing = record.sharePageURL { return (existing, false) }
        guard !record.isEncrypted else { throw SharePageError.encrypted }
        guard let destination = destinationStore.destination(id: record.destinationID),
              destination.capabilities.sharePages, destination.encryption == nil else { throw SharePageError.notAllowed }
        let provider = StorageBackends.make(config: destination, credentials: try KeychainService.load(for: destination.id))
        let (fileLink, signedUntil) = try await link(toKey: record.objectKey, destination: destination, provider: provider)
        let thumbnail = record.thumbnailURL.flatMap(URL.init(string:))
        let page = singlePage(
            filename: record.localFilename, fileLink: fileLink, size: Int64(record.byteSize), contentType: record.mimeType,
            thumbnailLink: thumbnail, text: nil, expires: Self.pageExpiry([record.expiresAt, signedUntil]), encrypted: nil
        )
        let pageKey = SharePages.pageKey(forFileKey: record.objectKey)
        try await writePage(page, key: pageKey, provider: provider, destination: destination)
        let feedbackOn = turnOnEdgeFeedback(kind: page.kind, pageKey: pageKey, destination: destination)
        record.sharePageKey = pageKey
        repository.save()
        guard let url = record.sharePageURL else { throw StorageError.invalidPublicBaseURL }
        return (edgeFeedbackLink(url, pageKey: pageKey, destination: destination, commentsOn: feedbackOn), true)
    }
}

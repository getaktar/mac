import KeyboardShortcuts
import SwiftUI

struct DestinationFormView: View {
    var existing: DestinationConfig?
    var onSave: (DestinationConfig, StorageCredentials) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    @State private var preset: ProviderPreset
    @State private var name: String
    @State private var accountID: String
    @State private var endpoint: String
    /// The S3-compatible service picked under Other S3-Compatible.
    @State private var s3Provider: String?
    /// The public URL the picked service last filled in: while the field
    /// still holds it, a new bucket or region fills it in again.
    @State private var autoPublicURL: String?
    @State private var region: String
    @State private var accessKeyId: String = ""
    @State private var secretAccessKey: String = ""
    @State private var bucket: String
    @State private var publicBaseURL: String
    @State private var objectPathTemplate: String
    /// Nil follows Settings > Output.
    @State private var outputMode: OutputMode?
    @State private var expiryDays: Int
    @State private var temporaryLink: TemporaryLinkDuration?
    /// 30 or 365 with Aktar Edge (docs/aktar-edge.md, E3); saved in the
    /// destination's `edge` with `temporaryLink` at 7 days as the fallback.
    @State private var edgeLinkDays: Int?
    @State private var copiedLink: CopiedLink
    @State private var imageMetadata: ImageMetadataPolicy
    @State private var folderUpload: FolderUploadMode
    @State private var imageFormat: ImageProcessing.Format
    @State private var videoFormat: VideoProcessing.Format
    @State private var audioFormat: AudioProcessing.Format
    @State private var imageQuality: Int?
    @State private var imageMaxLongEdge: Int?
    /// docs/watermark.md: off, text or a logo kept on this Mac.
    @State private var watermarkKind: WatermarkKind
    @State private var watermarkText: String
    @State private var watermarkPosition: Watermark.Position
    @State private var watermarkOpacity: Int
    @State private var watermarkScale: Int
    @State private var watermarkLogo: NSImage?
    @State private var watermarkError: String?
    @State private var thumbnailMode: ThumbnailMode
    @State private var useForKinds: Set<FileRouting.Kind>
    @State private var useForExtensions: String
    @State private var shortCache: Bool
    @State private var cloudflareZoneId: String
    /// A token typed here; empty keeps the saved one.
    @State private var cloudflareToken = ""
    private let hasSavedCloudflareToken: Bool
    @State private var purgeCheck: PurgeCheck?
    @State private var hooks: [WatchHook]
    @State private var beforeUploadScript: String?
    @State private var sharePage: Bool
    /// Deleted files go to the bucket's trash first (docs/trash.md).
    @State private var trash: Bool
    /// A custom uploader's request and answer (docs/custom-uploaders.md).
    @State private var httpUploader: HTTPUploader
    @State private var encryption: ShareEncryption.Mode?
    @State private var pageLook: PageLookFormState
    @State private var shortLinks: ShortLinkFormState
    /// The provider of the short link token saved for this destination.
    private let savedShortLinkProvider: String?
    /// The note suggesting {short} for a domain of the user's own was
    /// closed for this destination.
    @State private var cleanURLSuggestionDismissed: Bool

    private enum PurgeCheck: Equatable {
        case checking
        case passed
        case failed(String)
    }
    @State private var thumbnailPrefix: String
    /// Saving stopped to ask what happens to the thumbnails already in
    /// the bucket's old thumbnail folder.
    @State private var isConfirmingThumbnailCleanup = false
    @State private var testResult: ConnectionResult?
    /// Edit as JSON: the custom uploader's request and answer as text.
    @State private var uploaderJSON: UploaderJSON?
    @State private var uploaderImportError: String?
    /// Why the test couldn't reach the bucket at all.
    @State private var testError: String?
    /// Check Bucket (docs/checks-and-extras.md, part 3): the open sheet,
    /// and whether a new destination's first good Test Connection offered it.
    @State private var bucketCheck: BucketCheckRequest?
    @State private var offersBucketCheck = false
    @State private var offeredBucketCheck = false
    @State private var isTesting = false
    /// The durations whose rule the bucket has, as last checked here.
    @State private var expiryDurations: [Int]
    /// The saved destination's durations when the form opened.
    private let initialExpiryDurations: [Int]
    private var expiryRulesActive: Bool { !expiryDurations.isEmpty }
    /// Durations an older version didn't set up on this bucket.
    private var missingExpiryDurations: [Int] {
        expiryRulesActive ? UploadExpiry.options.filter { !expiryDurations.contains($0) } : []
    }
    @State private var expiryRulesError: String?
    /// The bucket refused the rules, as opposed to the keys not loading.
    @State private var expiryRulesRefused = false
    @State private var isSettingUpExpiry = false
    /// Set once the rules were checked, set up or turned off here, so saving
    /// records that result instead of guessing from what was edited.
    @State private var checkedExpiryRules = false
    /// The bucket that result is about: the connection fields can still
    /// change afterwards, and a result about another bucket must not be
    /// saved for this one.
    @State private var checkedConnection: Connection?
    @State private var isConfirmingExpiryOff = false
    /// `tmp/{N}d/` folders that already hold files, while confirming set up.
    @State private var prefixesInUse: [String]?
    /// Stays the same for a new destination, so a result recorded before it
    /// was saved still belongs to it.
    @State private var destinationID: UUID
    /// SFTP: signing in with a password or a private key; both are kept in
    /// `secretAccessKey`.
    @State private var sftpSignIn: SFTPSignIn
    /// SFTP: a passphrase typed here; empty keeps the saved one.
    @State private var keyPassphrase = ""
    /// SFTP: what's known of the key in `secretAccessKey` (or the saved
    /// one), for the form to show instead of the key itself.
    @State private var keyStatus: String?
    /// SFTP: the server key the last Test Connection saw, saved with the
    /// destination.
    @State private var testedHostKey: String?
    /// SFTP: Test Connection found another key than the stored one.
    @State private var hostKeyChange: SFTPHostKeyChanged?
    /// The settings of docs/more-destinations.md's presets.
    @State private var more: MoreDestinationsFormState
    /// docs/mirror-destinations.md: "Also Copy To" and "If an Upload Fails, Use".
    @State private var mirrors: [UUID]
    @State private var fallback: UUID?
    /// FTPS: Test Connection met a certificate to trust (or a changed one).
    @State private var certificateQuestion: FTPCertificateQuestion?

    enum SFTPSignIn: Hashable {
        case password
        case privateKey
    }

    /// `prefill`: a new destination's fields, from an import (the token in
    /// `prefillToken`); `existing` stays nil, so it's saved as a new one.
    /// `initialPreset`: the provider picked in `ProviderPickerView` for a
    /// new destination.
    init(existing: DestinationConfig?, prefill: DestinationConfig? = nil, prefillToken: String = "", initialPreset: ProviderPreset? = nil, onSave: @escaping (DestinationConfig, StorageCredentials) -> Void) {
        let seed = existing ?? prefill
        self.existing = existing
        self.onSave = onSave
        _preset = State(initialValue: seed?.preset ?? initialPreset ?? .cloudflareR2)
        _name = State(initialValue: seed?.name ?? "")
        _accountID = State(initialValue: seed?.accountID ?? "")
        _endpoint = State(initialValue: seed?.endpoint ?? "")
        _s3Provider = State(initialValue: seed?.preset == .customS3 ? seed?.s3Provider : nil)
        _region = State(initialValue: seed?.region ?? (initialPreset ?? .cloudflareR2).defaultRegion)
        _bucket = State(initialValue: seed?.bucket ?? "")
        _publicBaseURL = State(initialValue: seed?.publicBaseURL ?? "")
        _objectPathTemplate = State(initialValue: seed?.objectPathTemplate ?? DestinationConfig.defaultObjectPathTemplate)
        _outputMode = State(initialValue: seed?.outputMode)
        _temporaryLink = State(initialValue: seed?.temporaryLink)
        _edgeLinkDays = State(initialValue: seed?.edge?.linkDays)
        _copiedLink = State(initialValue: seed?.copiedLink ?? .best)
        _imageMetadata = State(initialValue: seed?.imageMetadata ?? .default)
        _folderUpload = State(initialValue: seed?.folderUpload ?? .default)
        _imageFormat = State(initialValue: seed?.imageProcessing?.format ?? .original)
        _videoFormat = State(initialValue: seed?.videoProcessing?.format ?? .original)
        _audioFormat = State(initialValue: seed?.audioProcessing?.format ?? .original)
        _imageQuality = State(initialValue: seed?.imageProcessing?.quality)
        _imageMaxLongEdge = State(initialValue: seed?.imageProcessing?.maxLongEdge)
        let watermark = seed?.imageProcessing?.watermark
        _watermarkKind = State(initialValue: watermark?.logo == true ? .logo : watermark?.cleanText != nil ? .text : .off)
        _watermarkText = State(initialValue: watermark?.text ?? "")
        _watermarkPosition = State(initialValue: watermark?.position ?? .bottomRight)
        _watermarkOpacity = State(initialValue: watermark?.opacity ?? 50)
        _watermarkScale = State(initialValue: watermark?.scale ?? 20)
        _watermarkLogo = State(initialValue: existing.flatMap { NSImage(contentsOf: WatermarkLogo.url(for: $0.id)) })
        _thumbnailMode = State(initialValue: seed?.thumbnailMode ?? .default)
        _useForKinds = State(initialValue: Set(seed?.useFor?.kinds ?? []))
        _useForExtensions = State(initialValue: (seed?.useFor?.extensions ?? []).joined(separator: ", "))
        _shortCache = State(initialValue: seed?.shortCache ?? false)
        _cloudflareZoneId = State(initialValue: seed?.cloudflareZoneId ?? "")
        _hooks = State(initialValue: seed?.hooks ?? [])
        _beforeUploadScript = State(initialValue: seed?.beforeUploadScript)
        _sharePage = State(initialValue: seed?.sharePage ?? false)
        _trash = State(initialValue: seed?.usesTrash ?? true)
        _httpUploader = State(initialValue: seed?.httpUploader ?? {
            var uploader = HTTPUploader()
            uploader.source = .manual
            return uploader
        }())
        _encryption = State(initialValue: seed?.encryption)
        _pageLook = State(initialValue: PageLookFormState(seed?.pageTheme))
        _shortLinks = State(initialValue: ShortLinkFormState(seed?.shortLinks))
        let hasShortLinkToken = existing.flatMap { try? KeychainService.load(for: $0.id).shortLinkToken }.map { !$0.isEmpty } ?? false
        savedShortLinkProvider = hasShortLinkToken ? seed?.shortLinks?.providerId : nil
        hasSavedCloudflareToken = existing.flatMap { try? KeychainService.load(for: $0.id).cloudflareToken }.map { !$0.isEmpty } ?? false
        _thumbnailPrefix = State(initialValue: ThumbnailKeys.normalizedPrefix(seed?.thumbnailPrefix) ?? ThumbnailKeys.defaultPrefix)
        _expiryDays = State(initialValue: seed?.expiryDays ?? UserDefaults.standard.integer(forKey: UploadExpiry.defaultsKey))
        let id = seed?.id ?? UUID()
        _destinationID = State(initialValue: id)
        if existing == nil, !prefillToken.isEmpty { _secretAccessKey = State(initialValue: prefillToken) }
        _cleanURLSuggestionDismissed = State(initialValue: UserDefaults.standard.bool(forKey: Self.cleanURLSuggestionKey(id)))
        _more = State(initialValue: MoreDestinationsFormState(seed))
        // Local ids: an import's prefill never brings any.
        _mirrors = State(initialValue: existing?.mirrors ?? [])
        _fallback = State(initialValue: existing?.fallback)
        initialExpiryDurations = existing.map { ExpiryRuleStore.shared.durations($0.id) } ?? []
        _expiryDurations = State(initialValue: initialExpiryDurations)
        let savedSecret = existing.map { $0.kind == .sftp || $0.kind == .scp } == true ? existing.flatMap { try? KeychainService.load(for: $0.id).secretAccessKey } : nil
        let savedKey = savedSecret.map(SSHPrivateKey.looksLikeKey) ?? false
        _sftpSignIn = State(initialValue: savedKey ? .privateKey : .password)
        _keyStatus = State(initialValue: savedKey ? String(localized: "Saved key (unchanged)") : nil)
    }

    /// The form's two halves (the design's Essentials / Advanced): the
    /// connection, and every option, one section at a time.
    enum Tab: Hashable {
        case essentials
        case advanced
    }

    /// Advanced, in the order of its list.
    enum AdvancedSection: String, CaseIterable, Identifiable {
        case objectPath, uploadDefaults, useFor, copies, encryption, shortcut, replacing
        case beforeUpload, afterUpload, watermark, pageLook, shortLinks, processing, edge

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .objectPath: "Object Path"
            case .uploadDefaults: "Upload Defaults"
            case .useFor: "Use For"
            case .copies: "Copies and Fallback"
            case .encryption: "Encryption"
            case .shortcut: "Keyboard Shortcut"
            case .replacing: "Replacing Files"
            case .beforeUpload: "Before Upload"
            case .afterUpload: "After Upload"
            case .watermark: "Watermark"
            case .pageLook: "Page Look"
            case .shortLinks: "Short Links"
            case .processing: "Processing"
            case .edge: "Aktar Edge"
            }
        }
    }

    @State private var tab: Tab = .essentials
    @State private var advancedSection: AdvancedSection = .objectPath

    var body: some View {
        VStack(spacing: 0) {
            formHeader

            Divider()

            Group {
                switch tab {
                case .essentials: essentialsForm
                case .advanced: advancedForm
                }
            }
            .sheet(item: $uploaderJSON) { draft in
                UploaderJSONEditor(text: draft.text) { text in
                    try applyUploaderJSON(text)
                }
            }
            .alert("Couldn\u{2019}t import the uploader", isPresented: Binding(get: { uploaderImportError != nil }, set: { if !$0 { uploaderImportError = nil } })) {
                Button("OK") { uploaderImportError = nil }
            } message: {
                Text(verbatim: uploaderImportError ?? "")
            }
            .sheet(item: $bucketCheck) { request in
                BucketCheckView(config: request.config, credentials: request.credentials) {
                    await setUpExpiryRules()
                }
            }
            .onChange(of: endpoint) { connectionEdited() }
            .onChange(of: region) { connectionEdited() }
            .onChange(of: bucket) { connectionEdited() }

            Divider()

            HStack {
                Button(isTesting ? LocalizedStringKey("Testing…") : LocalizedStringKey("Test Connection")) {
                    Task {
                        tab = .essentials
                        await testConnection()
                    }
                }
                .disabled(isTesting || !canTest)

                if preset.kind == .s3 {
                    Button("Check Bucket") { openBucketCheck() }
                        .disabled(isTesting || !canCheckBucket)
                }

                Spacer()

                Button("Cancel") {
                    // A shortcut recorded for a destination that's never saved.
                    if existing == nil { KeyboardShortcuts.reset(.uploadToDestination(destinationID)) }
                    dismiss()
                }
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 520, height: 580)
        // Move and Keep Links, opened from this form, takes the public
        // address away when it finishes: Save mustn't put it back.
        .onChange(of: storedLinkSettings) { old, new in
            guard let old, let new, old != new else { return }
            publicBaseURL = new.publicBaseURL
            temporaryLink = new.temporaryLink
        }
    }

    private struct StoredLinkSettings: Equatable {
        var publicBaseURL: String
        var temporaryLink: TemporaryLinkDuration?
    }

    /// The saved destination's address and link setting, as the store has them now.
    private var storedLinkSettings: StoredLinkSettings? {
        appState.destinationStore.destinations.first { $0.id == destinationID }
            .map { StoredLinkSettings(publicBaseURL: $0.publicBaseURL, temporaryLink: $0.temporaryLink) }
    }

    /// The provider tile, the destination's name and Essentials / Advanced.
    private var formHeader: some View {
        HStack(spacing: 10) {
            ProviderTile(preset: preset, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Group {
                    if !name.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text(verbatim: name)
                    } else {
                        Text(existing == nil ? LocalizedStringKey("Add Destination") : LocalizedStringKey("Edit Destination"))
                    }
                }
                .font(AktarFont.Sheet.title)
                .lineLimit(1)
                Text(verbatim: headerSubtitle)
                    .font(AktarFont.Sheet.small)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Picker("", selection: $tab) {
                Text("Essentials").tag(Tab.essentials)
                Text("Advanced").tag(Tab.advanced)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// "Cloudflare R2 · default destination".
    private var headerSubtitle: String {
        let provider = more.uploadProvider.flatMap { UploadProviders.find($0)?.name }
            ?? (preset == .customS3 ? pickedProvider?.name : nil)
            ?? preset.displayName
        return isDefaultNow ? "\(provider) \u{00B7} \(String(localized: "default destination"))" : provider
    }

    /// Whether the saved destination is the default now: Move and Keep
    /// Links, run from this form, can hand that role to its target.
    private var isDefaultNow: Bool {
        appState.destinationStore.destinations.first { $0.id == destinationID }?.isDefault ?? existing?.isDefault ?? false
    }

    /// Provider, name, the connection and the keys, the public address and
    /// the connection test: all a destination needs to work.
    private var essentialsForm: some View {
        Form {
            Section {
                Picker("Provider", selection: $preset) {
                    ForEach(pickablePresets) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                .onChange(of: preset) { _, newValue in
                    region = newValue.defaultRegion
                    connectionEdited()
                }

                TextField("Profile Name", text: $name, prompt: Text("Production Files"))
            }

            switch preset.kind {
            case .webdav where preset == .nextcloud:
                moreConnectionSection
            case .webdav: webdavConnectionSection
            case .sftp, .scp: sftpConnectionSection
            case .s3: s3ConnectionSections
            case .ftp, .github, .immich, .pcloud, .local:
                moreConnectionSection
            case .http:
                if let provider = UploadProviders.find(more.uploadProvider) {
                    UploadProviderSection(provider: provider, token: $secretAccessKey, hasSavedToken: existing?.kind == .http) {
                        more.uploadProvider = nil
                    }
                } else {
                    if existing == nil, !UploadProviders.all.isEmpty {
                        Section {
                            Picker("From a service", selection: Binding(get: { more.uploadProvider }, set: { pickUploadProvider($0) })) {
                                Text("None").tag(String?.none)
                                ForEach(UploadProviders.all) { provider in
                                    Text(verbatim: provider.name).tag(String?.some(provider.id))
                                }
                            }
                        }
                    }
                    Section {
                        HStack {
                            Label("ShareX (.sxcu), PicGo or uPic settings", systemImage: "doc.text")
                            Spacer()
                            Button("Import\u{2026}") { importUploaderSettings() }
                            Button("Edit as JSON") { uploaderJSON = UploaderJSON(text: uploaderJSONText()) }
                        }
                    }
                    CustomUploaderFormSection(
                        uploader: $httpUploader,
                        endpoint: $endpoint,
                        token: $secretAccessKey,
                        hasSavedToken: existing?.kind == .http
                    )
                }
            }

            // A custom uploader's links come from the server's answer,
            // pCloud's from pCloud, Nextcloud's from its shares.
            if more.showsPublicBaseURL(preset: preset) {
                publicLinkSection
            }

            if let hostKeyChange {
                hostKeyChangeSection(hostKeyChange)
            }
            if let certificateQuestion {
                certificateSection(certificateQuestion)
            }
            ConnectionTestSection(result: testResult, error: testError, kind: preset.kind, showsUntested: !isTesting, capabilities: capabilities)
            if offersBucketCheck, testResult != nil {
                Section {
                    HStack {
                        Text("Check the bucket for public listing, open CORS rules and missing cleanup rules?")
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Check Bucket") { openBucketCheck() }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    /// The Advanced sections this destination's storage has.
    private var advancedSections: [AdvancedSection] {
        AdvancedSection.allCases.filter { section in
            switch section {
            case .encryption: capabilities.sharePages
            case .pageLook: capabilities.sharePages || capabilities.fileRequests
            case .replacing: capabilities.keys
            // R2, and other S3-compatible kinds on a domain of their own (O4).
            case .edge: preset.kind == .s3
            default: true
            }
        }
    }

    /// The section list on the left (a dot where something differs from
    /// the default), the picked section on the right.
    private var advancedForm: some View {
        let sections = advancedSections
        let current = sections.contains(advancedSection) ? advancedSection : .objectPath
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                List(selection: Binding(get: { current }, set: { if let new = $0 { advancedSection = new } })) {
                    ForEach(sections) { section in
                        HStack(spacing: 6) {
                            Text(section.title)
                                .font(.system(size: 12))
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            if isChanged(section) {
                                Circle()
                                    .fill(AktarColor.signal)
                                    .frame(width: 6, height: 6)
                                    .accessibilityLabel(Text("Changed from default"))
                            }
                        }
                        .tag(section)
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                .frame(maxHeight: .infinity)
                // The note's space is kept out of the list, so its last
                // item (Aktar Edge) scrolls fully into view above it.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    HStack(spacing: 6) {
                        Circle().fill(AktarColor.signal).frame(width: 6, height: 6)
                        Text("Changed from default")
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
                    .background {
                        // Opaque, as the column looks: rows scroll under it.
                        ZStack {
                            Color(nsColor: .windowBackgroundColor)
                            Color(nsColor: .underPageBackgroundColor).opacity(0.5)
                        }
                    }
                }
            }
            .frame(width: 168)
            .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))

            Divider()

            Form {
                advancedContent(current)
            }
            .formStyle(.grouped)
            .id(current)
        }
    }

    @ViewBuilder
    private func advancedContent(_ section: AdvancedSection) -> some View {
        switch section {
        case .objectPath:
            objectPathSection
        case .uploadDefaults:
            // Lifecycle rules are S3's; another kind has no Delete after.
            if capabilities.expiryRules {
                autoDeleteSection
            }
            uploadDefaultsSection
            if capabilities.keys, capabilities.list, capabilities.keyLinks, capabilities.copy || capabilities.rename {
                trashSection
            }
        case .useFor:
            useForSection
        case .copies:
            copiesSection
        case .encryption:
            encryptionSection
        case .shortcut:
            shortcutSection
        case .replacing:
            replacingSection
        case .beforeUpload:
            beforeUploadSection
        case .afterUpload:
            afterUploadSection
        case .watermark:
            watermarkSection
        case .pageLook:
            if capabilities.sharePages {
                sharingSection
            }
            // Share pages, encrypted links and request pages all use it.
            PageLookFormSection(state: $pageLook)
        case .shortLinks:
            ShortLinksFormSection(state: $shortLinks, savedTokenProvider: savedShortLinkProvider) {
                existing.flatMap { try? KeychainService.load(for: $0.id).shortLinkToken }
            }
        case .processing:
            imageProcessingSection
            mediaProcessingSection
            thumbnailsSection
        case .edge:
            EdgeFormSection(destinationID: destinationID, isSaved: existing != nil)
        }
    }

    /// Whether a section holds something other than its default, for the
    /// dot in the list.
    private func isChanged(_ section: AdvancedSection) -> Bool {
        switch section {
        case .objectPath:
            return objectPathTemplate != DestinationConfig.defaultObjectPathTemplate
        case .uploadDefaults:
            return expiryDays != 0 || temporaryLink != nil || copiedLink != .best || outputMode != nil
                || imageMetadata != .default || folderUpload != .default || !trash
        case .useFor:
            return !useForKinds.isEmpty || !useForExtensions.trimmingCharacters(in: .whitespaces).isEmpty
        case .copies:
            return !mirrors.isEmpty || fallback != nil
        case .encryption:
            return encryption != nil
        case .shortcut:
            return KeyboardShortcuts.getShortcut(for: .uploadToDestination(destinationID)) != nil
        case .replacing:
            return shortCache || !cloudflareZoneId.isEmpty
        case .beforeUpload:
            return beforeUploadScript != nil
        case .afterUpload:
            return !hooks.isEmpty
        case .watermark:
            return watermarkKind != .off
        case .pageLook:
            return sharePage || pageLook != PageLookFormState(nil)
        case .shortLinks:
            return shortLinks.providerId != nil
        case .processing:
            return imageFormat != .original || imageQuality != nil || imageMaxLongEdge != nil
                || videoFormat != .original || audioFormat != .original || thumbnailMode != .default
        case .edge:
            return savedEdge != nil
        }
    }

    /// The bucket and the address links start with.
    private var publicLinkSection: some View {
        Section {
            if preset.kind == .s3 {
                TextField("Bucket", text: $bucket, prompt: Text("screenshots"))
                    .onChange(of: bucket) { if let provider = pickedProvider { fillPublicURL(provider) } }
            }
            TextField("Public Base URL", text: $publicBaseURL, prompt: Text("img.example.com"))
        } header: {
            Text(preset.kind == .s3 ? LocalizedStringKey("Bucket") : LocalizedStringKey("Public Link"))
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if isPublicBaseURLInvalid {
                    Text("Enter a web address, such as img.example.com or https://img.example.com.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Text(preset.kind == .s3
                    ? String(localized: "The domain files are served from, for example a custom domain or CDN in front of the bucket.")
                    : preset == .immich
                    ? String(localized: "The address shared links use, if it isn\u{2019}t the server\u{2019}s (Immich\u{2019}s External Domain). Empty uses the server.")
                    : preset == .localFolder
                    ? String(localized: "Optional: the web address this folder is served from. Without one, links point to the file on this Mac.")
                    : preset == .github
                    ? String(localized: "The address in front of the repository, such as GitHub Pages. A file\u{2019}s path in the repository is added to it.")
                    : preset.kind == .sftp
                    ? String(localized: "The web address a web server serves this folder from: SFTP itself has no links. A file\u{2019}s path in the folder is added to it for its link.")
                    : String(localized: "The web address this folder is served from. A file\u{2019}s path in the folder is added to it for its link."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var objectPathSection: some View {
        Section {
            LabeledContent("Object Path") {
                HStack(spacing: 6) {
                    TextField("Object Path", text: $objectPathTemplate)
                        .labelsHidden()
                    Menu("Presets") {
                        Button("Clean URL (Recommended)") { objectPathTemplate = DestinationConfig.cleanURLTemplate }
                        Button("Short with Date") { objectPathTemplate = DestinationConfig.defaultObjectPathTemplate }
                        Button("Original File Name") { objectPathTemplate = "{filename}.{ext}" }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
            if let host = cleanURLSuggestionHost {
                cleanURLSuggestion(host: host)
            }
        } header: {
            Text("Object Path")
        } footer: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Variables: {year} {month} {day} {date} {time} {filename} {uuid} {random} {short} {ext} {md5} {sha256} {folder} {subpath}")
                Text(verbatim: "{short}: ") + Text("a random 7-character code, such as A7kdP2x")
                Text(verbatim: "{md5}: ") + Text("MD5 of the file's contents")
                Text(verbatim: "{sha256}: ") + Text("SHA-256 of the file's contents")
                Text(verbatim: "{folder} {subpath}: ") + Text("the watched folder\u{2019}s name and the subfolders a file is in, for uploads from Watched Folders")
                Text("{short} makes links shorter, not private. For private sharing, keep the bucket private and copy temporary links.")
                    .padding(.top, 2)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    /// Endpoint, region and keys, for an S3 destination.
    @ViewBuilder
    private var s3ConnectionSections: some View {
        Section {
            if preset == .cloudflareR2 {
                TextField("Account ID", text: $accountID)
                    .onChange(of: accountID) { _, newValue in
                        endpoint = DestinationConfig.deriveR2Endpoint(accountID: newValue)
                    }
            } else {
                if preset == .customS3, !S3Providers.all.isEmpty {
                    Picker("Service", selection: Binding(get: { s3Provider }, set: { pickProvider($0) })) {
                        Text("Other").tag(String?.none)
                        Divider()
                        ForEach(S3Providers.all) { provider in
                            Text(verbatim: provider.name).tag(String?.some(provider.id))
                        }
                    }
                }
                TextField("Endpoint", text: $endpoint, prompt: Text("s3.example.com"))
            }
            if let provider = pickedProvider, !provider.regions.isEmpty {
                Picker("Region", selection: Binding(get: { region }, set: { pickRegion($0, of: provider) })) {
                    ForEach(provider.regions, id: \.self) { Text(verbatim: $0).tag($0) }
                    if !provider.regions.contains(region) { Text(verbatim: region).tag(region) }
                }
            } else {
                TextField("Region", text: $region)
            }
        } header: {
            Text("Connection")
        } footer: {
            if preset == .cloudflareR2 {
                Text(endpoint.isEmpty ? String(localized: "Endpoint is derived from the Account ID.") : endpoint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let provider = pickedProvider {
                VStack(alignment: .leading, spacing: 4) {
                    if provider.publicBuckets == "no" {
                        Text("\(provider.name) has no public buckets: set Link to a temporary link, or put a CDN in front and use its address as the Public Base URL.")
                    } else if provider.publicBuckets == "limited" {
                        Text("\(provider.name) lets only some accounts make buckets public; a temporary link works for every account.")
                    }
                    if !provider.lifecycle {
                        Text("\(provider.name) doesn\u{2019}t take lifecycle rules, so Delete after isn\u{2019}t available here.")
                    }
                    if let docs = URL(string: provider.docs) {
                        Link(String(localized: "\(provider.name) documentation"), destination: docs)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }

        Section {
            // Saved keys stay in the Keychain and aren't shown;
            // leaving both fields empty keeps them.
            TextField("Access Key ID", text: $accessKeyId, prompt: existing != nil ? Text("Unchanged") : nil)
            SecureField(
                "Secret Access Key",
                text: $secretAccessKey,
                prompt: existing != nil ? Text("Unchanged") : nil
            )
        } header: {
            Text("Credentials")
        }
    }

    /// The folder on a WebDAV server, with the user name and password that
    /// go with every request (docs/storage-backends.md, "WebDAV").
    @ViewBuilder
    private var webdavConnectionSection: some View {
        Section {
            TextField("Server URL", text: $endpoint, prompt: Text(verbatim: "https://cloud.example.com/remote.php/dav/files/me/aktar"))
        } header: {
            Text("Connection")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let serverURLProblem {
                    Text(serverURLProblem)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("The address of the folder uploads go into, with its path. For Nextcloud and ownCloud: https://your-server/remote.php/dav/files/your-user-name/folder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        Section("Credentials") {
            // Saved ones stay in the Keychain and aren't shown; leaving
            // both fields empty keeps them.
            TextField("User Name", text: $accessKeyId, prompt: existing != nil ? Text("Unchanged") : nil)
            SecureField("Password", text: $secretAccessKey, prompt: existing != nil ? Text("Unchanged") : nil)
        }
    }

    /// Why the typed Server URL (WebDAV) or Server (SFTP) can't be used,
    /// once there is one.
    private var serverURLProblem: String? {
        guard !endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        switch preset.kind {
        case .webdav where preset == .nextcloud: return nil
        case .webdav: return WebDAVBackend.problem(withServerURL: endpoint)
        case .sftp, .scp: return SFTPAddress.problem(with: endpoint)
        case .ftp: return FTPBackend.problem(withEndpoint: endpoint, tls: preset == .ftps ? ((more.ftpsMode == .implicit) ? .implicit : .explicit) : .none)
        case .http: return httpUploader.endpointProblem(endpoint) ?? httpUploader.problem()?.localizedDescription
        case .immich:
            guard let url = URL(string: endpoint.contains("://") ? endpoint : "https://" + endpoint), url.host() != nil,
                  url.scheme?.lowercased() == "https" || ImmichBackend.isPrivateHost(url) else {
                return String(localized: "Enter your Immich server\u{2019}s address, starting with https://.")
            }
            return nil
        case .s3, .github, .pcloud, .local: return nil
        }
    }

    /// A folder on an SSH server: where, who, and a password or a private
    /// key (docs/storage-backends.md, "SFTP").
    @ViewBuilder
    private var sftpConnectionSection: some View {
        Section {
            TextField("Server", text: $endpoint, prompt: Text(verbatim: "files.example.com"))
            TextField("Folder", text: $bucket, prompt: Text(verbatim: "/var/www/files"))
        } header: {
            Text("Connection")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let serverURLProblem {
                    Text(serverURLProblem)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("The folder uploads go into, such as /var/www/files, or one in the login folder, such as files. Empty is the login folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        Section {
            Picker("Sign In With", selection: $sftpSignIn) {
                Text("Password").tag(SFTPSignIn.password)
                Text("Private Key").tag(SFTPSignIn.privateKey)
            }
            .pickerStyle(.segmented)
            .onChange(of: sftpSignIn) { _, _ in
                secretAccessKey = ""
                keyPassphrase = ""
                keyStatus = nil
                connectionEdited()
            }
            // Saved ones stay in the Keychain and aren't shown; leaving
            // them empty keeps them.
            TextField("User Name", text: $accessKeyId, prompt: existing != nil ? Text("Unchanged") : nil)
            if sftpSignIn == .password {
                SecureField("Password", text: $secretAccessKey, prompt: existing != nil ? Text("Unchanged") : nil)
            } else {
                LabeledContent("Private Key") {
                    HStack(spacing: 8) {
                        Text(keyStatus ?? String(localized: "None"))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Button("Choose Key File\u{2026}") { chooseKeyFile() }
                        Button("Paste") { pasteKey() }
                    }
                }
                SecureField("Key Passphrase", text: $keyPassphrase, prompt: Text("Only for an encrypted key."))
            }
        } header: {
            Text("Sign In")
        } footer: {
            if sftpSignIn == .privateKey {
                Text("An ed25519, RSA or ECDSA key, in OpenSSH or PEM format. Only the key is kept, in the Keychain; the file isn\u{2019}t.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// FTPS: a certificate this Mac doesn't trust, or another than the
    /// trusted one. Trusting it tests again with its fingerprint; saving
    /// keeps it (docs/more-destinations.md, "Certificates").
    private func certificateSection(_ question: FTPCertificateQuestion) -> some View {
        Section {
            Label(question.localizedDescription, systemImage: "exclamationmark.shield.fill")
                .foregroundStyle(.orange)
            Text(question.reason)
                .font(.caption)
            if let stored = question.stored {
                Text("Trusted certificate: \(stored)")
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            Text(verbatim: question.seen)
                .font(.caption.monospaced())
                .textSelection(.enabled)
            Button("Trust This Certificate") {
                more.tlsCertFingerprint = question.seen
                certificateQuestion = nil
                Task { await testConnection() }
            }
        } footer: {
            Text("Nothing was sent to the server. Trust the certificate only if it\u{2019}s your server\u{2019}s own, such as one it made for itself.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The server's key differs from the stored one.
    private func hostKeyChangeSection(_ change: SFTPHostKeyChanged) -> some View {
        Section {
            Label("The server\u{2019}s identity has changed. Nothing was sent to it.", systemImage: "exclamationmark.shield.fill")
                .foregroundStyle(.orange)
            Text("Saved key: \(SSHHostKey.fingerprint(change.stored) ?? change.stored)")
                .font(.caption.monospaced())
                .textSelection(.enabled)
            Text("Key it shows now: \(SSHHostKey.fingerprint(change.seen) ?? change.seen)")
                .font(.caption.monospaced())
                .textSelection(.enabled)
        } footer: {
            Text("If you expected this (the server was set up again or moved), test again to sign in with the new key, then save to keep it. If not, don\u{2019}t save: someone may be in between.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Reads a private key file into the form; the file isn't kept.
    private func chooseKeyFile() {
        guard let text = SSHKeyFilePanel.choose() else { return }
        guard !text.isEmpty else {
            keyStatus = String(localized: "This file isn\u{2019}t a private key. Pick the key itself (such as id_ed25519), not the .pub file.")
            secretAccessKey = ""
            return
        }
        useKey(text)
    }

    private func pasteKey() {
        useKey(NSPasteboard.general.string(forType: .string) ?? "")
    }

    private func useKey(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        connectionEdited()
        guard SSHPrivateKey.looksLikeKey(trimmed) else {
            secretAccessKey = ""
            keyStatus = trimmed.hasPrefix("ssh-")
                ? String(localized: "This file isn\u{2019}t a private key. Pick the key itself (such as id_ed25519), not the .pub file.")
                : String(localized: "Paste the private key itself, starting with -----BEGIN, or choose its file.")
            return
        }
        secretAccessKey = trimmed
        keyStatus = Self.keyDescription(trimmed)
    }

    /// "ed25519 key", "RSA key, encrypted" and the like.
    static func keyDescription(_ key: String) -> String {
        if key.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----"), let type = try? SSHPrivateKey.keyType(ofOpenSSH: key) {
            let name = type == "ssh-ed25519" ? "ed25519" : type == "ssh-rsa" ? "RSA" : SSHPrivateKey.displayName(ofType: type)
            return (try? SSHPrivateKey.isEncrypted(openSSH: key)) == true
                ? String(localized: "\(name) key, encrypted")
                : String(localized: "\(name) key")
        }
        if key.hasPrefix("-----BEGIN RSA PRIVATE KEY-----") { return String(localized: "\("RSA") key") }
        return String(localized: "Private Key")
    }

    /// The SFTP sign-in: what's typed, else the saved one, with the typed
    /// passphrase (or the saved one).
    private func sftpCredentials() throws -> StorageCredentials {
        let saved = existing.map { $0.kind == .sftp || $0.kind == .scp } == true ? existing.flatMap { try? KeychainService.load(for: $0.id) } : nil
        let user = accessKeyId.isEmpty ? saved?.accessKeyId ?? "" : accessKeyId
        let secret = secretAccessKey.isEmpty ? saved?.secretAccessKey ?? "" : secretAccessKey
        var credentials = StorageCredentials(accessKeyId: user, secretAccessKey: secret, sessionToken: nil)
        if sftpSignIn == .privateKey, SSHPrivateKey.looksLikeKey(secret) {
            if !keyPassphrase.isEmpty {
                credentials.keyPassphrase = keyPassphrase
            } else if secretAccessKey.isEmpty {
                credentials.keyPassphrase = saved?.keyPassphrase
            }
        }
        return credentials
    }

    /// The server key to save: the one Test Connection saw, otherwise the
    /// saved one while the server stays the same.
    private var currentHostKey: String? {
        if let testedHostKey { return testedHostKey }
        guard let existing, existing.kind == .sftp || existing.kind == .scp,
              existing.endpoint.trimmingCharacters(in: .whitespacesAndNewlines) == endpoint.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        // One that can't be read isn't kept: Test Connection trusts the
        // key it sees instead.
        return existing.sshHostKey.flatMap(SSHHostKey.normalized)
    }

    /// The public links' host when it's a domain of the user's own and the
    /// path has no {short} yet, so a note can suggest it; nil otherwise.
    private var cleanURLSuggestionHost: String? {
        guard !cleanURLSuggestionDismissed, !ObjectKeyGenerator.usesShortCode(objectPathTemplate) else { return nil }
        return PublicURLResolver.ownDomainHost(baseURL: publicBaseURL, endpoint: endpoint)
    }

    private func cleanURLSuggestion(host: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "link")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text("Make your links cleaner.")
                    .fontWeight(.semibold)
                Text("Use {short} to create links like \(host + "/A7kdP2x.png").")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Use Clean URL") { objectPathTemplate = DestinationConfig.cleanURLTemplate }
                    .controlSize(.small)
            }
            Spacer(minLength: 0)
            Button {
                cleanURLSuggestionDismissed = true
                UserDefaults.standard.set(true, forKey: Self.cleanURLSuggestionKey(destinationID))
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Dismiss")
            .accessibilityLabel(Text("Dismiss"))
        }
        .font(.callout)
    }

    private static func cleanURLSuggestionKey(_ id: UUID) -> String {
        "cleanURLSuggestionDismissed.\(id.uuidString)"
    }

    /// What makes a destination an upload profile: pick it in the menu bar
    /// and its uploads are copied and expire the way it says.
    /// What the picked provider's kind of storage can do; controls for
    /// what it can't are left out.
    private var capabilities: StorageCapabilities {
        StorageCapabilities(config: currentConfig())
    }

    /// The presets the picker offers: the addable ones, and a saved
    /// destination's own.
    private var pickablePresets: [ProviderPreset] {
        var presets = ProviderPreset.addable
        if !presets.contains(preset) { presets.append(preset) }
        return presets
    }

    /// FTP, FTPS, Nextcloud, GitHub, Immich, pCloud and a folder on this Mac.
    private var moreConnectionSection: some View {
        MoreDestinationsConnectionSection(
            preset: preset,
            state: $more,
            endpoint: $endpoint,
            bucket: $bucket,
            accessKeyId: $accessKeyId,
            secretAccessKey: $secretAccessKey,
            isEditing: existing != nil,
            watchedFolders: appState.watchService.folders.map(\.path),
            onEdited: connectionEdited
        )
    }

    /// Import... on a custom uploader: the first uploader in a ShareX,
    /// PicGo or uPic file fills the form (nothing is saved until Save).
    private func importUploaderSettings() {
        switch ShareXImportView.chooseUploaderFile() {
        case .success(let result):
            guard let imported = result.uploaders.first else {
                uploaderImportError = result.skipped.map { "\($0.name): \($0.reason)" }.joined(separator: "\n")
                if uploaderImportError?.isEmpty != false { uploaderImportError = String(localized: "The file has no custom uploader.") }
                return
            }
            httpUploader = imported.uploader
            endpoint = imported.endpoint
            if !imported.token.isEmpty { secretAccessKey = imported.token }
            if name.isEmpty { name = imported.name }
            connectionEdited()
        case .failure(let error):
            uploaderImportError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        case nil:
            break
        }
    }

    /// The uploader as JSON, with the request URL as `requestURL`.
    private func uploaderJSONText() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(httpUploader),
              var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return "{}" }
        object["requestURL"] = endpoint
        guard let text = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: text, as: UTF8.self)
    }

    private func applyUploaderJSON(_ text: String) throws {
        let data = Data(text.utf8)
        let uploader = try JSONDecoder().decode(HTTPUploader.self, from: data)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        httpUploader = uploader
        if let url = object?["requestURL"] as? String { endpoint = url }
        connectionEdited()
    }

    /// Picking a service from the provider list fills in its request.
    private func pickUploadProvider(_ id: String?) {
        more.uploadProvider = id
        guard let provider = UploadProviders.find(id) else { return }
        httpUploader = provider.httpUploader
        endpoint = provider.endpoint
        if name.isEmpty { name = provider.name }
    }

    /// Kinds whose credential is a token alone.
    private var usesTokenOnly: Bool {
        [.github, .immich, .pcloud].contains(preset.kind)
    }

    /// The SSH kinds, which share the SFTP form.
    private var isSSH: Bool { preset.kind == .sftp || preset.kind == .scp }

    /// Whether the form has what the kind connects to: Nextcloud's server,
    /// GitHub's repository, pCloud's sign-in, the chosen folder.
    private var hasEndpoint: Bool {
        switch preset {
        case .nextcloud:
            return !more.nextcloudServer.trimmingCharacters(in: .whitespaces).isEmpty
                && WebDAVBackend.problem(withServerURL: more.nextcloudServer) == nil
        case .github: return GitHubLinks.normalizedRepository(bucket) != nil
        case .pcloud: return !endpoint.isEmpty || existing != nil
        case .localFolder: return !endpoint.isEmpty && more.folderBookmark != nil
        default: return !endpoint.isEmpty
        }
    }

    private var uploadDefaultsSection: some View {
        Section {
            Picker("Copy as", selection: $outputMode) {
                Text("Same as Settings").tag(OutputMode?.none)
                ForEach(OutputMode.allCases) { mode in
                    Text(LocalizedStringKey(mode.displayName)).tag(OutputMode?.some(mode))
                }
            }
            if capabilities.temporaryLinks {
                let hasEdge = preset.kind == .s3 && savedEdge != nil
                Picker("Link", selection: linkChoice) {
                    ForEach(LinkChoice.choices(hasEdge: hasEdge)) { choice in
                        Text(choice.label).tag(choice)
                    }
                }
                if hasEdge, edgeLinkDays != nil {
                    Text("Share pages still use links valid for 7 days.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Picker("Link to copy", selection: $copiedLink) {
                ForEach(CopiedLink.allCases) { choice in
                    Text(choice.label).tag(choice)
                }
            }
            if copiedLink != .best {
                Text("No short link is made for uploads here. Hold Shift while uploading to copy another link once (Settings \u{203A} General).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if capabilities.expiryRules {
                Picker("Delete after", selection: $expiryDays) {
                    ForEach(UploadExpiry.choices(offered: expiryRulesActive ? expiryDurations : UploadExpiry.options, selected: expiryDays), id: \.self) { days in
                        Text(UploadExpiry.label(days: days)).tag(days)
                    }
                }
                .disabled(!expiryRulesActive)
            }
            Picker("Image metadata", selection: $imageMetadata) {
                ForEach(ImageMetadataPolicy.allCases) { policy in
                    Text(policy.label).tag(policy)
                }
            }
            Picker("Folders", selection: $folderUpload) {
                ForEach(FolderUploadMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
        } header: {
            Text("Upload Defaults")
        } footer: {
            Text("Applied whenever this destination is picked. Add one destination per kind of file, such as Builds, Logs or Screenshots, each with its own path and defaults. A temporary link stops working after the time you pick and works for private buckets too. Image metadata applies to photos and videos: Remove location drops the GPS position, Remove all also drops the camera, date and other details. A folder is uploaded as one ZIP file, or file by file with its subfolders.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// The file types an upload that doesn't name a destination sends here.
    private var useForSection: some View {
        Section {
            HStack(spacing: 14) {
                ForEach(FileRouting.Kind.allCases) { kind in
                    Toggle(kind.label, isOn: Binding(
                        get: { useForKinds.contains(kind) },
                        set: { isOn in
                            if isOn { useForKinds.insert(kind) } else { useForKinds.remove(kind) }
                        }
                    ))
                    .toggleStyle(.checkbox)
                }
            }
            TextField("Extensions", text: $useForExtensions, prompt: Text(verbatim: "dmg, zip"))
            if let problem = useForProblem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Use For")
        } footer: {
            Text("When an upload doesn\u{2019}t name a destination (the clipboard shortcut, the menu bar, Finder, Shortcuts, the local API), files of these types come here instead of the default destination. An extension listed here wins over a type.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Copies on other destinations and the fallback. Only destinations
    /// that can hold this one's files are offered; an encrypting one says
    /// why the others are missing.
    private var copiesSection: some View {
        let others = appState.destinationStore.destinations.filter { $0.id != destinationID }
        let probe: DestinationConfig = {
            var probe = DestinationConfig(
                name: name, preset: preset, accountID: nil, endpoint: "", region: "", bucket: "",
                publicBaseURL: "", objectPathTemplate: "", forcePathStyle: false, isDefault: false
            )
            probe.id = destinationID
            probe.encryption = capabilities.sharePages ? encryption : nil
            return probe
        }()
        let mirrorChoices = MirrorRules.mirrorCandidates(for: probe, among: others)
        let fallbackChoices = MirrorRules.fallbackCandidates(for: probe, among: others).filter { !mirrors.contains($0.id) }
        return Section {
            if others.isEmpty {
                Text("Add another destination to keep copies there or to use it when an upload fails.")
                    .foregroundStyle(.secondary)
            } else {
                LabeledContent("Also Copy To") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(mirrorChoices) { other in
                            Toggle(isOn: Binding(
                                get: { mirrors.contains(other.id) },
                                set: { isOn in
                                    if isOn {
                                        if !mirrors.contains(other.id) { mirrors.append(other.id) }
                                        if fallback == other.id { fallback = nil }
                                    } else {
                                        mirrors.removeAll { $0 == other.id }
                                    }
                                }
                            )) {
                                Text(verbatim: other.name)
                            }
                            .toggleStyle(.checkbox)
                            .disabled(!mirrors.contains(other.id) && mirrors.count >= MirrorRules.maxMirrors)
                        }
                        if mirrorChoices.isEmpty {
                            Text("None of your other destinations can hold copies.")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Picker("If an Upload Fails, Use", selection: $fallback) {
                    Text("None").tag(UUID?.none)
                    ForEach(fallbackChoices) { other in
                        Text(verbatim: other.name).tag(Optional(other.id))
                    }
                }
                if probe.encryption != nil, mirrorChoices.count < others.count {
                    Text("Only destinations that encrypt too can hold copies of encrypted files.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text("Copies and Fallback")
        } footer: {
            Text("Copies keep the same file in more places. The link you get is always the first destination\u{2019}s. If an upload fails, the fallback destination takes it and you get its link instead.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var useForProblem: String? {
        let invalid = FileRouting.parseExtensions(useForExtensions).invalid
        guard !invalid.isEmpty else { return nil }
        let list = ListFormatter.localizedString(byJoining: invalid.map { "\u{201C}\($0)\u{201D}" })
        return String(localized: "Not an extension: \(list). Use letters and digits only, such as dmg or mp4.")
    }

    private var currentUseFor: FileRouting? {
        let routing = FileRouting(
            kinds: FileRouting.orderedKinds(Array(useForKinds)),
            extensions: FileRouting.parseExtensions(useForExtensions).extensions
        )
        return routing.isEmpty ? nil : routing
    }

    private var shortcutSection: some View {
        Section {
            KeyboardShortcuts.Recorder("Upload clipboard here", name: .uploadToDestination(destinationID))
        } header: {
            Text("Keyboard Shortcut")
        } footer: {
            Text("Uploads what\u{2019}s on the clipboard to this destination, whatever \u{201C}Use for\u{201D} says. Kept on this Mac only.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// What helps a file replaced at its key (Replace File, or a watched
    /// folder keeping the link) show up right away.
    private var replacingSection: some View {
        Section {
            Toggle("Short cache time", isOn: $shortCache)
            TextField("Cloudflare Zone ID", text: $cloudflareZoneId, prompt: Text("Optional"))
            HStack {
                SecureField(
                    "Cloudflare API Token",
                    text: $cloudflareToken,
                    prompt: hasSavedCloudflareToken ? Text("Unchanged") : Text("Optional")
                )
                Button("Check") { checkCloudflareToken() }
                    .disabled(purgeCheck == .checking || (cloudflareToken.isEmpty && !hasSavedCloudflareToken))
            }
            switch purgeCheck {
            case .checking:
                Text("Checking\u{2026}").font(.caption).foregroundStyle(.secondary)
            case .passed:
                Label("Cloudflare accepts this token", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            case .failed(let message):
                Text(message).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            case nil:
                EmptyView()
            }
        } header: {
            Text("Replacing Files")
        } footer: {
            Text("Replace File writes a new file at the same key, so its link keeps working. Short cache time sends every upload here with a one-minute cache time, so a replaced file shows up everywhere within about a minute. With a Cloudflare zone ID and an API token that can purge its cache (Zone > Cache Purge), Aktar clears the old version from Cloudflare right away.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func checkCloudflareToken() {
        let typed = cloudflareToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = typed.isEmpty ? existing.flatMap { try? KeychainService.load(for: $0.id).cloudflareToken } : typed
        guard let token, !token.isEmpty else { return }
        purgeCheck = .checking
        Task {
            do {
                try await CloudflarePurge.verify(token: token)
                purgeCheck = .passed
            } catch {
                purgeCheck = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    private var beforeUploadSection: some View {
        Section {
            Picker("Script", selection: $beforeUploadScript) {
                Text("None").tag(String?.none)
                let scripts = WatchHookRunner.availableScripts()
                ForEach(scripts, id: \.self) { name in
                    Text(verbatim: name).tag(String?.some(name))
                }
                // A saved script that's no longer in the folder still shows.
                if let beforeUploadScript, !scripts.contains(beforeUploadScript) {
                    Text(verbatim: beforeUploadScript).tag(String?.some(beforeUploadScript))
                }
            }
            Button("Open Scripts Folder") { WatchHookRunner.openScriptsFolder() }
        } header: {
            Text("Before Upload")
        } footer: {
            Text("Runs on a copy of each file before it\u{2019}s uploaded here (not a watched folder\u{2019}s files or a replace), with the copy\u{2019}s path, the file name and the destination as its arguments. Exit 0 to upload the copy as the script left it; print a new name on the first line to rename it. Any other exit code stops the upload, with the last line of standard error as the reason. It gets 30 seconds.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var afterUploadSection: some View {
        Section {
            HookListEditor(hooks: $hooks) { hook in
                try await DestinationHooks.test(hook, destination: currentConfig())
            }
        } header: {
            Text("After Upload")
        } footer: {
            Text("Runs after each upload to this destination and each replace, except a watched folder\u{2019}s files, which run their folder\u{2019}s own Automation. A webhook gets the upload as JSON. A script gets the same JSON on standard input, with the link, the key, the file and the destination as its arguments; put scripts in Aktar\u{2019}s scripts folder (~/Library/Application Scripts/com.getaktar.mac) to pick them here.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Conversion, recompression and resizing of photos, next to what
    /// happens to their metadata.
    private var imageProcessingSection: some View {
        Section {
            Picker("Format", selection: $imageFormat) {
                ForEach(ImageProcessing.Format.allCases) { format in
                    if format == .avif, !ImageProcessor.canEncodeAVIF {
                        Text(verbatim: "\(format.label) (\(String(localized: "Needs a newer macOS")))")
                            .tag(format)
                            .selectionDisabled()
                    } else {
                        Text(format.label).tag(format)
                    }
                }
            }
            Picker("Compression", selection: $imageQuality) {
                Text(ImageProcessing.qualityLabel(nil)).tag(Int?.none)
                ForEach(ImageProcessing.qualityOptions, id: \.self) { quality in
                    Text(ImageProcessing.qualityLabel(quality)).tag(Int?.some(quality))
                }
            }
            Picker("Resize", selection: $imageMaxLongEdge) {
                Text(ImageProcessing.sizeLabel(nil)).tag(Int?.none)
                ForEach(ImageProcessing.sizeOptions, id: \.self) { size in
                    Text(ImageProcessing.sizeLabel(size)).tag(Int?.some(size))
                }
            }
        } header: {
            Text("Image Processing")
        } footer: {
            Text("Applies to JPEG, PNG, HEIC, WebP, TIFF and BMP photos and screenshots. GIFs, SVGs and files inside ZIPs are left as they are.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Text or a logo drawn on photos before they go up (docs/watermark.md).
    private var watermarkSection: some View {
        Section {
            Picker("Watermark", selection: $watermarkKind) {
                Text("Off").tag(WatermarkKind.off)
                Text("Text").tag(WatermarkKind.text)
                Text("Logo").tag(WatermarkKind.logo)
            }
            if watermarkKind == .text {
                TextField("Text", text: $watermarkText, prompt: Text(verbatim: "\u{00A9} \(name.isEmpty ? "Aktar" : name)"))
            }
            if watermarkKind == .logo {
                HStack {
                    if let watermarkLogo {
                        Image(nsImage: watermarkLogo)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 80, maxHeight: 32)
                    }
                    Spacer()
                    Button("Choose Image\u{2026}", action: chooseWatermarkLogo)
                    if watermarkLogo != nil {
                        Button("Remove") {
                            WatermarkLogo.remove(for: destinationID)
                            watermarkLogo = nil
                        }
                    }
                }
                if let watermarkError {
                    Text(watermarkError).font(.caption).foregroundStyle(.red)
                }
            }
            if watermarkKind != .off {
                Picker("Position", selection: $watermarkPosition) {
                    ForEach(Watermark.Position.allCases) { position in
                        Text(position.label).tag(position)
                    }
                }
                Picker("Opacity", selection: $watermarkOpacity) {
                    ForEach(Watermark.opacityOptions, id: \.self) { Text(verbatim: "\($0)%").tag($0) }
                }
                Picker("Size", selection: $watermarkScale) {
                    Text("Small").tag(10)
                    Text("Medium").tag(20)
                    Text("Large").tag(30)
                }
                Text("Drawn on photos before they're uploaded. The original on this device stays as it is.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Watermark")
        }
    }

    /// Videos to MP4 and AIFF / CAF to WAV (docs/screen-recording.md,
    /// part 3).
    private var mediaProcessingSection: some View {
        Section {
            Picker("Video", selection: $videoFormat) {
                Text("Original").tag(VideoProcessing.Format.original)
                Text("MP4 (H.264)").tag(VideoProcessing.Format.mp4)
            }
            Picker("Audio", selection: $audioFormat) {
                Text("Original").tag(AudioProcessing.Format.original)
                Text("WAV").tag(AudioProcessing.Format.wav)
            }
        } header: {
            Text("Video and Audio")
        } footer: {
            Text("MOV, M4V and HEVC videos become MP4 files that play everywhere; MP4s with H.264 stay as they are. AIFF and CAF audio becomes WAV. Replacing a file keeps its format.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var thumbnailsSection: some View {
        Section {
            Picker("Thumbnails", selection: $thumbnailMode) {
                ForEach(ThumbnailMode.allCases.filter { $0 != .bucket || capabilities.bucketThumbnails }) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            if thumbnailMode == .bucket {
                TextField("Folder", text: $thumbnailPrefix, prompt: Text(verbatim: ThumbnailKeys.defaultPrefix))
                if let problem = thumbnailPrefixProblem {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text("Thumbnails")
        } footer: {
            Group {
                switch thumbnailMode {
                case .off:
                    Text("No thumbnails are made or downloaded for this destination. History and the bucket view show file icons.")
                case .local:
                    Text("Thumbnails of photos, videos, PDFs and documents are made on this Mac and kept only here. Files already in the bucket get one when they\u{2019}re shown, if they\u{2019}re under 25 MB.")
                case .bucket:
                    Text("Thumbnails are also saved in your bucket, in this folder, so your other devices can show them. Each one is deleted, moved or expires along with its file. Use a folder only for thumbnails: it\u{2019}s hidden in the bucket view.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .confirmationDialog(
            "Delete the thumbnails already in the bucket?",
            isPresented: $isConfirmingThumbnailCleanup
        ) {
            Button("Delete Thumbnails", role: .destructive) { save(thumbnailCleanup: .delete) }
            Button("Keep Them") { save(thumbnailCleanup: .keep) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Thumbnails saved in \(oldThumbnailPrefix ?? "") stay in the bucket unless you delete them. Your files aren\u{2019}t affected.")
        }
    }

    private var thumbnailPrefixProblem: String? {
        thumbnailMode == .bucket ? ThumbnailKeys.problem(withPrefix: thumbnailPrefix) : nil
    }

    /// The bucket folder the saved destination keeps thumbnails in, when
    /// saving would stop using it (thumbnails moved off the bucket, to
    /// another folder, or to another bucket), and no other destination on
    /// that bucket still uses it.
    private var oldThumbnailPrefix: String? {
        guard let existing, let old = existing.bucketThumbnailPrefix else { return nil }
        let config = currentConfig()
        if config.bucketThumbnailPrefix == old, Connection(existing) == Connection(config) { return nil }
        let othersUseIt = appState.destinationStore.destinations.contains {
            $0.id != existing.id && DestinationTransfer.uploadsToSamePlace($0, as: existing) && $0.bucketThumbnailPrefix == old
        }
        return othersUseIt ? nil : old
    }

    private enum ThumbnailCleanup {
        case ask, delete, keep
    }

    private var autoDeleteSection: some View {
        Section {
            HStack {
                if expiryRulesActive {
                    Label("Active on this bucket", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else if expiryRulesError != nil {
                    Label("Not set up", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else {
                    Text("Not checked yet").foregroundStyle(.secondary)
                }
                Spacer()
                if expiryRulesActive {
                    Button("Turn Off\u{2026}") { isConfirmingExpiryOff = true }
                        .disabled(isSettingUpExpiry)
                }
                Button(expiryRulesActive || expiryRulesError != nil ? LocalizedStringKey("Check Again") : LocalizedStringKey("Set Up")) {
                    Task { await setUpExpiryRules() }
                }
                .disabled(isSettingUpExpiry)
            }
            .alert(
                "Files already in these folders will be deleted",
                isPresented: Binding(get: { prefixesInUse != nil }, set: { if !$0 { prefixesInUse = nil } })
            ) {
                Button("Set Up Anyway", role: .destructive) { Task { await applyExpiryRules() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\((prefixesInUse ?? []).joined(separator: ", ")) already hold files. Once the rules are set up, the bucket deletes them too when they're older than the folder's number of days.")
            }
            .confirmationDialog("Turn off auto-delete for this destination?", isPresented: $isConfirmingExpiryOff) {
                Button("Turn Off") { turnOffExpiry(removingRules: false) }
                Button("Turn Off and Remove Rules", role: .destructive) { turnOffExpiry(removingRules: true) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\u{201C}Delete after\u{201D} won't be offered for this destination. Files already under tmp/ are still deleted on schedule while the bucket keeps Aktar's rules; removing the rules keeps those files for good.")
            }
            if !missingExpiryDurations.isEmpty, expiryRulesError == nil {
                Text(String(localized: "Not set up on this bucket yet: \(UploadExpiry.listLabel(missingExpiryDurations)). Check Again adds them."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let expiryRulesError {
                Text(expiryRulesError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if expiryRulesRefused {
                Text(Self.refusedExplanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Auto-Delete")
        } footer: {
            Text("Files uploaded with \u{201C}Delete after\u{201D} go under tmp/ and are deleted by the bucket itself, even when Aktar isn't running.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Aktar recognizes the rules by their IDs, so ones added by hand under
    /// other names would leave "Delete after" off.
    static var refusedExplanation: String {
        [
            String(localized: "\u{201C}Delete after\u{201D} offers only the durations whose lifecycle rule the bucket has. This key can't add them: use a key with admin access to the bucket, or add the rules in your provider's dashboard and check again. Each rule deletes everything under tmp/{N}d/ after N days, for N = \(UploadExpiry.options.map(String.init).joined(separator: ", ")).", comment: "N stays as is: it stands for the number of days in the folder name and in the rule name."),
            String(localized: "Name each rule aktar-expire-{N}d (aktar-expire-1d, aktar-expire-3d and so on), or Aktar won't recognize it.", comment: "N stays as is."),
        ].joined(separator: " ")
    }

    /// The bucket a rules result was obtained for.
    struct Connection: Equatable {
        let endpoint: String
        let bucket: String
        let region: String

        init(_ config: DestinationConfig) {
            self.init(endpoint: config.endpoint, bucket: config.bucket, region: config.region)
        }

        init(endpoint: String, bucket: String, region: String) {
            self.endpoint = endpoint.trimmingCharacters(in: .whitespaces)
            self.bucket = bucket.trimmingCharacters(in: .whitespaces)
            self.region = region.trimmingCharacters(in: .whitespaces)
        }
    }

    /// A rules result for the bucket the form pointed at before isn't true
    /// of the one it points at now.
    private func connectionEdited() {
        testResult = nil
        testError = nil
        testedHostKey = nil
        hostKeyChange = nil
        certificateQuestion = nil
        guard checkedExpiryRules || expiryRulesActive || expiryRulesError != nil else { return }
        checkedExpiryRules = false
        checkedConnection = nil
        expiryDurations = []
        expiryRulesError = nil
        expiryRulesRefused = false
    }

    /// Entered keys, or the saved ones when editing without retyping them.
    /// Read only when needed, not while drawing, so a Keychain problem shows
    /// up as an error instead of a silently disabled button.
    private func formCredentials() throws -> StorageCredentials {
        if !accessKeyId.isEmpty, !secretAccessKey.isEmpty {
            return StorageCredentials(accessKeyId: accessKeyId, secretAccessKey: secretAccessKey, sessionToken: nil)
        }
        guard let existing else { throw KeychainError.notFound }
        return try KeychainService.load(for: existing.id)
    }

    private func setUpExpiryRules() async {
        isSettingUpExpiry = true
        defer { isSettingUpExpiry = false }
        // Files already in those folders would start expiring with the
        // rules, so that's confirmed first. A failed check is left to
        // setting up, which reports the same problem with more to go on.
        if let credentials = try? formCredentials(),
           let provider = StorageBackends.s3(config: currentConfig(), credentials: credentials, for: \.expiryRules),
           let inUse = try? await provider.expiryPrefixesInUse(),
           !inUse.isEmpty {
            prefixesInUse = inUse
            return
        }
        await applyExpiryRules()
    }

    private func applyExpiryRules() async {
        isSettingUpExpiry = true
        defer { isSettingUpExpiry = false }
        let config = currentConfig()
        do {
            let credentials = try formCredentials()
            do {
                guard let provider = StorageBackends.s3(config: config, credentials: credentials, for: \.expiryRules) else {
                    throw StorageError.unsupported
                }
                try await provider.ensureExpiryRules()
                expiryDurations = UploadExpiry.options
                expiryRulesError = nil
                expiryRulesRefused = false
            } catch {
                // A key that can't write rules may still read them: the
                // rules an older version set up keep working.
                let provider = StorageBackends.s3(config: config, credentials: credentials, for: \.expiryRules)
                expiryDurations = (try? await provider?.expiryDurationsInPlace()) ?? []
                expiryRulesError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                expiryRulesRefused = true
            }
        } catch {
            expiryDurations = []
            expiryRulesError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            expiryRulesRefused = false
            return
        }
        checkedExpiryRules = true
        checkedConnection = Connection(config)
        ExpiryRuleStore.shared.set(config.id, durations: expiryDurations)
    }

    private func turnOffExpiry(removingRules: Bool) {
        Task {
            isSettingUpExpiry = true
            defer { isSettingUpExpiry = false }
            let config = currentConfig()
            if removingRules {
                do {
                    // Nothing to remove where there are no lifecycle rules.
                    try await StorageBackends.s3(config: config, credentials: try formCredentials(), for: \.expiryRules)?.removeExpiryRules()
                } catch {
                    expiryRulesError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    expiryRulesRefused = false
                    return
                }
            }
            expiryDurations = []
            expiryRulesError = nil
            expiryRulesRefused = false
            checkedExpiryRules = true
            checkedConnection = Connection(config)
            ExpiryRuleStore.shared.set(config.id, active: false)
            // Files already under tmp/ now stay for good, as the dialog
            // promises, so the sweep has to leave them alone too. Only for
            // the saved bucket: history holds nothing from another one.
            if removingRules, let existing, Connection(existing) == Connection(config) {
                appState.repository.clearExpiry(destinationID: config.id)
            }
        }
    }

    private var canTest: Bool {
        // A custom uploader may need no token at all.
        if preset.kind == .http {
            return !endpoint.isEmpty && serverURLProblem == nil
        }
        if preset.kind == .local {
            return hasEndpoint
        }
        if usesTokenOnly || preset.kind == .ftp || preset == .nextcloud {
            let saved = existing?.preset == preset
            return hasEndpoint && serverURLProblem == nil
                && (usesTokenOnly || !accessKeyId.isEmpty || saved) && (!secretAccessKey.isEmpty || saved)
        }
        if isSSH {
            // Saved sign-ins can be tested without typing them again: an
            // empty user name or password (or key) keeps the saved one.
            let saved = existing?.kind == preset.kind
            return !endpoint.isEmpty && serverURLProblem == nil
                && (!accessKeyId.isEmpty || saved) && (!secretAccessKey.isEmpty || saved)
        }
        return !endpoint.isEmpty && (preset.kind != .s3 || !bucket.isEmpty) && serverURLProblem == nil
            && !accessKeyId.isEmpty && !secretAccessKey.isEmpty
    }

    /// Check Bucket uses the saved keys where the fields are left empty.
    private var canCheckBucket: Bool {
        if canTest { return true }
        let saved = existing?.kind == .s3 && existing?.preset == preset
        return saved && !endpoint.isEmpty && !bucket.isEmpty && serverURLProblem == nil
            && accessKeyId.isEmpty == secretAccessKey.isEmpty
    }

    /// Typed but not an http(s) address with a host (and a valid port).
    private var isPublicBaseURLInvalid: Bool {
        !publicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !PublicURLResolver.isValidBaseURL(publicBaseURL)
    }

    private var canSave: Bool {
        let base = effectivePublicBaseURL
        let needsBase = more.requiresPublicBaseURL(preset: preset)
        let credentialsOK = existing != nil || preset.kind == .http || preset.kind == .local
            || (usesTokenOnly ? !secretAccessKey.isEmpty : (!accessKeyId.isEmpty && !secretAccessKey.isEmpty))
        return !name.isEmpty && (preset.kind != .s3 || !bucket.isEmpty) && hasEndpoint && serverURLProblem == nil
            && (!needsBase || !base.isEmpty) && (base.isEmpty || PublicURLResolver.isValidBaseURL(base))
            && thumbnailPrefixProblem == nil && useForProblem == nil && !HookListEditor.hasUnusableWebhook(hooks)
            && shortLinks.problem(hasSavedToken: savedShortLinkProvider != nil && savedShortLinkProvider == shortLinks.providerId) == nil
            && !pageLook.hasProblem
            && credentialsOK
    }

    /// The Public Base URL the destination gets (GitHub's jsDelivr and
    /// raw ones are made from the repository), empty where links come
    /// from the service.
    private var effectivePublicBaseURL: String {
        guard more.showsPublicBaseURL(preset: preset) || preset == .github else { return "" }
        return more.publicBaseURL(preset: preset, typed: publicBaseURL, repository: bucket)
    }

    private func currentConfig() -> DestinationConfig {
        // Another kind than S3 keeps the S3 fields, empty (docs/storage-backends.md).
        let isS3 = preset.kind == .s3
        // SFTP, FTP, SCP and pCloud keep their folder in `bucket`, GitHub
        // its repository.
        let isSFTP = [.sftp, .ftp, .scp, .github, .pcloud].contains(preset.kind)
        var config = DestinationConfig(
            id: destinationID,
            name: name,
            preset: preset,
            accountID: preset == .cloudflareR2 ? accountID : nil,
            endpoint: isS3 ? endpoint : endpoint.trimmingCharacters(in: .whitespacesAndNewlines),
            region: isS3 ? region : "",
            // SFTP keeps its folder in `bucket`.
            bucket: isS3 ? bucket : isSFTP ? bucket.trimmingCharacters(in: .whitespacesAndNewlines) : "",
            publicBaseURL: preset.kind == .http ? "" : effectivePublicBaseURL,
            objectPathTemplate: objectPathTemplate,
            forcePathStyle: isS3 ? forcePathStyle : false,
            isDefault: isDefaultNow,
            outputMode: outputMode,
            expiryDays: expiryDays,
            temporaryLink: temporaryLink,
            imageMetadata: imageMetadata,
            folderUpload: folderUpload,
            imageProcessing: currentImageProcessing,
            videoProcessing: videoFormat == .original ? nil : VideoProcessing(format: videoFormat),
            audioProcessing: audioFormat == .original ? nil : AudioProcessing(format: audioFormat),
            thumbnails: thumbnailMode,
            thumbnailPrefix: currentThumbnailPrefix,
            useFor: currentUseFor,
            shortCache: shortCache ? true : nil,
            cloudflareZoneId: cloudflareZoneId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil : cloudflareZoneId.trimmingCharacters(in: .whitespacesAndNewlines),
            hooks: hooks.isEmpty ? nil : hooks,
            shortLinks: shortLinks.settings(),
            sharePage: sharePage ? true : nil,
            encryption: encryption,
            copiedLink: copiedLink == .best ? nil : copiedLink,
            beforeUploadScript: beforeUploadScript,
            s3Provider: pickedProvider?.id,
            // The CORS rule was set up for this bucket and these links.
            requestCorsOrigin: existing.flatMap { old in
                isS3 && Connection(old) == Connection(endpoint: endpoint, bucket: bucket, region: region)
                    && old.publicBaseURL == publicBaseURL && old.temporaryLink == temporaryLink ? old.requestCorsOrigin : nil
            },
            sshHostKey: isSSH ? currentHostKey : nil,
            trash: trash ? nil : false,
            httpUploader: preset.kind == .http ? httpUploader : nil
        )
        // Nextcloud's user id falls back to the login until a test finds it.
        let login = preset == .nextcloud && accessKeyId.isEmpty
            ? existing.flatMap { try? KeychainService.load(for: $0.id).accessKeyId } ?? ""
            : accessKeyId
        more.apply(to: &config, login: login)
        config.mirrors = mirrors.isEmpty ? nil : mirrors
        config.fallback = fallback
        config = MirrorRules.sanitized(config, among: appState.destinationStore.destinations)
        // From the config built here: `capabilities` itself calls currentConfig().
        let built = StorageCapabilities(config: config)
        config.pageTheme = built.sharePages || built.fileRequests ? pageLook.theme : existing?.pageTheme
        // Aktar Edge is set up and removed from its own sheet, so it's read
        // from what's saved. It stays while the bucket does.
        if isS3, let edge = savedEdge, let existing, Connection(existing) == Connection(config) {
            config.edge = edge
            // The Link picker's Edge choice (E3) is the form's.
            config.edge?.linkDays = edgeLinkDays
            if edgeLinkDays != nil { config.temporaryLink = .week }
        }
        return config
    }

    /// The Link picker's choice: `temporaryLink`, or with Edge 30 days or
    /// 1 year (`edgeLinkDays`, `temporaryLink` at 7 days as the fallback).
    private var linkChoice: Binding<LinkChoice> {
        Binding(
            get: { LinkChoice.current(temporaryLink: temporaryLink, linkDays: savedEdge == nil ? nil : edgeLinkDays) },
            set: { choice in
                temporaryLink = choice.temporaryLink
                edgeLinkDays = choice.linkDays
            }
        )
    }

    /// The Edge saved for this destination right now (its sheet saves at once).
    private var savedEdge: EdgeSettings? {
        appState.destinationStore.destinations.first { $0.id == destinationID }?.edge
    }

    /// Trash (docs/trash.md).
    private var trashSection: some View {
        Section {
            Toggle(isOn: $trash) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep Deleted Files for 30 Days")
                    Text("Deleted files go to a trash folder in your bucket first, so you can restore them with the same link.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if trash, let existing, existing.usesTrash, !TrashRuleStore.shared.isActive(existing.id) {
                Text("This key can't set a lifecycle rule, so Aktar empties the trash itself while it's running.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Share Page and Encryption (docs/share-pages.md), with the warnings
    /// about where the pages are served from.
    private var sharingSection: some View {
        Section {
            Toggle(isOn: $sharePage) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Share Page")
                    Text("Copies a link to a page with a preview and a download button, written next to the file in your bucket. Slack, Discord, iMessage and X show a card for it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(encryption != nil)
            if sharePage, encryption == nil {
                pageWarnings(encrypted: false)
            }
        } header: {
            Text("Sharing")
        }
    }

    /// Key in the link or a password (docs/share-pages.md, "Encryption").
    private var encryptionSection: some View {
        Section {
            Picker("Encryption", selection: $encryption) {
                Text("Off").tag(ShareEncryption.Mode?.none)
                Text("Key in the Link").tag(ShareEncryption.Mode?.some(.link))
                Text("Ask for a Password").tag(ShareEncryption.Mode?.some(.password))
            }
            if let encryption {
                Text(encryption == .link
                    ? String(localized: "Anyone with the link can open the file.")
                    : String(localized: "Aktar asks for a password for each upload. Share it separately; the link alone doesn\u{2019}t open the file. Uploads nobody is there to type one for (watched folders, Shortcuts, the local API, file requests) get the key in the link instead."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                pageWarnings(encrypted: true)
            }
        } header: {
            Text("Encryption")
        } footer: {
            Text("Files are encrypted on this device before they\u{2019}re uploaded. The link opens a page that decrypts them in the browser; your storage provider only ever sees noise.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func pageWarnings(encrypted: Bool) -> some View {
        if SharePages.isR2Dev(publicBaseURL: publicBaseURL) {
            Label("r2.dev links are rate limited and some filters block HTML pages on them. A custom domain works better.", systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        if SharePages.isPathStyle(publicBaseURL: publicBaseURL, bucket: preset.kind == .s3 ? bucket : "") {
            Label(
                encrypted
                    ? String(localized: "Encrypted links need their own domain (or virtual-hosted URLs) to be safe here.")
                    : String(localized: "Pages here share one web address with everything else on this server."),
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.caption)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Kept while thumbnails aren't in the bucket, so switching back finds
    /// the same folder; nil for the default one.
    private var currentThumbnailPrefix: String? {
        guard ThumbnailKeys.problem(withPrefix: thumbnailPrefix) == nil,
              let prefix = ThumbnailKeys.normalizedPrefix(thumbnailPrefix) else { return existing?.thumbnailPrefix }
        return prefix == ThumbnailKeys.defaultPrefix ? nil : prefix
    }

    private var pickedProvider: S3ProviderPreset? {
        preset == .customS3 ? S3Providers.find(s3Provider) : nil
    }

    /// Fills in what the service decides; Other leaves the fields as they are.
    private func pickProvider(_ id: String?) {
        s3Provider = id
        guard let provider = S3Providers.find(id) else { return }
        region = provider.defaultRegion
        endpoint = provider.endpoint(region: region)
        fillPublicURL(provider)
    }

    private func pickRegion(_ newRegion: String, of provider: S3ProviderPreset) {
        region = newRegion
        endpoint = provider.endpoint(region: newRegion)
        fillPublicURL(provider)
    }

    /// Only while the field is empty or still holds what was filled in.
    private func fillPublicURL(_ provider: S3ProviderPreset) {
        guard publicBaseURL.isEmpty || publicBaseURL == autoPublicURL,
              let url = provider.publicURL(bucket: bucket, region: region) else { return }
        publicBaseURL = url
        autoPublicURL = url
    }

    /// The preset decides, except that a saved destination (an imported
    /// one can differ from its preset) keeps its own setting while its
    /// provider isn't changed here, and a picked service decides for itself.
    private var forcePathStyle: Bool {
        if let provider = pickedProvider, existing?.s3Provider != provider.id {
            return provider.pathStyle
        }
        if let existing, existing.preset == preset {
            return existing.forcePathStyle
        }
        return preset.defaultForcePathStyle
    }

    /// Nil when everything is off, so the destination stays as before.
    private var currentImageProcessing: ImageProcessing? {
        let processing = ImageProcessing(format: imageFormat, quality: imageQuality, maxLongEdge: imageMaxLongEdge, watermark: currentWatermark)
        return processing.isOff ? nil : processing
    }

    private var currentWatermark: Watermark? {
        let watermark: Watermark
        switch watermarkKind {
        case .off: return nil
        case .text: watermark = Watermark(text: watermarkText, position: watermarkPosition, opacity: watermarkOpacity, scale: watermarkScale)
        case .logo:
            guard watermarkLogo != nil else { return nil }
            watermark = Watermark(logo: true, position: watermarkPosition, opacity: watermarkOpacity, scale: watermarkScale)
        }
        return watermark.isEmpty ? nil : watermark
    }

    private func chooseWatermarkLogo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try WatermarkLogo.save(from: url, for: destinationID)
            watermarkLogo = NSImage(contentsOf: WatermarkLogo.url(for: destinationID))
            watermarkError = nil
        } catch {
            watermarkError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func openBucketCheck() {
        offersBucketCheck = false
        do {
            bucketCheck = BucketCheckRequest(config: currentConfig(), credentials: try formCredentials())
        } catch {
            testError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func testConnection() async {
        isTesting = true
        defer { isTesting = false }
        let config = currentConfig()
        var credentials = StorageCredentials(accessKeyId: accessKeyId, secretAccessKey: secretAccessKey, sessionToken: nil)
        // A saved destination is tested with what's saved where the fields
        // are left empty.
        if let existing, existing.preset == preset, let saved = try? KeychainService.load(for: existing.id) {
            credentials = StorageCredentials(
                accessKeyId: accessKeyId.isEmpty ? saved.accessKeyId : accessKeyId,
                secretAccessKey: secretAccessKey.isEmpty ? saved.secretAccessKey : secretAccessKey,
                sessionToken: nil
            )
        }
        if config.kind == .sftp || config.kind == .scp {
            do {
                credentials = try sftpCredentials()
            } catch {
                testError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                return
            }
        }
        let provider = StorageBackends.make(config: config, credentials: credentials)
        do {
            testResult = try await provider.testConnection()
            testError = nil
            // Offered once, after a new S3 destination's first good test.
            if existing == nil, config.kind == .s3, !offeredBucketCheck {
                offeredBucketCheck = true
                offersBucketCheck = true
            }
            hostKeyChange = nil
            if let hostKey = testResult?.sshHostKey { testedHostKey = hostKey }
            // What the server told: Nextcloud's user id, GitHub's default
            // branch, Immich's External Domain.
            if let discovered = testResult?.discovered {
                if let userId = discovered.nextcloudUserId { more.nextcloudUserId = userId }
                if let branch = discovered.githubDefaultBranch, more.githubBranch.trimmingCharacters(in: .whitespaces).isEmpty {
                    more.githubBranch = branch
                }
                if let domain = discovered.immichExternalDomain, publicBaseURL.trimmingCharacters(in: .whitespaces).isEmpty {
                    publicBaseURL = domain
                }
                if let commands = discovered.scpCommands { more.scpCommands = commands }
                if let fingerprint = discovered.tlsCertFingerprint { more.tlsCertFingerprint = fingerprint }
            }
            certificateQuestion = nil
        } catch let question as FTPCertificateQuestion {
            testResult = nil
            testError = nil
            certificateQuestion = question
        } catch let change as SFTPHostKeyChanged {
            // Shown with both fingerprints; another test trusts the new
            // key, and so does saving.
            testResult = nil
            testError = nil
            hostKeyChange = change
            testedHostKey = change.seen
        } catch {
            testResult = nil
            testError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func save(thumbnailCleanup: ThumbnailCleanup = .ask) {
        let oldPrefix = oldThumbnailPrefix
        if thumbnailCleanup == .ask, oldPrefix != nil {
            isConfirmingThumbnailCleanup = true
            return
        }
        // Read before saving replaces them: the old folder may be in
        // another bucket, with other keys.
        if thumbnailCleanup == .delete, let oldPrefix, let existing,
           let oldCredentials = try? KeychainService.load(for: existing.id) {
            BucketThumbnails.deleteFolderInBackground(prefix: oldPrefix, config: existing, credentials: oldCredentials)
        }
        var credentials = StorageCredentials(accessKeyId: accessKeyId, secretAccessKey: secretAccessKey, sessionToken: nil)
        if let existing, accessKeyId.isEmpty, secretAccessKey.isEmpty,
           let existingCredentials = try? KeychainService.load(for: existing.id) {
            credentials = existingCredentials
        }
        if isSSH, let sftp = try? sftpCredentials() {
            credentials = sftp
        } else if !isSSH {
            credentials.keyPassphrase = nil
        }
        if preset.kind == .local {
            // No secret: the item only holds tokens such as a short link's.
            credentials = StorageCredentials(accessKeyId: "", secretAccessKey: "", sessionToken: nil)
        } else if usesTokenOnly, !secretAccessKey.isEmpty {
            credentials = StorageCredentials(accessKeyId: "", secretAccessKey: secretAccessKey, sessionToken: nil)
        }
        let config = currentConfig()
        // The Cloudflare token: a typed one, otherwise the saved one, and
        // none once the zone ID is cleared.
        let typedToken = cloudflareToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if config.cloudflareZoneId == nil {
            credentials.cloudflareToken = nil
        } else if !typedToken.isEmpty {
            credentials.cloudflareToken = typedToken
        } else if let existing {
            credentials.cloudflareToken = (try? KeychainService.load(for: existing.id))?.cloudflareToken
        }
        // The short link token: a typed one, otherwise the saved one while
        // the provider stays the same, and none with short links off.
        let typedShortLinkToken = shortLinks.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if config.shortLinks == nil {
            credentials.shortLinkToken = nil
        } else if !typedShortLinkToken.isEmpty {
            credentials.shortLinkToken = typedShortLinkToken
        } else if let existing, savedShortLinkProvider == config.shortLinks?.providerId {
            credentials.shortLinkToken = (try? KeychainService.load(for: existing.id))?.shortLinkToken
        } else {
            credentials.shortLinkToken = nil
        }
        if !config.capabilities.expiryRules {
            // No lifecycle rules where the storage has none.
            ExpiryRuleStore.shared.set(config.id, active: false)
        } else if checkedExpiryRules, checkedConnection == Connection(config) {
            ExpiryRuleStore.shared.set(config.id, durations: expiryDurations)
        } else if let existing, Connection(existing) == Connection(config), accessKeyId.isEmpty {
            // The saved bucket and key, back to what they were before any
            // check here that was about another bucket.
            ExpiryRuleStore.shared.set(config.id, durations: initialExpiryDurations)
        } else {
            // A different bucket or key hasn't been checked for the rules.
            ExpiryRuleStore.shared.set(config.id, active: false)
        }
        onSave(config, credentials)
        if config.usesTrash {
            let manager = appState.uploadManager
            Task { await manager.setUpTrashRule(for: config) }
        }
    }
}

/// Picking a private key file (SFTP), for the destination form and the
/// ShareX import. Only its text is used; the file isn't kept.
enum SSHKeyFilePanel {
    /// The file's text; nil when cancelled, empty when it can't be a key.
    @MainActor
    static func choose() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh", isDirectory: true)
        panel.message = String(localized: "Choose a private key file")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard let data = try? Data(contentsOf: url), data.count < 64 * 1024, let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }
}

enum WatermarkKind: Hashable {
    case off, text, logo
}

extension Watermark.Position {
    var label: String {
        switch self {
        case .topLeft: String(localized: "Top Left")
        case .topRight: String(localized: "Top Right")
        case .bottomLeft: String(localized: "Bottom Left")
        case .bottomRight: String(localized: "Bottom Right")
        case .center: String(localized: "Center")
        }
    }
}

/// What the Check Bucket sheet runs against: the form's settings and keys.
struct BucketCheckRequest: Identifiable {
    let id = UUID()
    let config: DestinationConfig
    let credentials: StorageCredentials
}

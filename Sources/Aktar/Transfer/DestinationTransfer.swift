import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Why a transfer link couldn't be opened.
enum DestinationTransferError: Error, Equatable, LocalizedError {
    /// Not a link (or a broken one), or its contents aren't a destination.
    case notAktarTransfer
    /// Made by an app that writes a newer format.
    case newerVersion
    /// The transfer code didn't decrypt it, or isn't a valid code at all.
    case wrongCode
    /// Its `expiresAt` has passed (with a few minutes for clocks that are off).
    case expired
    /// A folder on this computer: never sent (docs/more-destinations.md,
    /// "QR transfer").
    case staysOnThisComputer

    var errorDescription: String? {
        switch self {
        case .notAktarTransfer: return String(localized: "This isn\u{2019}t an Aktar transfer link.")
        case .newerVersion: return String(localized: "This was shared from a newer version of Aktar. Update Aktar and try again.")
        case .wrongCode: return String(localized: "That code doesn\u{2019}t match. Check it and try again.")
        case .expired: return String(localized: "This transfer link has expired. Make a new one on the other device.")
        case .staysOnThisComputer: return String(localized: "A folder destination stays on this computer.")
        }
    }
}

/// Moves one destination, keys included, to another Aktar (Mac, Windows,
/// iOS, Android) as a QR code or a copied link, encrypted with a short
/// transfer code that's typed on the other device and never part of the
/// link. The format is shared with the other apps; see
/// docs/destination-transfer.md.
///
///     link  = "aktar://import#" + base64url([version][salt 16][nonce 12][ciphertext + tag 16])
///     key   = PBKDF2-HMAC-SHA256(code, salt, 20000 iterations, 32 bytes)
///     AES-256-GCM, additional data "aktar-transfer-v1"
///
/// Deriving the key takes a moment on purpose, so `seal` and `open` belong
/// off the main thread.
enum DestinationTransfer {
    /// What a link carries. `customTemplate` is the app-level template,
    /// sent along when the destination copies with it.
    struct Payload {
        var destination: DestinationConfig
        var credentials: StorageCredentials
        var customTemplate: String?
        /// When the link stops being accepted, in Unix seconds. Set by
        /// `seal`; links from apps before it was added don't have one.
        var expiresAt: Int? = nil
        /// History sync's derived key, when this destination holds the
        /// sync and the sender chose Include History Sync
        /// (docs/history-sync.md, "With a QR transfer"). Optional: older
        /// apps ignore it, the format version stays.
        var sync: SyncKeyMaterial? = nil
        /// The destination's Aktar Edge key (docs/aktar-edge.md), sent
        /// with `destination.edge` so the other device can show counts and
        /// make Edge links. Optional: older apps ignore it.
        var edgeKey: String? = nil
    }

    /// The newest format this app reads. Version 2 is version 1 for a
    /// destination that isn't S3 (WebDAV, SFTP): the same JSON, sent with 2 in
    /// the envelope's first byte and in `v`, so an app that only knows S3
    /// turns it down as made by a newer version instead of importing it
    /// as S3 (docs/storage-backends.md, "Compatibility"). S3 destinations
    /// keep version 1, so older apps still read them. Version 3 is a custom
    /// uploader (docs/custom-uploaders.md, "QR transfer"), which carries
    /// `httpUploader` and has no public base URL, so apps that know only 1
    /// and 2 turn it down the same way.
    /// Version 4 carries the presets of docs/more-destinations.md (FTP,
    /// FTPS, SCP, Nextcloud, GitHub, Immich, pCloud) and their fields; a
    /// custom uploader (Imgur too) stays 3, WebDAV and SFTP 2, S3 1, so
    /// transfers of those between old and new apps keep working.
    static let formatVersion: UInt8 = 4

    /// The version a link for `destination` is sealed with.
    static func formatVersion(for destination: DestinationConfig) -> UInt8 {
        switch destination.preset {
        case .cloudflareR2, .amazonS3, .minIO, .backblazeB2, .digitalOceanSpaces, .customS3: 1
        case .webdav, .sftp: 2
        case .customHTTP: 3
        case .ftp, .ftps, .scp, .nextcloud, .github, .immich, .pcloud, .localFolder: 4
        }
    }
    static let linkPrefix = "aktar://import#"
    /// Crockford base32, which leaves out I, L, O and U.
    static let codeAlphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    static let codeLength = 12
    static let iterations: UInt32 = 20_000

    private static let saltLength = 16
    private static let nonceLength = 12
    private static let tagLength = 16
    private static let headerLength = 1 + saltLength + nonceLength
    private static let additionalData = Data("aktar-transfer-v1".utf8)
    private static let defaultObjectPath = "{year}/{month}/{uuid}.{ext}"
    /// How long a new link is good for, and the leeway for a receiving
    /// device whose clock is off.
    static let lifetime: TimeInterval = 3600
    static let clockSkewAllowance: TimeInterval = 300

    // MARK: - Transfer code

    /// A new random code, 12 characters (60 bits). 32 divides 256, so
    /// masking a random byte picks every character equally often.
    static func generateCode() -> String {
        String(randomBytes(codeLength).map { codeAlphabet[Int($0 & 31)] })
    }

    /// "K7P2QX9M4TRW" as "K7P2-QX9M-4TRW".
    static func displayCode(_ code: String) -> String {
        guard code.count == codeLength else { return code }
        return stride(from: 0, to: codeLength, by: 4)
            .map { offset in String(code.dropFirst(offset).prefix(4)) }
            .joined(separator: "-")
    }

    /// The code field as it's typed: letters and digits only, uppercased,
    /// at most 12 of them, with a hyphen after every four ("K7P2-QX9").
    /// Look-alike letters stay as typed; `normalizeCode` maps them.
    static func formatCodeInput(_ input: String) -> String {
        grouped(codeCharacters(input))
    }

    /// An edit to the code field, as what the field shows afterwards and
    /// where the caret goes. `proposed` and `caret` are the field's text and
    /// caret right after the edit (UTF-16 offsets), `original` and
    /// `originalCaret` right before it. The caret stays after the same code
    /// character it was after, and deleting a hyphen deletes the character
    /// next to it, which the hyphen would otherwise just come back for.
    static func editCodeInput(proposed: String, caret: Int, original: String, originalCaret: Int) -> (text: String, caret: Int) {
        let proposedUTF16 = Array(proposed.utf16)
        let caret = min(max(caret, 0), proposedUTF16.count)
        var characters = codeCharacters(proposed)
        var before = codeCharacters(String(decoding: proposedUTF16[..<caret], as: UTF16.self)).count
        if proposedUTF16.count < original.utf16.count, characters == codeCharacters(original) {
            if caret < originalCaret, before > 0 {
                // Delete backward over a hyphen.
                characters.remove(at: before - 1)
                before -= 1
            } else if caret == originalCaret, before < characters.count {
                // Delete forward over a hyphen.
                characters.remove(at: before)
            }
        }
        characters = Array(characters.prefix(codeLength))
        before = min(before, characters.count)
        return (grouped(characters), before == 0 ? 0 : before + (before - 1) / 4)
    }

    private static func codeCharacters(_ input: String) -> [Character] {
        input.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.map { $0 }
    }

    private static func grouped(_ characters: [Character]) -> String {
        let code = characters.prefix(codeLength)
        return stride(from: 0, to: code.count, by: 4)
            .map { offset in String(code.dropFirst(offset).prefix(4)) }
            .joined(separator: "-")
    }

    /// What was typed, as the 12 characters the key is derived from, or nil
    /// if it can't be a code. Case, spaces and hyphens don't matter, and the
    /// letters people mistake for digits count as those digits.
    static func normalizeCode(_ input: String) -> String? {
        var code = ""
        for character in input.uppercased() {
            switch character {
            case " ", "-": continue
            case "O": code.append("0")
            case "I", "L": code.append("1")
            default: code.append(character)
            }
        }
        guard code.count == codeLength, code.allSatisfy(codeAlphabet.contains) else { return nil }
        return code
    }

    // MARK: - Sealing and opening

    /// The link for `payload`, encrypted with `code` (from `generateCode`).
    /// A fresh salt and nonce every time. It expires an hour after `now`
    /// unless the payload says otherwise.
    static func seal(_ payload: Payload, code: String, now: Date = Date()) throws -> String {
        var payload = payload
        if payload.expiresAt == nil { payload.expiresAt = Int(now.timeIntervalSince1970 + lifetime) }
        return try seal(
            plaintext: encodePayload(payload),
            code: code,
            salt: randomBytes(saltLength),
            nonce: randomBytes(nonceLength),
            version: formatVersion(for: payload.destination)
        )
    }

    static func seal(plaintext: Data, code: String, salt: Data, nonce: Data, version: UInt8 = 1) throws -> String {
        let key = deriveKey(code: code, salt: salt)
        let box = try AES.GCM.seal(plaintext, using: key, nonce: AES.GCM.Nonce(data: nonce), authenticating: additionalData)
        var envelope = Data([version])
        envelope.append(salt)
        envelope.append(nonce)
        envelope.append(box.ciphertext)
        envelope.append(box.tag)
        return linkPrefix + base64URLEncoded(envelope)
    }

    /// The destination in a scanned or pasted link (or just its base64url
    /// part), decrypted with what the user typed as the code. One past its
    /// `expiresAt` (as of `now`) is refused.
    static func open(_ input: String, code: String, now: Date = Date()) throws -> Payload {
        let envelope = try envelope(from: input)
        guard let code = normalizeCode(code) else { throw DestinationTransferError.wrongCode }
        let salt = envelope.subdata(in: 1..<(1 + saltLength))
        let nonce = envelope.subdata(in: (1 + saltLength)..<headerLength)
        let sealed = envelope.subdata(in: headerLength..<envelope.count)
        let plaintext: Data
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: nonce),
                ciphertext: sealed.prefix(sealed.count - tagLength),
                tag: sealed.suffix(tagLength)
            )
            plaintext = try AES.GCM.open(box, using: deriveKey(code: code, salt: salt), authenticating: additionalData)
        } catch {
            throw DestinationTransferError.wrongCode
        }
        let payload = try decodePayload(plaintext)
        if let expiresAt = payload.expiresAt,
           now.timeIntervalSince1970 > TimeInterval(expiresAt) + clockSkewAllowance {
            throw DestinationTransferError.expired
        }
        return payload
    }

    /// The encrypted bytes of a link, checked before any code is asked for,
    /// so a link that can't work is turned away right after it's pasted.
    @discardableResult
    static func envelope(from input: String) throws -> Data {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var encoded = trimmed
        if let hash = trimmed.firstIndex(of: "#") {
            guard trimmed[..<hash].lowercased() == "aktar://import" else { throw DestinationTransferError.notAktarTransfer }
            encoded = String(trimmed[trimmed.index(after: hash)...])
        } else if trimmed.contains(":") {
            throw DestinationTransferError.notAktarTransfer
        }
        guard let data = base64URLDecoded(encoded), data.count >= headerLength + tagLength else {
            throw DestinationTransferError.notAktarTransfer
        }
        switch data[data.startIndex] {
        case 1...formatVersion: return data
        case let version where version > formatVersion: throw DestinationTransferError.newerVersion
        default: throw DestinationTransferError.notAktarTransfer
        }
    }

    /// Whether `string` looks like a transfer link, for filling the field in
    /// from the clipboard.
    static func looksLikeLink(_ string: String) -> Bool {
        string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix(linkPrefix)
    }

    // MARK: - Duplicates

    /// Whether an imported destination still uploads where `existing` does:
    /// the same endpoint (ignoring case, a trailing slash and a missing
    /// https://) and bucket. Updating one that doesn't is worth a warning.
    static func uploadsToSamePlace(_ imported: DestinationConfig, as existing: DestinationConfig) -> Bool {
        comparableEndpoint(imported.endpoint) == comparableEndpoint(existing.endpoint)
            && imported.bucket.trimmingCharacters(in: .whitespacesAndNewlines)
            == existing.bucket.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func comparableEndpoint(_ endpoint: String) -> String {
        var endpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if endpoint.hasPrefix("https://") { endpoint.removeFirst("https://".count) }
        while endpoint.hasSuffix("/") { endpoint.removeLast() }
        return endpoint
    }

    // MARK: - Payload

    static func encodePayload(_ payload: Payload) throws -> Data {
        let config = payload.destination
        guard config.preset.travels else { throw DestinationTransferError.staysOnThisComputer }
        var destination: [String: Any] = [
            "id": config.id.uuidString,
            "name": config.name,
            "preset": config.preset.rawValue,
            "endpoint": config.endpoint,
            "region": config.region,
            "bucket": config.bucket,
            "publicBaseURL": config.publicBaseURL,
            "objectPathTemplate": config.objectPathTemplate,
            "forcePathStyle": config.forcePathStyle,
        ]
        if let accountID = config.accountID, !accountID.isEmpty { destination["accountID"] = accountID }
        if let outputMode = config.outputMode { destination["outputMode"] = outputMode.rawValue }
        if let expiryDays = config.expiryDays { destination["expiryDays"] = expiryDays }
        if let temporaryLink = config.temporaryLink { destination["temporaryLink"] = temporaryLink.rawValue }
        if let imageMetadata = config.imageMetadata { destination["imageMetadata"] = imageMetadata.rawValue }
        if let folderUpload = config.folderUpload { destination["folderUpload"] = folderUpload.rawValue }
        if let processing = config.imageProcessing {
            var object: [String: Any] = ["format": processing.format.rawValue]
            if let quality = processing.quality { object["quality"] = quality }
            if let maxLongEdge = processing.maxLongEdge { object["maxLongEdge"] = maxLongEdge }
            // Without the logo: its file stays on this Mac (docs/watermark.md).
            if let watermark = processing.watermark, let text = watermark.cleanText {
                object["watermark"] = ["text": text, "position": watermark.position.rawValue, "opacity": watermark.opacity, "scale": watermark.scale] as [String: Any]
            }
            destination["imageProcessing"] = object
        }
        if let video = config.videoProcessing, !video.isOff { destination["videoProcessing"] = ["format": video.format.rawValue] }
        if let audio = config.audioProcessing, !audio.isOff { destination["audioProcessing"] = ["format": audio.format.rawValue] }
        if let thumbnails = config.thumbnails { destination["thumbnails"] = thumbnails.rawValue }
        if let prefix = config.thumbnailPrefix { destination["thumbnailPrefix"] = prefix }
        if let routing = config.useFor, !routing.isEmpty {
            destination["useFor"] = ["kinds": routing.kinds.map(\.rawValue), "extensions": routing.extensions]
        }
        if config.shortCache == true { destination["shortCache"] = true }
        if let zone = config.cloudflareZoneId, !zone.isEmpty { destination["cloudflareZoneId"] = zone }
        if let hooks = config.hooks, !hooks.isEmpty {
            destination["hooks"] = hooks.map { ["kind": $0.kind.rawValue, "target": $0.target, "enabled": $0.enabled] as [String: Any] }
        }
        if config.sharePage == true { destination["sharePage"] = true }
        if let encryption = config.encryption { destination["encryption"] = encryption.rawValue }
        // The page look (docs/share-pages.md, part 7); older apps ignore it.
        if let theme = config.pageTheme?.normalized,
           let data = try? JSONEncoder().encode(theme),
           let object = try? JSONSerialization.jsonObject(with: data) {
            destination["pageTheme"] = object
        }
        // On unless it's false (docs/trash.md).
        if config.trash == false { destination["trash"] = false }
        // An SFTP server's key travels with it (docs/storage-backends.md).
        if let hostKey = config.sshHostKey.flatMap(SSHHostKey.normalized) { destination["sshHostKey"] = hostKey }
        // docs/more-destinations.md: format 4's fields, none of them secret.
        if config.preset == .ftps {
            destination["ftpsMode"] = (config.ftpsMode ?? .explicit).rawValue
            if let fingerprint = config.tlsCertFingerprint, !fingerprint.isEmpty { destination["tlsCertFingerprint"] = fingerprint }
        }
        if config.preset == .scp, let commands = config.scpCommands { destination["scpCommands"] = commands }
        if config.preset == .nextcloud, let nextcloud = config.nextcloud {
            destination["nextcloud"] = ["server": nextcloud.server, "userId": nextcloud.userId, "folder": nextcloud.folder, "links": nextcloud.links.rawValue]
        }
        if config.preset == .github, let branch = config.githubBranch, !branch.isEmpty { destination["githubBranch"] = branch }
        if config.preset == .immich, let links = config.immichLinks { destination["immichLinks"] = links.rawValue }
        if config.kind == .http, let provider = config.uploadProvider, !provider.isEmpty { destination["uploadProvider"] = provider }
        // A custom uploader's request and answer, as in destinations.json.
        if config.kind == .http, let uploader = config.httpUploader,
           let data = try? JSONEncoder().encode(uploader),
           let object = try? JSONSerialization.jsonObject(with: data) {
            destination["httpUploader"] = object
        }
        // The same JSON as destinations.json; see docs/short-links.md.
        if let shortLinks = config.shortLinks,
           let data = try? JSONEncoder().encode(shortLinks),
           let object = try? JSONSerialization.jsonObject(with: data) {
            destination["shortLinks"] = object
        }

        var credentials: [String: Any] = [
            "accessKeyId": payload.credentials.accessKeyId,
            "secretAccessKey": payload.credentials.secretAccessKey,
        ]
        if let sessionToken = payload.credentials.sessionToken, !sessionToken.isEmpty {
            credentials["sessionToken"] = sessionToken
        }
        if let token = payload.credentials.cloudflareToken, !token.isEmpty {
            credentials["cloudflareToken"] = token
        }
        if let token = payload.credentials.shortLinkToken, !token.isEmpty, config.shortLinks != nil {
            credentials["shortLinkToken"] = token
        }
        if let passphrase = payload.credentials.keyPassphrase, !passphrase.isEmpty {
            credentials["keyPassphrase"] = passphrase
        }
        // Aktar Edge: the object as in destinations.json, and its key with
        // the other secrets. Never one without the other.
        if config.kind == .s3, let edge = config.edge, let key = payload.edgeKey, EdgeKeys.looksValid(key),
           let data = try? JSONEncoder().encode(edge),
           let object = try? JSONSerialization.jsonObject(with: data) {
            destination["edge"] = object
            credentials["edgeKey"] = key
        }

        var root: [String: Any] = ["v": Int(formatVersion(for: config)), "destination": destination, "credentials": credentials]
        if config.outputMode == .custom, let template = payload.customTemplate {
            root["customTemplate"] = template
        }
        if let expiresAt = payload.expiresAt { root["expiresAt"] = expiresAt }
        if let sync = payload.sync {
            root["sync"] = ["id": sync.syncID, "epoch": sync.epoch, "key": base64URLEncoded(sync.key)] as [String: Any]
        }
        return try JSONSerialization.data(withJSONObject: root, options: [.withoutEscapingSlashes])
    }

    /// Lenient: unknown fields are ignored, and an optional field with a
    /// value this app doesn't know is left unset rather than failing the
    /// whole import. Only what a destination can't work without is required.
    static func decodePayload(_ data: Data) throws -> Payload {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DestinationTransferError.notAktarTransfer
        }
        if let version = int(root["v"]), version > Int(formatVersion) { throw DestinationTransferError.newerVersion }
        // A folder on another computer means nothing here.
        if let object = root["destination"] as? [String: Any], string(object["preset"]) == ProviderPreset.localFolder.rawValue {
            throw DestinationTransferError.staysOnThisComputer
        }
        guard let object = root["destination"] as? [String: Any],
              let keys = root["credentials"] as? [String: Any],
              let id = string(object["id"]).flatMap(UUID.init(uuidString:)),
              let name = string(object["name"]),
              let preset = string(object["preset"]).flatMap(ProviderPreset.init(rawValue:)), preset.travels,
              let endpoint = string(object["endpoint"]),
              // Only S3 and GitHub (owner/repo) need a bucket; another kind
              // sends an empty one or its folder.
              let bucket = preset.kind == .s3 || preset == .github ? string(object["bucket"]) : object["bucket"] as? String ?? "",
              // A custom uploader has no public base URL; Nextcloud,
              // Immich and pCloud may have none.
              let publicBaseURL = preset.kind == .http ? "" : preset.requiresPublicBaseURL ? string(object["publicBaseURL"]) : object["publicBaseURL"] as? String ?? "",
              !preset.requiresPublicBaseURL || PublicURLResolver.isValidBaseURL(publicBaseURL),
              publicBaseURL.isEmpty || PublicURLResolver.isValidBaseURL(publicBaseURL),
              // Tokens without a user name: a custom uploader, GitHub,
              // Immich, pCloud.
              let accessKeyId = Self.tokenOnly(preset) ? keys["accessKeyId"] as? String ?? "" : string(keys["accessKeyId"]),
              let secretAccessKey = preset.kind == .http ? keys["secretAccessKey"] as? String ?? "" : string(keys["secretAccessKey"]) else {
            throw DestinationTransferError.notAktarTransfer
        }
        // Nextcloud can't work without its server and user; its endpoint
        // is built from them.
        var nextcloud: NextcloudSettings?
        if preset == .nextcloud {
            guard let raw = object["nextcloud"] as? [String: Any], let server = string(raw["server"]),
                  WebDAVBackend.problem(withServerURL: server) == nil else {
                throw DestinationTransferError.notAktarTransfer
            }
            nextcloud = NextcloudSettings(
                server: server,
                userId: string(raw["userId"]) ?? "",
                folder: raw["folder"] as? String ?? NextcloudSettings.defaultFolder,
                links: string(raw["links"]).flatMap(NextcloudSettings.Links.init(rawValue:)) ?? .page
            )
        }
        // A custom uploader can't work without a definition this app can run.
        var httpUploader: HTTPUploader?
        if preset.kind == .http {
            guard let raw = object["httpUploader"],
                  let data = try? JSONSerialization.data(withJSONObject: raw),
                  let uploader = try? JSONDecoder().decode(HTTPUploader.self, from: data),
                  uploader.problem() == nil, uploader.endpointProblem(endpoint) == nil else {
                throw DestinationTransferError.notAktarTransfer
            }
            httpUploader = uploader
        }

        var destination = DestinationConfig(
            id: id,
            name: name,
            preset: preset,
            accountID: string(object["accountID"]),
            endpoint: endpoint,
            region: string(object["region"]) ?? preset.defaultRegion,
            bucket: bucket,
            publicBaseURL: publicBaseURL,
            objectPathTemplate: string(object["objectPathTemplate"]) ?? defaultObjectPath,
            forcePathStyle: bool(object["forcePathStyle"]) ?? preset.defaultForcePathStyle,
            isDefault: false,
            outputMode: string(object["outputMode"]).flatMap(OutputMode.init(rawValue:)),
            expiryDays: int(object["expiryDays"]).flatMap { UploadExpiry.isValid($0) ? $0 : nil },
            temporaryLink: int(object["temporaryLink"]).flatMap { TemporaryLinkDuration(rawValue: Int64($0)) },
            imageMetadata: string(object["imageMetadata"]).flatMap(ImageMetadataPolicy.init(rawValue:)),
            folderUpload: string(object["folderUpload"]).flatMap(FolderUploadMode.init(rawValue:)),
            imageProcessing: imageProcessing(object["imageProcessing"]),
            thumbnails: string(object["thumbnails"]).flatMap(ThumbnailMode.init(rawValue:)),
            thumbnailPrefix: string(object["thumbnailPrefix"]).flatMap {
                ThumbnailKeys.problem(withPrefix: $0) == nil ? ThumbnailKeys.normalizedPrefix($0) : nil
            },
            useFor: useFor(object["useFor"]),
            shortCache: bool(object["shortCache"]) == true ? true : nil,
            cloudflareZoneId: string(object["cloudflareZoneId"]).flatMap { zone in
                zone.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) } ? zone : nil
            },
            hooks: hooks(object["hooks"]),
            shortLinks: shortLinks(object["shortLinks"]),
            sharePage: bool(object["sharePage"]) == true ? true : nil,
            encryption: string(object["encryption"]).flatMap(ShareEncryption.Mode.init(rawValue:)),
            sshHostKey: preset.kind == .sftp || preset == .scp ? string(object["sshHostKey"]).flatMap(SSHHostKey.normalized) : nil,
            trash: bool(object["trash"]) == false ? false : nil,
            httpUploader: httpUploader,
            uploadProvider: preset.kind == .http ? string(object["uploadProvider"]) : nil,
            ftpsMode: preset == .ftps ? string(object["ftpsMode"]).flatMap(FTPSMode.init(rawValue:)) ?? .explicit : nil,
            tlsCertFingerprint: preset == .ftps ? string(object["tlsCertFingerprint"]).flatMap { $0.hasPrefix("SHA256:") ? $0 : nil } : nil,
            scpCommands: preset == .scp ? bool(object["scpCommands"]) : nil,
            nextcloud: nextcloud,
            githubBranch: preset == .github ? string(object["githubBranch"]) : nil,
            immichLinks: preset == .immich ? string(object["immichLinks"]).flatMap(ImmichLinks.init(rawValue:)) : nil,
            pageTheme: pageTheme(object["pageTheme"])
        )
        // An unknown format reads as off (docs/screen-recording.md, part 3).
        destination.videoProcessing = (object["videoProcessing"] as? [String: Any]).flatMap { string($0["format"]) }
            .flatMap(VideoProcessing.Format.init(rawValue:)).flatMap { $0 == .original ? nil : VideoProcessing(format: $0) }
        destination.audioProcessing = (object["audioProcessing"] as? [String: Any]).flatMap { string($0["format"]) }
            .flatMap(AudioProcessing.Format.init(rawValue:)).flatMap { $0 == .original ? nil : AudioProcessing(format: $0) }
        // Aktar Edge, only with its key: without it the other device could
        // do nothing with the Worker.
        var edgeKey: String?
        if preset.kind == .s3, let key = string(keys["edgeKey"]), EdgeKeys.looksValid(key),
           let raw = object["edge"] as? [String: Any],
           let data = try? JSONSerialization.data(withJSONObject: raw),
           let edge = try? JSONDecoder().decode(EdgeSettings.self, from: data) {
            destination.edge = edge
            edgeKey = key
        }
        let credentials = StorageCredentials(
            accessKeyId: accessKeyId,
            secretAccessKey: secretAccessKey,
            sessionToken: string(keys["sessionToken"]),
            cloudflareToken: string(keys["cloudflareToken"]),
            shortLinkToken: destination.shortLinks == nil ? nil : string(keys["shortLinkToken"]),
            keyPassphrase: preset.kind == .sftp || preset == .scp ? string(keys["keyPassphrase"]) : nil
        )
        return Payload(
            destination: destination,
            credentials: credentials,
            customTemplate: string(root["customTemplate"]),
            expiresAt: int(root["expiresAt"]),
            sync: syncKey(root["sync"]),
            edgeKey: edgeKey
        )
    }

    /// Lenient: a field of the wrong type, an unknown preset, or a colour or
    /// address the page would refuse is dropped; nil when nothing is left.
    private static func pageTheme(_ value: Any?) -> PageTheme? {
        guard let value, JSONSerialization.isValidJSONObject(value as Any),
              let data = try? JSONSerialization.data(withJSONObject: value),
              let theme = try? JSONDecoder().decode(PageTheme.self, from: data) else { return nil }
        return theme.normalized
    }

    /// Lenient: anything missing or of the wrong type drops the field.
    private static func syncKey(_ value: Any?) -> SyncKeyMaterial? {
        guard let object = value as? [String: Any], let id = string(object["id"]), let epoch = int(object["epoch"]), epoch >= 1,
              let key = string(object["key"]).flatMap(base64URLDecoded), key.count == 32 else { return nil }
        return SyncKeyMaterial(key: key, syncID: id, epoch: epoch)
    }

    /// An unknown format drops the whole setting; a quality or size the
    /// pickers don't offer is turned off on its own.
    private static func imageProcessing(_ value: Any?) -> ImageProcessing? {
        guard let object = value as? [String: Any],
              let format = string(object["format"]).flatMap(ImageProcessing.Format.init(rawValue:)) else { return nil }
        let processing = ImageProcessing(
            format: format,
            quality: int(object["quality"]).flatMap { ImageProcessing.qualityOptions.contains($0) ? $0 : nil },
            maxLongEdge: int(object["maxLongEdge"]).flatMap { ImageProcessing.sizeOptions.contains($0) ? $0 : nil },
            watermark: watermark(object["watermark"])
        )
        return processing.isOff ? nil : processing
    }

    /// Text only: a logo never travels. Nil without text.
    private static func watermark(_ value: Any?) -> Watermark? {
        guard let object = value as? [String: Any] else { return nil }
        let watermark = Watermark(
            text: string(object["text"]),
            position: string(object["position"]).flatMap(Watermark.Position.init(rawValue:)) ?? .bottomRight,
            opacity: Watermark.nearest(int(object["opacity"]) ?? 50, in: Watermark.opacityOptions),
            scale: Watermark.nearest(int(object["scale"]) ?? 20, in: Watermark.scaleOptions)
        )
        guard let text = watermark.cleanText else { return nil }
        var cleaned = watermark
        cleaned.text = text
        return cleaned
    }

    /// Unknown kinds and invalid extensions are dropped; nothing left is nil.
    private static func useFor(_ value: Any?) -> FileRouting? {
        guard let object = value as? [String: Any] else { return nil }
        let kinds = (object["kinds"] as? [Any] ?? []).compactMap { ($0 as? String).flatMap(FileRouting.Kind.init(rawValue:)) }
        let extensions = (object["extensions"] as? [Any] ?? []).compactMap { $0 as? String }
        let routing = FileRouting(kinds: FileRouting.orderedKinds(kinds), extensions: FileRouting.normalizedExtensions(extensions))
        return routing.isEmpty ? nil : routing
    }

    /// Hooks this app could run: an unknown kind, a webhook address that
    /// would be refused, or a script path is dropped.
    private static func hooks(_ value: Any?) -> [WatchHook]? {
        let hooks = (value as? [Any] ?? []).compactMap { item -> WatchHook? in
            guard let object = item as? [String: Any],
                  let kind = string(object["kind"]).flatMap(WatchHook.Kind.init(rawValue:)),
                  let target = string(object["target"]) else { return nil }
            switch kind {
            case .webhook: guard WatchHookAddress.check(target) == .allowed else { return nil }
            case .script: guard !target.contains("/") else { return nil }
            }
            return WatchHook(kind: kind, target: target, enabled: bool(object["enabled"]) ?? true)
        }
        return hooks.isEmpty ? nil : hooks
    }

    /// Settings this app can use: a provider it knows, or a custom
    /// definition it can read. Anything else leaves short links off.
    private static func shortLinks(_ value: Any?) -> ShortLinkSettings? {
        guard let object = value as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: object),
              let settings = try? JSONDecoder().decode(ShortLinkSettings.self, from: data),
              settings.definition != nil else { return nil }
        return settings
    }

    // MARK: - JSON values

    /// Presets whose credential is a token alone (`accessKeyId` empty).
    private static func tokenOnly(_ preset: ProviderPreset) -> Bool {
        switch preset {
        case .customHTTP, .github, .immich, .pcloud: return true
        default: return false
        }
    }

    private static func string(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        return string
    }

    /// JSON true and false come back as NSNumbers too, so they're told
    /// apart from numbers by type.
    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func int(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, !isBoolean(number) else { return nil }
        let double = number.doubleValue
        guard double.rounded() == double, abs(double) < 1e15 else { return nil }
        return Int(double)
    }

    private static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, isBoolean(number) else { return nil }
        return number.boolValue
    }

    // MARK: - Primitives

    private static func deriveKey(code: String, salt: Data) -> SymmetricKey {
        let password = Array(code.utf8).map { CChar(bitPattern: $0) }
        var key = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { saltBytes in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                password, password.count,
                saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                iterations,
                &key, key.count
            )
        }
        precondition(status == kCCSuccess, "PBKDF2 failed (\(status))")
        return SymmetricKey(data: key)
    }

    private static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) != errSecSuccess {
            // Also a CSPRNG on Apple platforms.
            var generator = SystemRandomNumberGenerator()
            bytes = bytes.map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        }
        return Data(bytes)
    }

    static func base64URLEncoded(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64URLDecoded(_ string: String) -> Data? {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard !string.isEmpty, string.allSatisfy(allowed.contains) else { return nil }
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }
}

// MARK: - Import review

/// What an imported destination brings that decides where files and links
/// go, listed before it's saved. Someone else made the link, so its
/// webhooks and scripts come in turned off, and its "Use for" rules and
/// output template are left out, unless the user keeps them.
extension DestinationTransfer.Payload {
    /// Where uploads are stored.
    var endpointHost: String { Self.host(destination.endpoint) }
    /// Where links point.
    var publicHost: String { Self.host(destination.publicBaseURL) }

    /// The shortener every link is sent to, when short links are on.
    var shortLinkHost: String? {
        guard let settings = destination.shortLinks, let definition = settings.definition else { return nil }
        guard let base = try? ShortLinkRequestBuilder.baseURL(definition: definition, settings: settings) else {
            return definition.name
        }
        return Self.host(base)
    }

    var webhookHosts: [String] {
        (destination.hooks ?? []).filter { $0.kind == .webhook }.map { Self.host($0.target) }
    }

    var scriptNames: [String] {
        (destination.hooks ?? []).filter { $0.kind == .script }.map(\.target)
    }

    /// As saved: the hooks kept (each still on or off as it came) or all
    /// turned off, and "Use for" and the template kept or dropped. When it
    /// updates a destination that's already here, what isn't kept stays as
    /// that destination had it instead.
    func reviewed(keepHooks: Bool, keepUseFor: Bool, keepTemplate: Bool, updating existing: DestinationConfig? = nil) -> Self {
        var payload = self
        if !keepHooks {
            if let existing {
                payload.destination.hooks = existing.hooks
            } else {
                payload.destination.hooks = destination.hooks?.map { hook in
                    var hook = hook
                    hook.enabled = false
                    return hook
                }
            }
        }
        if !keepUseFor { payload.destination.useFor = existing?.useFor }
        if !keepTemplate { payload.customTemplate = nil }
        return payload
    }

    private static func host(_ address: String) -> String {
        URL(string: address)?.host ?? address
    }
}

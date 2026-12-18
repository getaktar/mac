import Foundation

/// One copy of an upload on a mirror destination (docs/mirror-destinations.md,
/// "Upload flow", step 3). Kept on the record as `mirrorCopies` and carried
/// by History Sync as it is.
struct MirrorCopy: Codable, Equatable, Sendable, Identifiable {
    enum Status: String, Codable, Sendable {
        case done
        case failed
        case pending
    }

    var destinationId: String
    var destinationName: String
    /// Chosen on the first try and kept, so a retry writes the same key;
    /// nil until then.
    var objectKey: String?
    /// The copy's own link, once it's there.
    var url: String?
    var status: Status
    var error: String?

    var id: String { destinationId }

    static func decodeList(_ json: String?) -> [MirrorCopy] {
        guard let data = json?.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([MirrorCopy].self, from: data)) ?? []
    }

    static func encodeList(_ copies: [MirrorCopy]) -> String? {
        guard !copies.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(copies)).flatMap { String(data: $0, encoding: .utf8) }
    }
}

/// Which destinations get copies and which one takes a failed upload
/// (docs/mirror-destinations.md, "Settings" and "Upload flow").
enum MirrorRules {
    static let maxMirrors = 3

    /// Whether `target` may hold copies of (or take failed uploads for)
    /// `source`: never itself, and an encrypting destination only hands its
    /// files to one that encrypts too, so a sealed file never lands next to
    /// a readable copy's settings.
    static func canHold(_ target: DestinationConfig, for source: DestinationConfig) -> Bool {
        target.id != source.id && (source.encryption == nil || target.encryption != nil)
    }

    /// A copy is written at a key from the mirror's own path template, so
    /// only destinations that take keys can be mirrors (not custom
    /// uploaders or Immich, where the service names the file).
    static func canMirror(_ target: DestinationConfig, for source: DestinationConfig) -> Bool {
        canHold(target, for: source) && target.capabilities.keys
    }

    /// The destinations the form offers as mirrors of `destination`.
    static func mirrorCandidates(for destination: DestinationConfig, among all: [DestinationConfig]) -> [DestinationConfig] {
        all.filter { canMirror($0, for: destination) }
    }

    /// The destinations the form offers as its fallback.
    static func fallbackCandidates(for destination: DestinationConfig, among all: [DestinationConfig]) -> [DestinationConfig] {
        all.filter { canHold($0, for: destination) }
    }

    /// `destination` with ids that can't be used dropped: unknown ones, itself,
    /// repeats, a mirror that is also the fallback, ones the encryption
    /// rule refuses, and mirrors past the third. Run on load and at upload
    /// time, since a destination may have been deleted or changed since.
    static func sanitized(_ destination: DestinationConfig, among all: [DestinationConfig]) -> DestinationConfig {
        var result = destination
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if let fallback = destination.fallback {
            if let target = byID[fallback], canHold(target, for: destination) {
                result.fallback = fallback
            } else {
                result.fallback = nil
            }
        }
        var mirrors: [UUID] = []
        for id in destination.mirrors ?? [] where !mirrors.contains(id) && id != result.fallback {
            guard let target = byID[id], canMirror(target, for: destination) else { continue }
            mirrors.append(id)
            if mirrors.count == maxMirrors { break }
        }
        result.mirrors = mirrors.isEmpty ? nil : mirrors
        return result
    }

    /// Where copies of an upload go. `took` is the destination that took
    /// it: `primary`, or its fallback, which then gets no copy of its own.
    /// The fallback's own mirrors are never followed.
    static func mirrors(of primary: DestinationConfig, took: DestinationConfig, among all: [DestinationConfig]) -> [DestinationConfig] {
        let clean = sanitized(primary, among: all)
        return (clean.mirrors ?? []).compactMap { id in
            guard id != took.id else { return nil }
            return all.first { $0.id == id }
        }
    }

    /// The destination that takes `primary`'s failed uploads, if any.
    static func fallback(of primary: DestinationConfig, among all: [DestinationConfig]) -> DestinationConfig? {
        guard let id = sanitized(primary, among: all).fallback else { return nil }
        return all.first { $0.id == id }
    }

    /// What is known about a failed upload when deciding on the fallback.
    struct Failure: Equatable {
        var cancelled = false
        /// Refused by a rule here (a Before Upload script, a key that may
        /// not be used): another destination would refuse it the same way.
        var refusedByRule = false
        var isReplace = false
        var isFileRequest = false
        /// Already the fallback's try: fallbacks aren't followed further.
        var isFallbackTry = false
        /// Offline: the upload waits for the network instead.
        var offline = false
    }

    static func usesFallback(_ failure: Failure) -> Bool {
        !failure.cancelled && !failure.refusedByRule && !failure.isReplace && !failure.isFileRequest
            && !failure.isFallbackTry && !failure.offline
    }

    /// The key of a copy on `mirror`: its own path template, or for a file
    /// of a folder kept with its structure, the mirror's folder prefix and
    /// the file's path in the folder. An encrypted upload keeps its random
    /// key, which ignores templates anyway.
    static func key(
        on mirror: DestinationConfig,
        filename: String,
        hashes: ContentHashes = ContentHashes(),
        folderPrefix: String? = nil,
        folderPath: String? = nil,
        encryptedKey: String? = nil,
        date: Date = .now
    ) -> String {
        if let encryptedKey { return encryptedKey }
        if let folderPrefix, let folderPath { return folderPrefix + folderPath }
        return ObjectKeyGenerator.generate(template: mirror.objectPathTemplate, originalFilename: filename, date: date, hashes: hashes)
    }

    /// Whether the copy's key needs the file's hashes.
    static func needsHashes(_ mirror: DestinationConfig) -> (md5: Bool, sha256: Bool) {
        (ObjectKeyGenerator.usesMD5(mirror.objectPathTemplate), ObjectKeyGenerator.usesSHA256(mirror.objectPathTemplate))
    }
}

/// Copies an upload's bytes to mirror destinations. Separate from the
/// upload manager so the tests can run it on folders.
struct MirrorCopier: Sendable {
    /// Makes the backend for a destination (the Keychain's credentials in
    /// the app).
    var backend: @Sendable (DestinationConfig) throws -> any StorageBackend

    /// Writes `file` to `mirror` for `copy` (which may already have its
    /// key from an earlier try) and returns the copy as it ended. Never
    /// throws: a failure is recorded on the copy.
    func copy(
        _ copy: MirrorCopy,
        file: URL,
        filename: String,
        contentType: String,
        to mirror: DestinationConfig,
        folderPrefix: String? = nil,
        folderPath: String? = nil,
        encryptedKey: String? = nil,
        onKeyChosen: @Sendable (String) async -> Void = { _ in }
    ) async -> MirrorCopy {
        var result = copy
        result.destinationName = mirror.name
        do {
            let provider = try backend(mirror)
            var key: String
            if let chosen = copy.objectKey {
                key = chosen
            } else {
                let wants = MirrorRules.needsHashes(mirror)
                let hashes = (wants.md5 || wants.sha256) && encryptedKey == nil
                    ? try ContentHasher.hashes(of: file, md5: wants.md5, sha256: wants.sha256)
                    : ContentHashes()
                key = MirrorRules.key(on: mirror, filename: filename, hashes: hashes, folderPrefix: folderPrefix, folderPath: folderPath, encryptedKey: encryptedKey)
                // A key without a unique part may be taken: it's numbered
                // rather than written over, as uploads are.
                if encryptedKey == nil, folderPrefix == nil, mirror.capabilities.exists, !ObjectKeyGenerator.hasUniqueToken(mirror.objectPathTemplate) {
                    key = try await Self.freeKey(key, provider: provider)
                }
                await onKeyChosen(key)
            }
            if SyncLayout.isSyncKey(key) { throw UserKeyProblem.syncFolder }
            result.objectKey = key
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
            var sent: UploadResult?
            if size > S3Provider.multipartThreshold, let s3 = provider.s3(for: \.multipart) {
                try await MultipartUploader.upload(
                    provider: s3, fileURL: file, fileSize: size, objectKey: key, contentType: contentType,
                    session: nil, identity: nil, reporter: ProgressReporter(total: size, report: nil)
                )
            } else {
                sent = try await provider.upload(fileURL: file, objectKey: key, contentType: contentType, onlyIfNew: false, progress: nil)
            }
            let link: URL? = mirror.capabilities.keyLinks
                ? PublicURLResolver.resolve(baseURL: mirror.publicBaseURL, objectKey: key)
                : sent?.publicURL
            result.url = link?.absoluteString
            result.status = .done
            result.error = nil
        } catch {
            result.status = .failed
            result.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        return result
    }

    /// Runs every pending copy in `copies`, one at a time. `source` gives
    /// the bytes (nil when they're gone, which fails what's left);
    /// `update` is told after each copy so progress is saved as it goes.
    func run(
        _ copies: [MirrorCopy],
        destinations: [DestinationConfig],
        source: @Sendable () async -> URL?,
        filename: String,
        contentType: String,
        folderPrefix: @Sendable (DestinationConfig) -> String? = { _ in nil },
        folderPath: String? = nil,
        encryptedKey: String? = nil,
        update: @Sendable ([MirrorCopy]) async -> Void
    ) async -> [MirrorCopy] {
        var copies = copies
        guard copies.contains(where: { $0.status == .pending }) else { return copies }
        let file = await source()
        for index in copies.indices where copies[index].status == .pending {
            guard let mirror = destinations.first(where: { $0.id.uuidString.caseInsensitiveCompare(copies[index].destinationId) == .orderedSame }) else {
                copies[index].status = .failed
                copies[index].error = MirrorMessages.destinationGone
                await update(copies)
                continue
            }
            guard let file else {
                copies[index].status = .failed
                copies[index].error = MirrorMessages.originalGone
                await update(copies)
                continue
            }
            copies[index] = await copy(
                copies[index], file: file, filename: filename, contentType: contentType, to: mirror,
                folderPrefix: folderPath == nil ? nil : folderPrefix(mirror), folderPath: folderPath, encryptedKey: encryptedKey
            )
            await update(copies)
        }
        return copies
    }

    /// Failed copies go back to pending, for Retry Copies.
    static func retrying(_ copies: [MirrorCopy]) -> [MirrorCopy] {
        copies.map { copy in
            var copy = copy
            if copy.status == .failed {
                copy.status = .pending
                copy.error = nil
            }
            return copy
        }
    }

    /// The pending copies for a new upload.
    static func pending(for mirrors: [DestinationConfig]) -> [MirrorCopy] {
        mirrors.map { MirrorCopy(destinationId: $0.id.uuidString, destinationName: $0.name, objectKey: nil, url: nil, status: .pending, error: nil) }
    }

    /// `key`, or "name 2.ext", "name 3.ext"... when it's taken.
    static func freeKey(_ key: String, provider: any StorageBackend) async throws -> String {
        let directory = (key as NSString).deletingLastPathComponent
        let name = (key as NSString).lastPathComponent
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = key
        var counter = 2
        while try await provider.objectExists(key: candidate), counter < 1000 {
            let numbered = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            candidate = directory.isEmpty ? numbered : directory + "/" + numbered
            counter += 1
        }
        return candidate
    }

    /// Deletes the done copies of a deleted upload. `trash` moves one to
    /// its destination's trash instead, when that destination keeps one.
    /// `deleted` is told of each copy deleted for good (not one moved to a
    /// trash). Returns the copies that couldn't be deleted, with why.
    func deleteCopies(
        _ copies: [MirrorCopy],
        destinations: [DestinationConfig],
        trash: @Sendable (String, DestinationConfig, any StorageBackend) async throws -> Bool = { _, _, _ in false },
        deleted: @Sendable (String, DestinationConfig, any StorageBackend) async -> Void = { _, _, _ in }
    ) async -> [(copy: MirrorCopy, error: String)] {
        var failures: [(copy: MirrorCopy, error: String)] = []
        for copy in copies where copy.status == .done {
            guard let key = copy.objectKey,
                  let mirror = destinations.first(where: { $0.id.uuidString.caseInsensitiveCompare(copy.destinationId) == .orderedSame }) else { continue }
            do {
                let provider = try backend(mirror)
                if try await trash(key, mirror, provider) { continue }
                try await provider.delete(objectKey: key)
                await deleted(key, mirror, provider)
            } catch {
                failures.append((copy, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            }
        }
        return failures
    }
}

enum MirrorMessages {
    static var originalGone: String { String(localized: "The original file is gone.") }
    static var destinationGone: String { String(localized: "This destination was removed.") }
}

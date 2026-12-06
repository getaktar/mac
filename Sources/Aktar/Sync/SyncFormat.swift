import Foundation

/// Where sync files live in the storage and what their names mean
/// (docs/history-sync.md, "Layout in the storage").
enum SyncLayout {
    /// Every sync file is under this folder; the bucket browser hides it and
    /// uploads, moves and sweeps never touch it.
    static let rootPrefix = ".aktar/sync/"
    static let headerKey = rootPrefix + "sync.json"

    /// Whether `key` is inside `.aktar/sync/` (or is that folder).
    static func isSyncKey(_ key: String) -> Bool {
        key.hasPrefix(rootPrefix) || key == ".aktar/sync"
    }

    static func groupPrefix(_ syncID: String) -> String { rootPrefix + syncID + "/" }
    static func devicePrefix(_ syncID: String, _ deviceID: String) -> String { groupPrefix(syncID) + deviceID + "/" }

    static func seqString(_ seq: Int) -> String {
        let digits = String(seq)
        return String(repeating: "0", count: max(0, 10 - digits.count)) + digits
    }

    static func segmentName(epoch: Int, seq: Int) -> String { "s-\(epoch)-\(seqString(seq)).aks" }
    static func snapshotName(epoch: Int, seq: Int) -> String { "snap-\(epoch)-\(seqString(seq)).aks" }
    static let deviceName = "device.aks"

    /// The path below `.aktar/sync/` that goes into the AAD.
    static func path(syncID: String, deviceID: String, name: String) -> String {
        syncID + "/" + deviceID + "/" + name
    }

    enum FileName: Equatable, Hashable, Sendable {
        case segment(epoch: Int, seq: Int)
        case snapshot(epoch: Int, seq: Int)
        case device

        var type: SyncCrypto.FileType {
            switch self {
            case .segment: .segment
            case .snapshot: .snapshot
            case .device: .device
            }
        }
    }

    /// What a file name in a device folder is; nil for names that don't
    /// match (temporary files, provider conflict copies, newer files).
    static func parse(name: String) -> FileName? {
        if name == deviceName { return .device }
        let kind: String
        let rest: Substring
        if name.hasPrefix("s-") {
            kind = "s"
            rest = name.dropFirst(2)
        } else if name.hasPrefix("snap-") {
            kind = "snap"
            rest = name.dropFirst(5)
        } else {
            return nil
        }
        guard rest.hasSuffix(".aks") else { return nil }
        let body = rest.dropLast(4)
        let parts = body.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[0].allSatisfy(\.isASCII), parts[0].allSatisfy(\.isNumber),
              parts[1].count == 10, parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
              let epoch = Int(parts[0]), epoch >= 1, let seq = Int(parts[1]) else { return nil }
        // "01" isn't a name any app writes.
        guard String(epoch) == parts[0] else { return nil }
        return kind == "s" ? .segment(epoch: epoch, seq: seq) : .snapshot(epoch: epoch, seq: seq)
    }

    /// A key under the group folder split into device id and file name.
    static func split(key: String, syncID: String) -> (device: String, name: String)? {
        let prefix = groupPrefix(syncID)
        guard key.hasPrefix(prefix) else { return nil }
        let rest = key.dropFirst(prefix.count)
        let parts = rest.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    /// 22 characters of [0-9A-Za-z], as encrypted-link key names.
    static func makeSyncID() -> String { ShortCode.make(length: 22) }

    static func makeDeviceID() -> String { UUID().uuidString }
}

/// `.aktar/sync/sync.json`, plaintext (docs/history-sync.md, "sync.json").
struct SyncHeader: Equatable, Sendable {
    var version: Int = 1
    var id: String
    var epoch: Int
    var kdf: String = "pbkdf2-sha256"
    var iterations: Int = SyncCrypto.iterations
    var salt: Data
    var check: String
    var createdAt: Int64
    var changedAt: Int64

    static let maxSize = 16 * 1024

    enum ReadError: Error, Equatable {
        /// Set up by a newer version of Aktar: nothing is written.
        case newer
        /// Missing or wrong-typed fields, or not JSON: Reset is the way out.
        case damaged
    }

    static func decode(_ data: Data) throws -> SyncHeader {
        guard data.count <= maxSize, case .object(let root)? = SyncJSON.parse(data) else { throw ReadError.damaged }
        if let version = root["aktarSync"]?.intValue, version > 1 { throw ReadError.newer }
        guard let id = root["id"]?.stringValue, !id.isEmpty,
              let epoch = root["epoch"]?.intValue, epoch >= 1, epoch <= Int64(UInt32.max),
              let saltString = root["salt"]?.stringValue, let salt = SyncCrypto.fromBase64URL(saltString), !salt.isEmpty,
              let check = root["check"]?.stringValue, !check.isEmpty else { throw ReadError.damaged }
        let kdf = root["kdf"]?.stringValue ?? "pbkdf2-sha256"
        guard kdf == "pbkdf2-sha256" else { throw ReadError.damaged }
        let iterations = root["iterations"]?.intValue ?? Int64(SyncCrypto.iterations)
        guard iterations >= Int64(SyncCrypto.minIterations), iterations <= Int64(SyncCrypto.maxIterations) else { throw ReadError.damaged }
        return SyncHeader(
            id: id, epoch: Int(epoch), kdf: kdf, iterations: Int(iterations), salt: salt, check: check,
            createdAt: root["createdAt"]?.intValue ?? 0, changedAt: root["changedAt"]?.intValue ?? 0
        )
    }

    func encode() -> Data {
        let object: SyncJSON = [
            "aktarSync": .int(Int64(version)),
            "id": .string(id),
            "epoch": .int(Int64(epoch)),
            "kdf": .string(kdf),
            "iterations": .int(Int64(iterations)),
            "salt": .string(SyncCrypto.base64URL(salt)),
            "check": .string(check),
            "createdAt": .int(createdAt),
            "changedAt": .int(changedAt),
        ]
        return object.canonicalData
    }
}

/// `device.aks`'s JSON.
struct SyncDeviceInfo: Equatable, Sendable {
    var name: String
    var platform: String
    var app: String
    var at: Int64
    var left: Bool

    func json() -> Data {
        let object: SyncJSON = ["v": 1, "name": .string(name), "platform": .string(platform), "app": .string(app), "at": .int(at), "left": .bool(left)]
        return object.canonicalData
    }

    /// Lenient: missing fields read as empty. `v` above 1 is newer.
    static func decode(_ data: Data) throws -> SyncDeviceInfo {
        guard case .object(let root)? = SyncJSON.parse(data) else { throw SyncCrypto.OpenError.damaged }
        if let version = root["v"]?.intValue, version > 1 { throw SyncCrypto.OpenError.newer }
        return SyncDeviceInfo(
            name: root["name"]?.stringValue ?? "",
            platform: root["platform"]?.stringValue ?? "",
            app: root["app"]?.stringValue ?? "",
            at: root["at"]?.intValue ?? 0,
            left: root["left"]?.boolValue ?? false
        )
    }
}

/// A segment's or snapshot's JSON.
struct SyncFileContents: Sendable {
    var type: String
    var device: String
    var seq: Int
    var epoch: Int
    var at: Int64
    var covers: [String: Int]
    /// Type name to its entities, as raw JSON (merged by `SyncMerge`).
    var entities: [String: [SyncJSON]]

    func json() -> Data {
        var root: [String: SyncJSON] = [
            "v": 1,
            "type": .string(type),
            "device": .string(device),
            "seq": .int(Int64(seq)),
            "epoch": .int(Int64(epoch)),
            "at": .int(at),
            "entities": .object(entities.mapValues { .array($0) }),
        ]
        if type == "snapshot" {
            root["covers"] = .object(covers.mapValues { .int(Int64($0)) })
        }
        return SyncJSON.object(root).canonicalData
    }

    /// Checks the JSON against the file's name and header: `v` above 1 is
    /// newer; a type, device, seq or epoch that doesn't match is damage.
    static func decode(_ data: Data, expectType: String, device: String, seq: Int, epoch: Int) throws -> SyncFileContents {
        guard case .object(let root)? = SyncJSON.parse(data) else { throw SyncCrypto.OpenError.damaged }
        if let version = root["v"]?.intValue, version > 1 { throw SyncCrypto.OpenError.newer }
        guard root["type"]?.stringValue == expectType,
              let fileDevice = root["device"]?.stringValue, fileDevice.uppercased() == device.uppercased(),
              root["seq"]?.intValue == Int64(seq), root["epoch"]?.intValue == Int64(epoch) else { throw SyncCrypto.OpenError.damaged }
        var covers: [String: Int] = [:]
        for (key, value) in root["covers"]?.objectValue ?? [:] {
            if let seq = value.intValue { covers[key] = Int(seq) }
        }
        var entities: [String: [SyncJSON]] = [:]
        for (type, list) in root["entities"]?.objectValue ?? [:] {
            if let array = list.arrayValue { entities[type] = array }
        }
        return SyncFileContents(type: expectType, device: device, seq: seq, epoch: epoch, at: root["at"]?.intValue ?? 0, covers: covers, entities: entities)
    }
}

/// `destinationFingerprint` (docs/history-sync.md, "Fingerprint"): what
/// tells two destinations made separately on two devices apart from one
/// storage location, without credentials.
enum SyncFingerprint {
    private static let s3Presets: Set<String> = ["cloudflareR2", "amazonS3", "minIO", "backblazeB2", "digitalOceanSpaces", "customS3"]

    static func kind(of preset: String) -> String {
        if s3Presets.contains(preset) { return "s3" }
        if preset == "customHTTP" { return "http" }
        return preset
    }

    static func fingerprint(preset: String, endpoint: String, bucket: String) -> String {
        let kind = kind(of: preset)
        let bucket = jsTrim(bucket)
        switch kind {
        case "s3":
            var (host, path) = hostAndPath(endpoint, lowerPath: true)
            if host == "amazonaws.com" || host.hasSuffix(".amazonaws.com") {
                host = "amazonaws.com"
                path = ""
            }
            return "s3|\(host)\(path)|\(bucket)"
        case "webdav", "http":
            let (host, path) = hostAndPath(endpoint, lowerPath: false)
            return "\(kind)|\(host)\(path)|"
        case "sftp":
            var host = jsTrim(endpoint).lowercased()
            if host.hasSuffix(":22") { host.removeLast(3) }
            var folder = bucket
            if folder != "/" { while folder.hasSuffix("/") { folder.removeLast() } }
            return "sftp|\(host)|\(folder)"
        default:
            let (host, path) = hostAndPath(endpoint, lowerPath: false)
            return "\(kind)|\(host)\(path)|\(bucket)"
        }
    }

    static func fingerprint(_ destination: DestinationConfig) -> String {
        fingerprint(preset: destination.preset.rawValue, endpoint: destination.endpoint, bucket: destination.bucket)
    }

    private static func hostAndPath(_ endpoint: String, lowerPath: Bool) -> (String, String) {
        var s = jsTrim(endpoint)
        // A scheme: a letter, then letters, digits, + . -, then "://".
        if let range = s.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) {
            s.removeSubrange(range)
        }
        if let hash = s.firstIndex(of: "#") { s = String(s[..<hash]) }
        if let query = s.firstIndex(of: "?") { s = String(s[..<query]) }
        var host: String
        var path: String
        if let slash = s.firstIndex(of: "/") {
            host = String(s[..<slash])
            path = String(s[slash...])
        } else {
            host = s
            path = ""
        }
        host = host.lowercased()
        if host.hasSuffix(":443") { host.removeLast(4) } else if host.hasSuffix(":80") { host.removeLast(3) }
        // decodeURIComponent; a malformed escape keeps the path as typed.
        if let decoded = path.removingPercentEncoding { path = decoded }
        while path.hasSuffix("/") { path.removeLast() }
        if lowerPath { path = path.lowercased() }
        return (host, path)
    }

    /// JavaScript's `trim` (see `SyncCrypto.jsTrim`).
    static func jsTrim(_ string: String) -> String { SyncCrypto.jsTrim(string) }
}

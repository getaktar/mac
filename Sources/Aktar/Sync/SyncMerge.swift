import Foundation

/// One LWW unit of an entity (docs/history-sync.md, "Terms"): `u` the
/// hybrid clock in Unix milliseconds, `d` the writing device's id, `v` the
/// value (absent for a `deleted` part with nothing to say).
struct SyncPart: Equatable, Sendable {
    var u: Int64
    var d: String
    var v: SyncJSON?

    /// `self` beats `other`: a later `u`, then the greater device id (plain
    /// comparison of the ASCII ids).
    func beats(_ other: SyncPart?) -> Bool {
        guard let other else { return true }
        if u != other.u { return u > other.u }
        return other.d.utf8.lexicographicallyPrecedes(d.utf8)
    }

    /// Lenient: a part without a numeric `u` or a string `d` is skipped.
    init?(json: SyncJSON) {
        guard case .object(let object) = json, let u = object["u"]?.intValue, let d = object["d"]?.stringValue else { return nil }
        self.u = u
        self.d = d
        self.v = object["v"]
    }

    init(u: Int64, d: String, v: SyncJSON?) {
        self.u = u
        self.d = d
        self.v = v
    }

    var json: SyncJSON {
        var object: [String: SyncJSON] = ["u": .int(u), "d": .string(d)]
        if let v { object["v"] = v }
        return .object(object)
    }
}

/// An entity's parts, by name.
struct SyncEntity: Equatable, Sendable {
    var type: String
    var id: String
    var parts: [String: SyncPart]

    var isDeleted: Bool { parts["deleted"] != nil }

    /// Merges `incoming` in: each part LWW on its stamp; a `deleted` part
    /// removes the others for good (remove wins). Returns whether anything
    /// changed.
    @discardableResult
    mutating func merge(_ incoming: [String: SyncPart]) -> Set<String> {
        var changed: Set<String> = []
        for (name, part) in incoming where part.beats(parts[name]) {
            parts[name] = part
            changed.insert(name)
        }
        if let deleted = parts["deleted"], parts.count > 1 {
            for name in parts.keys where name != "deleted" { changed.insert(name) }
            parts = ["deleted": deleted]
        }
        return changed
    }

    var json: SyncJSON {
        .object(["id": .string(id), "parts": .object(parts.mapValues(\.json))])
    }
}

/// The merge of docs/history-sync.md, "Merging", on an in-memory state: what
/// `test.mjs` does, used by the vector tests and by the engine's dedupe.
/// Commutative, associative and idempotent.
struct SyncMergeState: Sendable {
    /// "type\u{0}id" to the entity.
    var entities: [String: SyncEntity] = [:]

    static func key(_ type: String, _ id: String) -> String { type + "\u{0}" + id }

    /// Record and destination ids are uppercase UUIDs where they parse as
    /// UUIDs; anything else stays as it is.
    static func normalizedID(type: String, id: String) -> String {
        switch type {
        case "record", "destination", "tag", "collection", "device":
            if let uuid = UUID(uuidString: id) { return uuid.uuidString }
            return id
        case "membership":
            let parts = id.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 3 else { return id }
            let group = UUID(uuidString: String(parts[1]))?.uuidString ?? String(parts[1])
            let upload = UUID(uuidString: String(parts[2]))?.uuidString ?? String(parts[2])
            return "\(parts[0]):\(group):\(upload)"
        default:
            return id
        }
    }

    /// Parses one file's `entities` object into entities (lenient: an
    /// entity without a string id and unreadable parts are skipped).
    static func parse(_ entities: [String: [SyncJSON]]) -> [SyncEntity] {
        var out: [SyncEntity] = []
        for (type, list) in entities {
            for item in list {
                guard case .object(let object) = item, let rawID = object["id"]?.stringValue else { continue }
                var parts: [String: SyncPart] = [:]
                for (name, json) in object["parts"]?.objectValue ?? [:] {
                    if let part = SyncPart(json: json) { parts[name] = part }
                }
                out.append(SyncEntity(type: type, id: normalizedID(type: type, id: rawID), parts: parts))
            }
        }
        return out
    }

    mutating func apply(_ entities: [String: [SyncJSON]]) {
        for entity in Self.parse(entities) { apply(entity) }
    }

    mutating func apply(_ entity: SyncEntity) {
        let key = Self.key(entity.type, entity.id)
        var have = entities[key] ?? SyncEntity(type: entity.type, id: entity.id, parts: [:])
        have.merge(entity.parts)
        entities[key] = have
    }

    /// Sorted by type and id, parts by name: the shape of `toEntities`.
    func toEntities() -> [String: [SyncJSON]] {
        var out: [String: [SyncJSON]] = [:]
        for key in entities.keys.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
            let entity = entities[key]!
            out[entity.type, default: []].append(entity.json)
        }
        return out
    }

    /// First-sync dedupe (docs/history-sync.md, "First sync on a device
    /// with history"): alive records (no `deleted`, no `remoteDeletedAt`) on
    /// the same destination (same id, or same fingerprint in the directory)
    /// with the same `objectKey` are one upload. The smallest id survives and
    /// takes the others' parts where they win; the others get `deleted:
    /// {mergedInto}` stamped `by`. Returns survivor by merged id.
    @discardableResult
    mutating func dedupe(by stamp: (u: Int64, d: String)) -> [String: String] {
        var fingerprints: [String: String] = [:]
        for entity in entities.values where entity.type == "destination" {
            if let fp = entity.parts["info"]?.v?["fp"]?.stringValue, !fp.isEmpty { fingerprints[entity.id] = fp }
        }
        var groups: [String: [String]] = [:]
        for (key, entity) in entities where entity.type == "record" && !entity.isDeleted {
            guard let file = entity.parts["file"]?.v, case .object(let fields) = file,
                  let objectKey = fields["objectKey"]?.stringValue, let destination = fields["destinationID"]?.stringValue else { continue }
            if let deleted = fields["remoteDeletedAt"], deleted != .null { continue }
            let normalized = Self.normalizedID(type: "destination", id: destination)
            let place = fingerprints[normalized] ?? "id:\(normalized)"
            groups[place + "\u{0}" + objectKey, default: []].append(key)
        }
        var merged: [String: String] = [:]
        for keys in groups.values where keys.count > 1 {
            let sorted = keys.sorted { entities[$0]!.id.utf8.lexicographicallyPrecedes(entities[$1]!.id.utf8) }
            guard var survivor = entities[sorted[0]] else { continue }
            for otherKey in sorted.dropFirst() {
                guard var other = entities[otherKey] else { continue }
                for (name, part) in other.parts where part.beats(survivor.parts[name]) {
                    survivor.parts[name] = part
                }
                other.parts = ["deleted": SyncPart(u: stamp.u, d: stamp.d, v: .object(["mergedInto": .string(survivor.id)]))]
                entities[otherKey] = other
                merged[other.id] = survivor.id
            }
            entities[sorted[0]] = survivor
        }
        return merged
    }
}

/// The hybrid clock (docs/history-sync.md, "Merging"): a local write
/// stamps `max(now, lastU + 1)`; remote stamps more than an hour ahead of
/// local time are merged as they are but don't raise `lastU`.
struct SyncClock: Sendable {
    static let aheadAllowance: Int64 = 3_600_000

    var lastU: Int64

    mutating func stamp(now: Int64) -> Int64 {
        let u = max(now, lastU + 1)
        lastU = u
        return u
    }

    /// Returns false for a stamp too far ahead (a device with a fast clock).
    @discardableResult
    mutating func observe(_ u: Int64, now: Int64) -> Bool {
        guard u <= now + Self.aheadAllowance else { return false }
        if u > lastU { lastU = u }
        return true
    }
}

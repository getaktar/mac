import CryptoKit
import XCTest

/// docs/history-sync.md against docs/sync/vectors.json (written by
/// docs/sync/test.mjs): keys, the AKS1 envelope byte for byte, what must
/// be refused, fingerprints, the merge and the first-sync dedupe.
final class HistorySyncVectorTests: XCTestCase {
    private static func vectors() throws -> SyncJSON {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "vectors", withExtension: "json", subdirectory: "sync"))
        return try XCTUnwrap(SyncJSON.parse(Data(contentsOf: url)))
    }

    private func string(_ json: SyncJSON?, _ key: String) throws -> String {
        try XCTUnwrap(json?[key]?.stringValue, key)
    }

    private func int(_ json: SyncJSON?, _ key: String) throws -> Int {
        Int(try XCTUnwrap(json?[key]?.intValue, key))
    }

    private func dataKey() throws -> Data {
        try XCTUnwrap(Data(syncHex: try string(try Self.vectors()["keys"], "dataKey")))
    }

    // MARK: - Keys

    func testKeys() throws {
        let keys = try Self.vectors()["keys"]
        let salt = try XCTUnwrap(SyncCrypto.fromBase64URL(try string(keys, "salt")))
        XCTAssertEqual(salt.syncHex, try string(keys, "saltHex"))
        let syncID = try string(keys, "syncID")
        let master = SyncCrypto.masterKey(passphrase: try string(keys, "passphrase"), salt: salt, iterations: try int(keys, "iterations"))
        XCTAssertEqual(master.syncHex, try string(keys, "masterKey"))
        let key = SyncCrypto.dataKey(master: master, syncID: syncID)
        XCTAssertEqual(key.syncHex, try string(keys, "dataKey"))
        XCTAssertEqual(SyncCrypto.checkValue(key: key, syncID: syncID, epoch: 1), try string(keys, "check"))
        XCTAssertEqual(SyncCrypto.checkValue(key: key, syncID: syncID, epoch: 2), try string(keys, "checkEpoch2"))
        XCTAssertTrue(SyncCrypto.checkMatches(key: key, syncID: syncID, epoch: 1, check: try string(keys, "check")))
        XCTAssertFalse(SyncCrypto.checkMatches(key: key, syncID: syncID, epoch: 1, check: try string(keys, "checkEpoch2")))
        XCTAssertFalse(SyncCrypto.checkMatches(key: Data(repeating: 7, count: 32), syncID: syncID, epoch: 1, check: try string(keys, "check")))
    }

    func testNormalizing() throws {
        let normalize = try Self.vectors()["normalize"]
        let salt = try XCTUnwrap(Data(syncHex: try string(normalize, "saltHex")))
        let iterations = try int(normalize, "iterations")
        let inputs = try XCTUnwrap(normalize?["inputs"]?.arrayValue).compactMap(\.stringValue)
        XCTAssertEqual(inputs.count, 3)
        for input in inputs {
            XCTAssertEqual(SyncCrypto.normalizePassphrase(input), try string(normalize, "normalized"))
            XCTAssertEqual(SyncCrypto.masterKey(passphrase: input, salt: salt, iterations: iterations).syncHex, try string(normalize, "masterKey"))
        }
        XCTAssertNotEqual(SyncCrypto.masterKey(passphrase: "Café au lait 2026", salt: salt, iterations: iterations).syncHex, try string(normalize, "masterKey"))
        XCTAssertEqual(SyncCrypto.passphraseLength(inputs[1]), try int(normalize, "length"))
        XCTAssertEqual(SyncCrypto.passphraseLength("  short pass  "), 10)
        XCTAssertFalse(SyncCrypto.isLongEnough("  short pass  "))
        XCTAssertEqual(SyncCrypto.normalizePassphrase("\u{FEFF}\u{3000} inner  spaces \u{00A0}\u{2028}"), "inner  spaces")
        // JavaScript's trim, not Unicode's White_Space: U+0085 (NEL) stays,
        // U+FEFF goes, so every platform derives the same key.
        XCTAssertEqual(SyncCrypto.normalizePassphrase("\u{0085}\u{FEFF}correct horse battery\u{FEFF}\u{0085}"), "\u{0085}\u{FEFF}correct horse battery\u{FEFF}\u{0085}")
        XCTAssertEqual(SyncCrypto.normalizePassphrase("\u{FEFF}\u{0085}correct horse battery\u{0085}\u{FEFF}"), "\u{0085}correct horse battery\u{0085}")
        XCTAssertEqual(SyncCrypto.normalizePassphrase("\u{FEFF} correct horse battery \u{FEFF}"), "correct horse battery")
        let nelSalt = Data(repeating: 1, count: 16)
        XCTAssertNotEqual(SyncCrypto.masterKey(passphrase: "\u{0085}correct horse battery", salt: nelSalt, iterations: 1000),
                          SyncCrypto.masterKey(passphrase: "correct horse battery", salt: nelSalt, iterations: 1000))
    }

    func testSuggestedPassphrase() {
        let suggestion = SyncCrypto.suggestPassphrase()
        XCTAssertEqual(suggestion.count, 24)
        let groups = suggestion.split(separator: "-")
        XCTAssertEqual(groups.count, 5)
        XCTAssertTrue(groups.allSatisfy { $0.count == 4 && $0.allSatisfy(DestinationTransfer.codeAlphabet.contains) })
        XCTAssertTrue(SyncCrypto.isLongEnough(suggestion))
        XCTAssertNotEqual(suggestion, SyncCrypto.suggestPassphrase())
    }

    // MARK: - Envelopes

    func testSealingReproducesEveryEnvelope() throws {
        let key = try dataKey()
        let envelopes = try XCTUnwrap(try Self.vectors()["envelopes"]?.arrayValue)
        XCTAssertEqual(envelopes.count, 3)
        for envelope in envelopes {
            let type = try XCTUnwrap(SyncCrypto.FileType(rawValue: UInt8(try int(envelope, "type"))))
            let sealed = try SyncCrypto.seal(
                key: key, path: try string(envelope, "path"), type: type, compression: UInt8(try int(envelope, "compression")),
                epoch: try int(envelope, "epoch"), nonce: try XCTUnwrap(Data(syncHex: try string(envelope, "nonce"))),
                payload: try XCTUnwrap(Data(syncHex: try string(envelope, "payload")))
            )
            XCTAssertEqual(sealed.count, try int(envelope, "length"))
            XCTAssertEqual(sealed.syncHex, try string(envelope, "hex"), envelope["name"]?.stringValue ?? "")
            XCTAssertEqual(Data(SHA256.hash(data: sealed)).syncHex, try string(envelope, "sha256"))
        }
    }

    func testOpeningEveryEnvelope() throws {
        let key = try dataKey()
        for envelope in try XCTUnwrap(try Self.vectors()["envelopes"]?.arrayValue) {
            let type = try XCTUnwrap(SyncCrypto.FileType(rawValue: UInt8(try int(envelope, "type"))))
            let opened = try SyncCrypto.open(key: key, path: try string(envelope, "path"), bytes: try XCTUnwrap(Data(syncHex: try string(envelope, "hex"))),
                                             expectType: type, expectEpoch: try int(envelope, "epoch"))
            let plaintext = try string(envelope, "plaintext")
            XCTAssertEqual(String(decoding: opened.plaintext, as: UTF8.self), plaintext, envelope["name"]?.stringValue ?? "")
            // And the JSON reads back, checked against the name.
            let name = (try string(envelope, "path") as NSString).lastPathComponent
            let device = "B3A1F0C2-7D4E-4E2B-9A55-0C1D2E3F4A5B"
            switch SyncLayout.parse(name: name) {
            case .segment(let epoch, let seq)?:
                let contents = try SyncFileContents.decode(opened.plaintext, expectType: "segment", device: device, seq: seq, epoch: epoch)
                XCTAssertEqual(contents.entities["record"]?.count, 1)
            case .snapshot(let epoch, let seq)?:
                let contents = try SyncFileContents.decode(opened.plaintext, expectType: "snapshot", device: device, seq: seq, epoch: epoch)
                XCTAssertEqual(contents.covers["0F9E8D7C-6B5A-4948-8776-655443322110"], 3)
            default:
                let info = try SyncDeviceInfo.decode(opened.plaintext)
                XCTAssertEqual(info.name, "Mert\u{2019}s MacBook Pro")
                XCTAssertEqual(info.platform, "macos")
            }
        }
    }

    /// DEFLATE output differs between libraries: the vector's compressed
    /// payload must inflate to its JSON, and ours must inflate back.
    func testDeflate() throws {
        let envelopes = try XCTUnwrap(try Self.vectors()["envelopes"]?.arrayValue)
        let snapshot = try XCTUnwrap(envelopes.first { $0["name"]?.stringValue == "snapshot" })
        let payload = try XCTUnwrap(Data(syncHex: try string(snapshot, "payload")))
        let inflated = try XCTUnwrap(SyncCrypto.inflate(payload))
        XCTAssertEqual(String(decoding: inflated, as: UTF8.self), try string(snapshot, "plaintext"))
        let ours = try SyncCrypto.deflate(inflated)
        XCTAssertLessThan(ours.count, inflated.count)
        XCTAssertEqual(SyncCrypto.inflate(ours), inflated)
        XCTAssertEqual(SyncCrypto.inflate(try SyncCrypto.deflate(Data())), Data())
        // Not DEFLATE, or cut short.
        XCTAssertNil(SyncCrypto.inflate(Data([0xFF, 0xFF, 0xFF, 0xFF])))
        XCTAssertNil(SyncCrypto.inflate(ours.prefix(ours.count / 2)))
    }

    func testRefusedFiles() throws {
        let key = try dataKey()
        let refused = try XCTUnwrap(try Self.vectors()["refused"]?.arrayValue)
        XCTAssertEqual(refused.count, 9)
        for item in refused {
            let name = try string(item, "name")
            let expected: SyncCrypto.OpenError = switch try string(item, "error") {
            case "damaged": .damaged
            case "newer": .newer
            default: .notAktar
            }
            let bytes = try XCTUnwrap(Data(syncHex: try string(item, "hex")))
            XCTAssertThrowsError(try SyncCrypto.open(key: key, path: try string(item, "path"), bytes: bytes, expectType: .segment,
                                                     expectEpoch: name == "flipped bit in the epoch" ? nil : 1), name) { error in
                XCTAssertEqual(error as? SyncCrypto.OpenError, expected, name)
            }
        }
        // A wrong key fails the same way.
        let good = try XCTUnwrap(try Self.vectors()["envelopes"]?.arrayValue?.first)
        XCTAssertThrowsError(try SyncCrypto.open(key: Data(repeating: 7, count: 32), path: try string(good, "path"), bytes: try XCTUnwrap(Data(syncHex: try string(good, "hex"))))) {
            XCTAssertEqual($0 as? SyncCrypto.OpenError, .damaged)
        }
        // Type or epoch other than the name's.
        XCTAssertThrowsError(try SyncCrypto.open(key: key, path: try string(good, "path"), bytes: try XCTUnwrap(Data(syncHex: try string(good, "hex"))), expectType: .snapshot)) {
            XCTAssertEqual($0 as? SyncCrypto.OpenError, .damaged)
        }
        XCTAssertThrowsError(try SyncCrypto.open(key: key, path: try string(good, "path"), bytes: try XCTUnwrap(Data(syncHex: try string(good, "hex"))), expectEpoch: 2)) {
            XCTAssertEqual($0 as? SyncCrypto.OpenError, .damaged)
        }
    }

    /// 300 MB of zeros deflates to about 300 KB; inflating it is refused at
    /// the 256 MiB cap.
    func testZipBombIsRefused() throws {
        let key = try dataKey()
        let bomb = try SyncCrypto.deflate(Data(count: 300 * 1024 * 1024))
        XCTAssertLessThan(bomb.count, 2 * 1024 * 1024)
        let path = "Q2v8Zr4NkT6pWm1XyB7cHd/B3A1F0C2-7D4E-4E2B-9A55-0C1D2E3F4A5B/snap-1-0000000008.aks"
        let sealed = try SyncCrypto.seal(key: key, path: path, type: .snapshot, compression: 1, epoch: 1,
                                         nonce: try XCTUnwrap(Data(syncHex: "303132333435363738393a3b")), payload: bomb)
        XCTAssertThrowsError(try SyncCrypto.open(key: key, path: path, bytes: sealed)) {
            XCTAssertEqual($0 as? SyncCrypto.OpenError, .damaged)
        }
        XCTAssertNil(SyncCrypto.inflate(bomb))
    }

    // MARK: - Fingerprints

    func testFingerprints() throws {
        let cases = try XCTUnwrap(try Self.vectors()["fingerprints"]?.arrayValue)
        XCTAssertEqual(cases.count, 11)
        for item in cases {
            let got = SyncFingerprint.fingerprint(preset: try string(item, "preset"), endpoint: try string(item, "endpoint"), bucket: item["bucket"]?.stringValue ?? "")
            XCTAssertEqual(got, try string(item, "fingerprint"), item["endpoint"]?.stringValue ?? "")
        }
        // From a destination.
        let config = DestinationConfig(name: "R2", preset: .cloudflareR2, accountID: nil, endpoint: "https://ABC123.r2.cloudflarestorage.com/", region: "auto",
                                       bucket: " images ", publicBaseURL: "", objectPathTemplate: "", forcePathStyle: false, isDefault: false)
        XCTAssertEqual(SyncFingerprint.fingerprint(config), "s3|abc123.r2.cloudflarestorage.com|images")
    }

    // MARK: - Merge

    private func merged(_ inputs: [SyncJSON]) -> String {
        var state = SyncMergeState()
        for input in inputs {
            var entities: [String: [SyncJSON]] = [:]
            for (type, list) in input.objectValue ?? [:] { entities[type] = list.arrayValue ?? [] }
            state.apply(entities)
        }
        return SyncJSON.object(state.toEntities().mapValues { .array($0) }).canonicalString
    }

    func testMergeVectorsInAnyOrderAndTwice() throws {
        let cases = try XCTUnwrap(try Self.vectors()["merge"]?.arrayValue)
        XCTAssertEqual(cases.count, 7)
        for item in cases {
            let name = try string(item, "name")
            let inputs = try XCTUnwrap(item["inputs"]?.arrayValue)
            let expected = try XCTUnwrap(item["expected"]).canonicalString
            XCTAssertEqual(merged(inputs), expected, name)
            XCTAssertEqual(merged(inputs.reversed()), expected, name + " (reversed)")
            XCTAssertEqual(merged(inputs + inputs), expected, name + " (twice)")
        }
    }

    /// The same merge through `sync_parts`.
    func testMergeVectorsThroughTheDatabase() throws {
        let cases = try XCTUnwrap(try Self.vectors()["merge"]?.arrayValue)
        for item in cases {
            for order in [false, true] {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("SyncMerge-\(UUID().uuidString).sqlite")
                defer { SyncDatabase.removeFiles(at: url) }
                let db = SyncDatabase(url: url)
                var inputs = try XCTUnwrap(item["inputs"]?.arrayValue)
                if order { inputs.reverse() }
                for input in inputs + inputs {
                    var entities: [String: [SyncJSON]] = [:]
                    for (type, list) in input.objectValue ?? [:] { entities[type] = list.arrayValue ?? [] }
                    db.merge(SyncMergeState.parse(entities))
                }
                var state = SyncMergeState()
                for entity in db.allEntities() { state.apply(entity) }
                // An entity whose only part was unreadable has no row.
                XCTAssertEqual(SyncJSON.object(state.toEntities().mapValues { .array($0) }).canonicalString, try XCTUnwrap(item["expected"]).canonicalString, item["name"]?.stringValue ?? "")
            }
        }
    }

    func testDedupeVector() throws {
        let dedupe = try XCTUnwrap(try Self.vectors()["dedupe"])
        var state = SyncMergeState()
        var entities: [String: [SyncJSON]] = [:]
        for (type, list) in dedupe["input"]?.objectValue ?? [:] { entities[type] = list.arrayValue ?? [] }
        state.apply(entities)
        let by = try XCTUnwrap(dedupe["by"])
        let merged = state.dedupe(by: (try XCTUnwrap(by["u"]?.intValue), try string(by, "d")))
        XCTAssertEqual(merged, ["E2": "E1"])
        XCTAssertEqual(SyncJSON.object(state.toEntities().mapValues { .array($0) }).canonicalString, try XCTUnwrap(dedupe["expected"]).canonicalString)
    }

    func testStampOrder() {
        let a = SyncPart(u: 100, d: "AAAA", v: nil)
        let b = SyncPart(u: 100, d: "BBBB", v: nil)
        XCTAssertTrue(b.beats(a))
        XCTAssertFalse(a.beats(b))
        XCTAssertFalse(a.beats(a))
        XCTAssertTrue(SyncPart(u: 101, d: "AAAA", v: nil).beats(b))
        XCTAssertTrue(a.beats(nil))
    }

    // MARK: - Format

    func testFileNames() {
        XCTAssertEqual(SyncLayout.segmentName(epoch: 1, seq: 42), "s-1-0000000042.aks")
        XCTAssertEqual(SyncLayout.snapshotName(epoch: 3, seq: 7), "snap-3-0000000007.aks")
        XCTAssertEqual(SyncLayout.parse(name: "s-1-0000000042.aks"), .segment(epoch: 1, seq: 42))
        XCTAssertEqual(SyncLayout.parse(name: "snap-12-0000000000.aks"), .snapshot(epoch: 12, seq: 0))
        XCTAssertEqual(SyncLayout.parse(name: "device.aks"), .device)
        for ignored in ["s-1-42.aks", "s-1-0000000042.aks.tmp-abcd1234", ".s-1-0000000042.aks.tmp-x", "s-1-0000000042 (conflicted copy).aks",
                        "s-01-0000000042.aks", "s-0-0000000001.aks", "snap-1-000000000a.aks", "probe-x", "device (1).aks"] {
            XCTAssertNil(SyncLayout.parse(name: ignored), ignored)
        }
        XCTAssertTrue(SyncLayout.isSyncKey(".aktar/sync/sync.json"))
        XCTAssertTrue(SyncLayout.isSyncKey(".aktar/sync"))
        XCTAssertFalse(SyncLayout.isSyncKey(".aktar/thumbnails/a.webp"))
        XCTAssertEqual(SyncLayout.makeSyncID().count, 22)
    }

    func testHeaderReadingIsLenient() throws {
        let header = SyncHeader(id: "Q2v8Zr4NkT6pWm1XyB7cHd", epoch: 2, salt: Data(repeating: 1, count: 16), check: "abc", createdAt: 1, changedAt: 2)
        XCTAssertEqual(try SyncHeader.decode(header.encode()), header)
        // Unknown fields are ignored.
        var object = try XCTUnwrap(SyncJSON.parse(header.encode())?.objectValue)
        object["future"] = ["x": 1]
        XCTAssertEqual(try SyncHeader.decode(SyncJSON.object(object).canonicalData), header)
        // Newer.
        var newer = object
        newer["aktarSync"] = 2
        XCTAssertThrowsError(try SyncHeader.decode(SyncJSON.object(newer).canonicalData)) { XCTAssertEqual($0 as? SyncHeader.ReadError, .newer) }
        // Damaged: missing or wrong-typed fields, kdf, iterations out of range, too big.
        for broken: (String, SyncJSON?) in [("id", nil), ("epoch", "1"), ("salt", 5), ("check", nil), ("kdf", "scrypt"), ("iterations", 99_999), ("iterations", 10_000_001)] {
            var copy = object
            copy[broken.0] = broken.1
            XCTAssertThrowsError(try SyncHeader.decode(SyncJSON.object(copy).canonicalData), broken.0) { XCTAssertEqual($0 as? SyncHeader.ReadError, .damaged) }
        }
        XCTAssertThrowsError(try SyncHeader.decode(Data(repeating: 32, count: 17 * 1024)))
        XCTAssertThrowsError(try SyncHeader.decode(Data("not json".utf8)))
    }

    func testFileContentsMustMatchTheName() throws {
        let contents = SyncFileContents(type: "segment", device: "DEV", seq: 3, epoch: 1, at: 5, covers: [:], entities: ["record": []])
        let json = contents.json()
        XCTAssertNoThrow(try SyncFileContents.decode(json, expectType: "segment", device: "DEV", seq: 3, epoch: 1))
        XCTAssertThrowsError(try SyncFileContents.decode(json, expectType: "segment", device: "DEV", seq: 4, epoch: 1))
        XCTAssertThrowsError(try SyncFileContents.decode(json, expectType: "segment", device: "OTHER", seq: 3, epoch: 1))
        XCTAssertThrowsError(try SyncFileContents.decode(json, expectType: "snapshot", device: "DEV", seq: 3, epoch: 1))
        var object = try XCTUnwrap(SyncJSON.parse(json)?.objectValue)
        object["v"] = 2
        XCTAssertThrowsError(try SyncFileContents.decode(SyncJSON.object(object).canonicalData, expectType: "segment", device: "DEV", seq: 3, epoch: 1)) {
            XCTAssertEqual($0 as? SyncCrypto.OpenError, .newer)
        }
    }

    func testHybridClock() {
        var clock = SyncClock(lastU: 0)
        XCTAssertEqual(clock.stamp(now: 1000), 1000)
        // A clock that's behind still orders after what it saw.
        XCTAssertTrue(clock.observe(5000, now: 1000))
        XCTAssertEqual(clock.stamp(now: 1001), 5001)
        // More than an hour ahead: merged, but doesn't raise lastU.
        XCTAssertFalse(clock.observe(1001 + 3_600_001, now: 1001))
        XCTAssertEqual(clock.lastU, 5001)
        XCTAssertEqual(clock.stamp(now: 10_000), 10_000)
    }

    func testJSONKeepsIntegersAndUnknownValues() throws {
        let raw = Data(#"{"b":[1,2.5,true,null,"x"],"a":1796000000000,"c":{"z":{}}}"#.utf8)
        let json = try XCTUnwrap(SyncJSON.parse(raw))
        XCTAssertEqual(json.canonicalString, #"{"a":1796000000000,"b":[1,2.5,true,null,"x"],"c":{"z":{}}}"#)
        XCTAssertEqual(json["a"]?.intValue, 1_796_000_000_000)
        XCTAssertEqual(SyncJSON.string("q\"\\\n\u{01}").canonicalString, #""q\"\\\n\u0001""#)
        XCTAssertEqual(SyncJSON.parse(SyncJSON.string("Mert\u{2019}s").canonicalData), .string("Mert\u{2019}s"))
    }
}

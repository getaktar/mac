import XCTest

final class UploadSlotsTests: XCTestCase {
    private typealias Load = UploadSlots.Load

    private func small(_ target: String? = nil) -> Load { Load(isSmall: true, canGoAlong: true, target: target) }
    /// On WebDAV, or converted first.
    private let smallElsewhere = Load(isSmall: true, canGoAlong: false, target: nil)
    private func big(_ target: String? = nil) -> Load { Load(isSmall: false, canGoAlong: true, target: target) }

    private func next(manual: [Load], watched: [Load] = [], running: [Load]) -> UploadSlots.Choice? {
        var queues = (UploadQueue<Load>(), UploadQueue<Load>())
        manual.forEach { queues.0.push($0) }
        watched.forEach { queues.1.push($0) }
        return UploadSlots.next(manual: queues.0, watched: queues.1, running: running) { $0 }
    }

    func testThreeAtOnceInOrder() {
        XCTAssertNil(next(manual: [], running: []))
        for count in 0..<3 {
            let running = Array(repeating: big(), count: count)
            XCTAssertEqual(next(manual: [big(), small()], watched: [small()], running: running), .manual(0))
            XCTAssertEqual(next(manual: [], watched: [big()], running: running), .watched)
        }
        XCTAssertNil(next(manual: [big()], watched: [big()], running: [big(), big(), big()]))
    }

    func testASmallFileByHandGoesPastBigOnes() {
        let bigs = [big(), big(), big()]
        XCTAssertEqual(next(manual: [small()], running: bigs), .manual(0))
        XCTAssertEqual(next(manual: [big(), big(), small(), small()], running: bigs), .manual(2))
        // On any kind of storage.
        XCTAssertEqual(next(manual: [big(), smallElsewhere], running: bigs), .manual(1))
        // Never a watched folder's file, and only one.
        XCTAssertNil(next(manual: [big()], watched: [small()], running: bigs))
        XCTAssertNil(next(manual: [small()], running: bigs + [small()]))
        // One of the three is small: it's done soon.
        XCTAssertNil(next(manual: [small()], running: [big(), big(), small()]))
    }

    func testUpToSixSmallOnesOnS3() {
        for count in 3..<6 {
            let running = Array(repeating: small(), count: count)
            XCTAssertEqual(next(manual: [small()], running: running), .manual(0))
            XCTAssertEqual(next(manual: [], watched: [small()], running: running), .watched)
            XCTAssertNil(next(manual: [smallElsewhere], running: running))
            // In order: nothing goes past a big one here.
            XCTAssertNil(next(manual: [big(), small()], running: running))
            XCTAssertNil(next(manual: [big()], watched: [small()], running: running))
            XCTAssertNil(next(manual: [small()], running: running.dropLast() + [smallElsewhere]))
        }
        XCTAssertNil(next(manual: [small()], running: Array(repeating: small(), count: 6)))
    }

    func testTwoForOnePlaceDontShareTheExtraSlots() {
        XCTAssertNil(next(manual: [small("a")], running: [small("a"), small(), small()]))
        XCTAssertEqual(next(manual: [small("b")], running: [small("a"), small(), small()]), .manual(0))
        XCTAssertEqual(next(manual: [small("a"), small("b")], running: [big("a"), big(), big()]), .manual(1))
    }

    /// Every file goes, never more than allowed at once, and big ones in
    /// the order they came.
    func testARunOfMixedFilesFinishes() {
        struct Item { let id: Int; let load: Load }
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            var manual = UploadQueue<Item>(), watched = UploadQueue<Item>()
            let count = 40
            for id in 0..<count {
                let load = Load(isSmall: Bool.random(using: &generator), canGoAlong: Int.random(in: 0..<4, using: &generator) > 0, target: nil)
                if Bool.random(using: &generator) { manual.push(Item(id: id, load: load)) } else { watched.push(Item(id: id, load: load)) }
            }
            var running: [Item] = [], started: [Item] = []
            while true {
                while let choice = UploadSlots.next(manual: manual, watched: watched, running: running.map(\.load), load: { $0.load }) {
                    let item: Item? = switch choice {
                    case .manual(let index): manual.remove(at: index)
                    case .watched: watched.remove()
                    }
                    guard let item else { return XCTFail("chose what isn't there") }
                    running.append(item)
                    started.append(item)
                    XCTAssertLessThanOrEqual(running.count, UploadSlots.most)
                    XCTAssertLessThanOrEqual(running.count { !$0.load.isSmall }, UploadSlots.normal)
                    if !running.allSatisfy({ $0.load.isSmall && $0.load.canGoAlong }) { XCTAssertLessThanOrEqual(running.count, UploadSlots.normal + 1) }
                }
                guard !running.isEmpty else { break }
                running.remove(at: Int.random(in: running.indices, using: &generator))
            }
            XCTAssertEqual(Set(started.map(\.id)).count, count)
            XCTAssertTrue(manual.isEmpty && watched.isEmpty)
        }
    }

    func testQueue() {
        var queue = UploadQueue<Int>()
        XCTAssertNil(queue.remove())
        for value in 0..<1_000 { queue.push(value) }
        for value in 0..<600 { XCTAssertEqual(queue.remove(), value) }
        XCTAssertEqual(queue.firstIndex { $0 == 610 }, 10)
        XCTAssertEqual(queue.remove(at: 10), 610)
        XCTAssertNil(queue.remove(at: 399))
        XCTAssertNil(queue.firstIndex { $0 < 600 })
        XCTAssertEqual(queue.first, 600)
        var rest: [Int] = []
        while let value = queue.remove() { rest.append(value) }
        XCTAssertEqual(rest, Array(600..<610) + Array(611..<1_000))
        XCTAssertTrue(queue.isEmpty)
    }

    // MARK: - Keys

    private actor Bucket {
        var keys: Set<String>
        init(_ keys: Set<String>) { self.keys = keys }
        /// Answers late, so every upload asks before any of them is there.
        func exists(_ key: String) async -> Bool {
            let found = keys.contains(key)
            for _ in 0..<20 { await Task.yield() }
            return found
        }
    }

    @MainActor
    func testUploadsOfOneNameAtOnceGetKeysOfTheirOwn() async throws {
        let claims = KeyClaims()
        let bucket = Bucket(["shots/a.png"])
        // Spelled out: CI's Xcode rejects an inferred trailing closure here.
        let exists: @Sendable (String) async throws -> Bool = { await bucket.exists($0) }
        var tasks: [Task<String, Error>] = []
        for _ in 0..<6 {
            tasks.append(Task { @MainActor in
                try await claims.freeKey("shots/a.png", in: "bucket", for: UUID(), exists: exists)
            })
        }
        var keys: [String] = []
        for task in tasks { keys.append(try await task.value) }
        XCTAssertEqual(keys.sorted(), (2...7).map { "shots/a \($0).png" })
    }

    @MainActor
    func testAClaimEndsWithItsUpload() async throws {
        let claims = KeyClaims()
        let (first, second) = (UUID(), UUID())
        let key = try await claims.freeKey("a", in: "bucket", for: first) { _ in false }
        XCTAssertEqual(key, "a")
        // The same upload asks again, another storage has its own keys.
        XCTAssertTrue(claims.claim("a", in: "bucket", for: first))
        XCTAssertTrue(claims.claim("a", in: "other", for: second))
        XCTAssertFalse(claims.claim("a", in: "bucket", for: second))
        claims.release(second)
        XCTAssertFalse(claims.claim("a", in: "bucket", for: second))
        claims.release(first)
        XCTAssertTrue(claims.claim("a", in: "bucket", for: second))
    }

    @MainActor
    func testAKeyThatCantBeAskedAbout() async {
        let claims = KeyClaims()
        do {
            _ = try await claims.freeKey("a.png", in: "bucket", for: UUID()) { _ in throw StorageError.accessDenied }
            XCTFail("expected accessDenied")
        } catch StorageError.accessDenied {} catch { XCTFail("\(error)") }
    }

    // MARK: - Finder index

    func testChangesThatKeepComingDontPutItOff() {
        var changes = ChangeDebounce(quiet: .seconds(1), most: .seconds(5))
        XCTAssertNil(changes.due)
        let start = ContinuousClock.now
        changes.changed(at: start)
        XCTAssertEqual(changes.due, start + .seconds(1))
        for tenth in 1...100 { changes.changed(at: start + .milliseconds(100 * tenth)) }
        XCTAssertEqual(changes.due, start + .seconds(5))
        changes.take()
        XCTAssertNil(changes.due)
        changes.changed(at: start + .seconds(20))
        XCTAssertEqual(changes.due, start + .seconds(21))
    }
}

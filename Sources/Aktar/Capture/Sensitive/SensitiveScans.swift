import Foundation

/// Runs the sensitive info check's scans: two at a time in the whole app,
/// however many uploads ask, and never past the time limit.
///
/// The scans block (Vision reads one image at a time and holds its caller
/// until then), so they have threads of their own. On Swift's shared ones
/// they deadlock: with as many images as the Mac has cores, every thread
/// waits for Vision, Vision waits for a free thread, and no upload runs
/// again until a relaunch.
enum SensitiveScans {
    static let width = 2

    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.getaktar.mac.sensitive-scans"
        queue.maxConcurrentOperationCount = width
        queue.qualityOfService = .userInitiated
        return queue
    }()

    /// Sorting out which files are read, and the time limit.
    private static let control = DispatchQueue(label: "com.getaktar.mac.sensitive-control", qos: .userInitiated, attributes: .concurrent)

    /// What `scan` found, by file. `target` says how a file is read (nil:
    /// not at all). `limit` is for all of them, `slowLimit` when a target
    /// `isSlow`; what's found by then is returned, and files not started
    /// are left out. `first`: someone is waiting, so before the scans of
    /// uploads nobody waits for.
    static func run<Target: Sendable, Finding: Sendable>(
        _ urls: [URL], limit: TimeInterval, slowLimit: TimeInterval, first: Bool = false,
        target: @escaping @Sendable (URL) -> Target?, isSlow: @escaping @Sendable (Target) -> Bool,
        scan: @escaping @Sendable (URL, Target) -> Finding?
    ) async -> [URL: Finding] {
        guard !urls.isEmpty else { return [:] }
        return await withCheckedContinuation { continuation in
            let batch = Batch(continuation)
            control.asyncAfter(deadline: .now() + limit) { if !batch.isSlow { batch.finish() } }
            control.asyncAfter(deadline: .now() + slowLimit) { batch.finish() }
            control.async {
                let files = Array(Set(urls)).compactMap { url in target(url).map { (url, $0) } }
                batch.start(files.count, isSlow: files.contains { isSlow($0.1) })
                for (url, target) in files {
                    let operation = BlockOperation {
                        guard !batch.isOver else { return }
                        batch.done(url, scan(url, target))
                    }
                    operation.queuePriority = first ? .high : .normal
                    queue.addOperation(operation)
                }
            }
        }
    }

    private final class Batch<Finding: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<[URL: Finding], Never>?
        private var found: [URL: Finding] = [:]
        private var left = 0
        private var slow = false

        init(_ waiting: CheckedContinuation<[URL: Finding], Never>) { self.waiting = waiting }

        var isOver: Bool { lock.withLock { waiting == nil } }
        var isSlow: Bool { lock.withLock { slow } }

        func start(_ count: Int, isSlow: Bool) {
            lock.withLock {
                left = count
                slow = isSlow
            }
            if count == 0 { finish() }
        }

        func done(_ url: URL, _ finding: Finding?) {
            let last = lock.withLock {
                if let finding { found[url] = finding }
                left -= 1
                return left == 0
            }
            if last { finish() }
        }

        /// Hands over what was found; only the first call does.
        func finish() {
            let (waiting, found) = lock.withLock {
                defer { self.waiting = nil }
                return (self.waiting, self.found)
            }
            waiting?.resume(returning: found)
        }
    }
}

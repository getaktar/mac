import Observation
import XCTest

/// Lists of uploads follow `phase`: a job's progress changes several times a
/// second, and each time went through every job.
@MainActor
final class UploadJobPhaseTests: XCTestCase {
    private func job(_ index: Int) -> UploadJob {
        let destination = DestinationConfig(name: "R2", preset: .cloudflareR2, accountID: nil, endpoint: "https://example.com", region: "auto", bucket: "b",
                                            publicBaseURL: "https://img.example.com", objectPathTemplate: "{filename}.{ext}", forcePathStyle: true, isDefault: true)
        return UploadJob(input: UploadInput(fileURL: URL(fileURLWithPath: "/tmp/\(index).png"), originalFilename: "\(index).png", source: .filePicker), destination: destination)
    }

    /// How many times a reader of every job is told, and how long it reads.
    private func reads(_ jobs: [UploadJob], _ read: @escaping (UploadJob) -> Void, while change: () -> Void) -> (count: Int, time: Duration) {
        final class Counter: @unchecked Sendable { var changed = false }
        var count = 0
        var time = Duration.zero
        var counter = Counter()
        func follow() {
            counter = Counter()
            let current = counter
            time += ContinuousClock().measure {
                withObservationTracking { for job in jobs { read(job) } } onChange: { current.changed = true }
            }
        }
        follow()
        for _ in 0..<20 {
            change()
            if counter.changed { count += 1; follow() }
        }
        return (count, time)
    }

    func testPhaseFollowsState() {
        let job = job(0)
        XCTAssertEqual(job.phase, .waiting)
        let states: [(UploadJobState, UploadJob.Phase)] = [
            (.uploading(progress: 0), .uploading), (.uploading(progress: 0.5), .uploading), (.offline("x"), .offline), (.waiting, .waiting),
            (.failed("x"), .failed), (.cancelled, .cancelled), (.succeeded(publicURLString: ""), .succeeded),
        ]
        for (state, phase) in states {
            job.state = state
            XCTAssertEqual(job.phase, phase)
        }
        XCTAssertFalse(job.isPending)
    }

    func testProgressDoesntReachTheLists() {
        let jobs = (0..<5_000).map(job)
        jobs[0].state = .uploading(progress: 0)
        var progress = 0.0
        let advance = { progress += 0.01; jobs[0].state = .uploading(progress: progress) }
        let before = reads(jobs, { _ = $0.state }, while: advance)
        let after = reads(jobs, { _ = $0.phase }, while: advance)
        XCTAssertEqual(before.count, 20)
        XCTAssertEqual(after.count, 0)
        // One that ends is seen.
        XCTAssertEqual(reads(Array(jobs.prefix(3)), { _ = $0.phase }) { jobs[0].state = .failed("x") }.count, 1)
        print("BENCH lists of 5000 jobs, 20 progress steps: before \(before.count) readings of all jobs (\(before.time)), after \(after.count) (\(after.time) for the first)")
    }
}

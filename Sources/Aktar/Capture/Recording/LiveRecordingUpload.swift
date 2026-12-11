import Foundation

/// Upload while recording (docs/screen-recording.md, part 2): a multipart
/// upload is opened when the recording starts and 8 MiB parts of the file
/// go up as the fragments are written. At Stop it becomes the upload job's
/// own multipart session: the pipeline lists what the provider has, sends
/// the rest, completes it, and copies the link as an instant link.
actor LiveRecordingUpload {
    /// Every part but the last is exactly this big (S3's minimum is 5 MiB),
    /// so the parts sent while recording are the ones the pipeline expects.
    static let partSize: Int64 = 8 * 1024 * 1024
    /// After a failed part, the next try waits this long.
    static let retryDelay: Duration = .seconds(10)

    /// What a recording's upload goes to, decided when it starts.
    struct Plan: Sendable {
        let destination: DestinationConfig
        let provider: S3Provider
        let objectKey: String
        /// What the pipeline compares to recognize this session as its
        /// own: the path template and the file's name.
        let keyBasis: String
    }

    private let plan: Plan
    private let fileURL: URL
    private var session: MultipartSession?
    /// Bytes in the file so far, and bytes covered by parts already sent.
    private var written: Int64 = 0
    private var sent: Int64 = 0
    private var pump: Task<Void, Never>?
    /// The provider refused (not a network problem): the file goes up
    /// after Stop the normal way.
    private var gaveUp = false
    private var stopped = false

    init(plan: Plan, fileURL: URL) {
        self.plan = plan
        self.fileURL = fileURL
    }

    // MARK: - Deciding

    /// The plan for a recording named `filename`, or nil when it can't go
    /// up while recording (the "When" rules of part 2).
    @MainActor
    static func plan(filename: String, appState: AppState) -> Plan? {
        let manager = appState.uploadManager
        guard RecordingSettings.uploadWhileRecording, manager.instantLinksEnabled,
              CaptureSettings.afterCapture == .upload else { return nil }
        let probe = UploadInput(fileURL: URL(fileURLWithPath: "/" + filename), originalFilename: filename, source: .capture)
        guard let destination = manager.routedDestination(for: probe), isEligible(destination),
              let credentials = try? KeychainService.load(for: destination.id),
              let provider = StorageBackends.s3(config: destination, credentials: credentials, for: \.multipart) else { return nil }
        let template = destination.objectPathTemplate
        let key = UploadExpiry.key(
            UploadManager.generatedKey(template: template, filename: filename, hashes: ContentHashes(), watch: nil),
            days: manager.jobExpiryDays(for: destination)
        )
        return Plan(destination: destination, provider: provider, objectKey: key, keyBasis: [template, filename, ""].joined(separator: "\u{0}"))
    }

    /// False when nothing may change or read the whole file before it
    /// goes up: no encryption, no Before Upload script, no hash in the key.
    static func isEligible(_ destination: DestinationConfig) -> Bool {
        destination.capabilities.multipart
            && destination.encryption == nil
            && (destination.beforeUploadScript ?? "").isEmpty
            && !ObjectKeyGenerator.usesMD5(destination.objectPathTemplate)
            && !ObjectKeyGenerator.usesSHA256(destination.objectPathTemplate)
    }

    // MARK: - While recording

    /// Opens the multipart upload, while the recording already runs (bytes
    /// written before it's open are sent once it is). When the provider
    /// can't be reached, the recording goes up after Stop.
    func start() async {
        let uploadId: String
        do {
            uploadId = try await plan.provider.createMultipartUpload(objectKey: plan.objectKey, contentType: "video/mp4", fileName: fileURL.lastPathComponent)
        } catch {
            gaveUp = true
            return
        }
        guard !stopped else {
            await plan.provider.abortMultipartUpload(objectKey: plan.objectKey, uploadId: uploadId)
            gaveUp = true
            return
        }
        let created = MultipartSession(
            destinationID: plan.destination.id,
            bucket: plan.destination.bucket,
            objectKey: plan.objectKey,
            uploadId: uploadId,
            partSize: Self.partSize,
            fileSize: 0,
            fileModifiedAt: nil,
            sourcePath: fileURL.standardizedFileURL.path,
            contentHash: nil,
            keyBasis: plan.keyBasis,
            completedParts: [],
            createdAt: .now
        )
        await MultipartSessionStore.shared.save(created)
        session = created
        startPumpIfNeeded()
    }

    /// The writer appended `count` bytes to the file.
    func written(_ count: Int) {
        written += Int64(count)
        startPumpIfNeeded()
    }

    private func startPumpIfNeeded() {
        guard pump == nil, !gaveUp, !stopped, session != nil, written - sent >= Self.partSize else { return }
        pump = Task { await self.sendFullParts() }
    }

    /// Sends whole parts while there are bytes for them; a network problem
    /// waits and tries again, anything else gives up.
    private func sendFullParts() async {
        while !gaveUp, !Task.isCancelled, let session, written - sent >= Self.partSize {
            let number = Int(sent / Self.partSize) + 1
            do {
                let eTag = try await plan.provider.uploadPart(fileURL: fileURL, partNumber: number, offset: sent, length: Self.partSize, objectKey: session.objectKey, uploadId: session.uploadId) { _ in }
                await MultipartSessionStore.shared.addPart(.init(number: number, eTag: eTag), to: session.id)
                self.session?.completedParts.append(.init(number: number, eTag: eTag))
                sent += Self.partSize
            } catch {
                if Self.isNetworkProblem(error), !stopped {
                    try? await Task.sleep(for: Self.retryDelay)
                    continue
                }
                if !Self.isNetworkProblem(error) { await giveUp() }
                break
            }
        }
        pump = nil
    }

    private func giveUp() async {
        gaveUp = true
        guard let session else { return }
        await plan.provider.abortMultipartUpload(objectKey: session.objectKey, uploadId: session.uploadId)
        await MultipartSessionStore.shared.remove(session.id)
        self.session = nil
    }

    private static func isNetworkProblem(_ error: Error) -> Bool {
        if error is URLError { return true }
        let text = String(describing: error).lowercased()
        return text.contains("network") || text.contains("timed out") || text.contains("offline") || text.contains("connection")
    }

    // MARK: - Stop, Cancel

    /// The recording's file is closed at `fileURL` (it may have been moved
    /// there since). Waits for the part in flight, then returns the session
    /// for the upload job, with the final size; nil when nothing went up.
    func finish(finalURL: URL) async -> MultipartSession? {
        stopped = true
        await pump?.value
        guard !gaveUp, var session else { return nil }
        let values = try? finalURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard let size = values?.fileSize else {
            await giveUp()
            return nil
        }
        session = MultipartSession(
            id: session.id,
            destinationID: session.destinationID,
            bucket: session.bucket,
            objectKey: session.objectKey,
            uploadId: session.uploadId,
            partSize: session.partSize,
            fileSize: Int64(size),
            fileModifiedAt: values?.contentModificationDate,
            sourcePath: finalURL.standardizedFileURL.path,
            contentHash: nil,
            keyBasis: session.keyBasis,
            completedParts: session.completedParts,
            createdAt: session.createdAt
        )
        await MultipartSessionStore.shared.save(session)
        self.session = session
        return session
    }

    /// Cancel and Restart: nothing is kept.
    func abort() async {
        stopped = true
        pump?.cancel()
        await pump?.value
        await giveUp()
    }
}

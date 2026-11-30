import Foundation

/// A destination's Before Upload script (docs/destination-automation.md,
/// "Before upload"): run on a copy of each file before anything else
/// happens to it, so it can change the file, give it another name, or stop
/// the upload. Only scripts in Aktar's Application Scripts folder, like the
/// After Upload ones.
///
/// - Arguments: the copy's path, the file's name, the destination's name.
///   Standard input: the same as JSON.
/// - Exit 0: the upload goes on with the copy as the script left it. The
///   first line it prints, when there is one, is the new name.
/// - Any other exit, or no answer within `timeout`: the upload stops, with
///   the last line it wrote to standard error as the reason.
enum BeforeUploadHook {
    static let timeout: TimeInterval = 30

    struct Result: Equatable {
        /// The file to upload: the script's copy.
        var fileURL: URL
        var filename: String
    }

    struct Rejected: LocalizedError {
        let script: String
        let reason: String?
        var errorDescription: String? {
            if let reason, !reason.isEmpty {
                return String(localized: "\u{201C}\(script)\u{201D} stopped the upload: \(reason)")
            }
            return String(localized: "\u{201C}\(script)\u{201D} stopped the upload.")
        }
    }

    /// Runs `script` on a copy of `fileURL` in a folder of its own, which
    /// the caller removes (`Result.fileURL`'s folder) once the upload is
    /// done with it.
    static func run(script: String, fileURL: URL, filename: String, destination: DestinationConfig) async throws -> Result {
        guard !script.contains("/"), let folder = WatchHookRunner.scriptsFolder else {
            throw Rejected(script: script, reason: WatchHookError.scriptMissing(script).errorDescription)
        }
        let scriptURL = folder.appendingPathComponent(script)
        guard FileManager.default.fileExists(atPath: scriptURL.path) else {
            throw Rejected(script: script, reason: WatchHookError.scriptMissing(script).errorDescription)
        }
        let workFolder = try TempFiles.newFolder(in: TempFiles.clipboard)
        let copy = workFolder.appendingPathComponent(filename)
        do {
            try FileManager.default.copyItem(at: fileURL, to: copy)
        } catch {
            try? FileManager.default.removeItem(at: workFolder)
            throw error
        }

        let payload: [String: Any] = [
            "event": "beforeUpload",
            "file": ["path": copy.path, "name": filename, "size": (try? copy.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0],
            "destination": ["id": destination.id.uuidString, "name": destination.name],
        ]
        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        input.fileHandleForWriting.write((try? JSONSerialization.data(withJSONObject: payload)) ?? Data())
        try? input.fileHandleForWriting.close()

        let failure: Error?
        do {
            let task = try NSUserUnixTask(url: scriptURL)
            task.standardInput = input.fileHandleForReading
            task.standardOutput = output.fileHandleForWriting
            task.standardError = errors.fileHandleForWriting
            failure = await withCheckedContinuation { (continuation: CheckedContinuation<Error?, Never>) in
                let once = OnceBox(continuation)
                task.execute(withArguments: [copy.path, filename, destination.name]) { error in
                    once.resume(error)
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    once.resume(WatchHookError.timedOut)
                }
            }
        } catch {
            failure = error
        }
        try? output.fileHandleForWriting.close()
        try? errors.fileHandleForWriting.close()
        let printed = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        let complaint = String(decoding: errors.fileHandleForReading.availableData, as: UTF8.self)

        if let failure {
            try? FileManager.default.removeItem(at: workFolder)
            let reason = (failure as? WatchHookError).flatMap(\.errorDescription) ?? BeforeUploadOutput.reason(fromError: complaint)
            throw Rejected(script: script, reason: reason)
        }
        // The script may have replaced the copy; it has to be there still.
        guard FileManager.default.fileExists(atPath: copy.path) else {
            try? FileManager.default.removeItem(at: workFolder)
            throw Rejected(script: script, reason: String(localized: "The file was gone after the script ran."))
        }
        return Result(fileURL: copy, filename: BeforeUploadOutput.newName(fromOutput: printed, original: filename))
    }
}

/// Resumes a continuation once, whichever comes first.
private final class OnceBox: @unchecked Sendable {
    private var continuation: CheckedContinuation<Error?, Never>?
    private let lock = NSLock()

    init(_ continuation: CheckedContinuation<Error?, Never>) {
        self.continuation = continuation
    }

    func resume(_ error: Error?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: error)
    }
}

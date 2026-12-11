import AppKit
import AVFoundation
import Observation
import SwiftUI

/// GIFs being made, shown in the panel as "Making GIF... 40%" with Cancel
/// (docs/recording-tools.md, part 1 "Limits"), and the ways in: Convert
/// to GIF on a capture or an upload, and Record as GIF.
@MainActor
@Observable
final class GIFTasks {
    static let shared = GIFTasks()

    struct Item: Identifiable {
        let id: UUID
        let name: String
        var progress: Double
    }

    private(set) var items: [Item] = []
    @ObservationIgnored private var tasks: [UUID: Task<GifResult, Error>] = [:]

    /// Makes the GIF of `video` at `output`, with a row in the panel.
    func make(video: URL, name: String, to output: URL, options: GIFOptions = RecordingSettings.gif) async throws -> GifResult {
        let id = UUID()
        items.append(Item(id: id, name: name, progress: 0))
        let task = Task.detached(priority: .userInitiated) {
            try await GIFMaker.make(from: video, to: output, options: options) { value in
                Task { @MainActor in GIFTasks.shared.update(id, value) }
            }
        }
        tasks[id] = task
        defer {
            tasks[id] = nil
            items.removeAll { $0.id == id }
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func update(_ id: UUID, _ progress: Double) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].progress = progress
    }

    func cancel(_ id: UUID) {
        tasks[id]?.cancel()
    }

    /// Asks before a long video becomes a GIF; true to go on.
    static func confirmLength(of video: URL) async -> Bool {
        let seconds = (try? await AVURLAsset(url: video).load(.duration).seconds) ?? 0
        guard GIFOptions.asksFirst(seconds: seconds) else { return true }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = String(localized: "Make a GIF of \(RecordingMath.elapsedLabel(seconds))?")
        alert.informativeText = String(localized: "GIFs this long are large; an MP4 is usually 10 times smaller.")
        alert.addButton(withTitle: String(localized: "Make GIF"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func showError(_ error: Error) {
        guard !(error is CancellationError) else { return }
        NotificationService.notify(title: String(localized: "Couldn\u{2019}t make the GIF"), body: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
    }

    /// Convert to GIF: the GIF of `video` goes up as a new upload (its own
    /// link); the video stays as it is.
    func convertAndUpload(video: URL, name: String, appState: AppState, ask: Bool = true) async -> UploadInput? {
        if ask, !(await Self.confirmLength(of: video)) { return nil }
        guard let folder = try? TempFiles.newFolder(in: TempFiles.clipboard) else { return nil }
        let output = folder.appendingPathComponent(name)
        do {
            _ = try await make(video: video, name: name, to: output)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            Self.showError(error)
            return nil
        }
        let input = UploadInput(fileURL: output, originalFilename: name, source: .capture)
        appState.uploadManager.upload([input])
        return input
    }

    /// Convert to GIF for an upload in the Library: its capture's video
    /// when it's on this Mac, else the file downloaded first.
    func convertAndUpload(_ record: UploadRecord, appState: AppState) {
        Task {
            let name = GIFOptions.filename(forVideo: record.localFilename)
            if let id = record.captureId.flatMap(UUID.init(uuidString:)),
               let capture = CaptureCenter.shared.capture(id), capture.isRecording {
                _ = await convertAndUpload(video: capture.currentVideoURL, name: name, appState: appState)
                return
            }
            guard let folder = try? TempFiles.newFolder(in: TempFiles.clipboard) else { return }
            defer { try? FileManager.default.removeItem(at: folder) }
            let ext = (record.objectKey as NSString).pathExtension
            let video = folder.appendingPathComponent("video").appendingPathExtension(ext.isEmpty ? "mp4" : ext)
            do {
                try await appState.uploadManager.downloadForTranscript(record, to: video)
            } catch {
                Self.showError(error)
                return
            }
            _ = await convertAndUpload(video: video, name: name, appState: appState)
        }
    }

    /// Whether an upload is a video Convert to GIF can take.
    static func canConvert(_ record: UploadRecord) -> Bool {
        let ext = (record.localFilename as NSString).pathExtension.lowercased()
        return record.mimeType.hasPrefix("video/") || ["mp4", "mov", "m4v"].contains(ext)
    }
}

/// The panel's row for a GIF being made.
struct GIFTaskRows: View {
    private var tasks: GIFTasks { GIFTasks.shared }

    var body: some View {
        ForEach(tasks.items) { item in
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.15))
                    .frame(width: 32, height: 32)
                    .overlay(Image(systemName: "photo.stack").font(.caption).foregroundStyle(.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.name).font(.caption).lineLimit(1)
                    ProgressView(value: item.progress)
                    Text("Making GIF\u{2026} \(Int((item.progress * 100).rounded()))%")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Button {
                    tasks.cancel(item.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Cancel")
            }
        }
    }
}

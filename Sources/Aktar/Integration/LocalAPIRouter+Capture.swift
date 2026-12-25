import AppKit
import Foundation
import ScreenCaptureKit
import UniformTypeIdentifiers

/// docs/screen-recording.md, part 4: the endpoints behind the CLI's MCP
/// tools. Screenshots and recordings always show that they happened (a
/// notification with the token's name, the recording indicator).
///
///     POST /v1/captures                 {"display", "windowTitle", "upload"}
///     POST /v1/recordings               {"display", "windowTitle", "audio", "maxSeconds",
///                                        "format", "webcam", "clicks", "keys"}
///     POST /v1/recordings/current/stop
///     GET  /v1/recordings/current       (read)
///     POST /v1/text-recognition         (raw image bytes; read-only tokens too)
///     POST /v1/galleries                {"uploadIds", "title"}
///     POST /v1/uploads/{id}/share-page
///     POST /v1/uploads/{id}/gif          (a video upload as a new GIF upload)
///     POST /v1/file-requests            {"destinationId", "expiresIn", "maxFiles", "maxBytes", "note"}
///     GET  /v1/stats?days=30            (read)
extension LocalAPIRouter {
    /// What a screenshot or recording is of.
    struct CaptureTargetBody: Decodable {
        var display: Int?
        var windowTitle: String?
        var upload: Bool?
        var audio: Bool?
        var maxSeconds: Double?
        // docs/recording-tools.md: "gif" or "mp4"; the webcam bubble,
        // clicks and keys (keys only when Input Monitoring is given).
        var format: String?
        var webcam: Bool?
        var clicks: Bool?
        var keys: Bool?
    }

    static let defaultRecordingSeconds = 60.0
    static let maxRecordingSeconds = 600.0

    /// Routes for this part, or nil when the request isn't one of them.
    func handleCaptureRoutes(_ request: HTTPRequest, route: [String]) async -> HTTPResponse? {
        switch (request.method, route) {
        case ("POST", ["captures"]):
            return await captureScreenshot(request)
        case ("POST", ["recordings"]):
            return await startRecording(request)
        case ("POST", ["recordings", "current", "stop"]):
            return await stopRecording()
        case ("GET", ["recordings", "current"]):
            return .json(200, ["recording": Self.recordingDTO(RecordingSession.current)])
        case ("POST", ["text-recognition"]):
            return await recognizeText(request)
        case ("POST", ["galleries"]):
            return await createGallery(request)
        case ("POST", let r) where r.count == 3 && r[0] == "uploads" && r[2] == "share-page":
            return await createSharePage(id: r[1])
        case ("POST", let r) where r.count == 3 && r[0] == "uploads" && r[2] == "gif":
            return await convertUploadToGIF(id: r[1])
        case ("POST", ["file-requests"]):
            return await createFileRequest(request)
        case ("GET", ["stats"]):
            return stats(request)
        default:
            return nil
        }
    }

    /// The client's name for notifications: the token's, or "An app".
    static func clientName(_ request: HTTPRequest) -> String {
        guard let token = request.token, !token.isDefault, !token.name.isEmpty else {
            return String(localized: "An app")
        }
        return token.name
    }

    // MARK: - Targets

    enum TargetProblem: Error {
        case noDisplay(Int)
        case noWindow(String)
        case noContent

        var response: HTTPResponse {
            switch self {
            case .noDisplay(let n): .error(404, "No display \(n). Displays are numbered from 1, the main one first.")
            case .noWindow(let title): .error(404, "No window whose title contains \"\(title)\".")
            case .noContent: .error(403, "Aktar can't see the screen. Allow it under Screen & System Audio Recording in System Settings.")
            }
        }
    }

    /// Displays are numbered from 1, the main display first.
    static func target(_ body: CaptureTargetBody) async throws -> RecordingTarget {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else {
            throw TargetProblem.noContent
        }
        if let title = body.windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            let own = ProcessInfo.processInfo.processIdentifier
            guard let window = content.windows.first(where: {
                $0.owningApplication?.processID != own && $0.windowLayer == 0
                    && ($0.title ?? "").localizedCaseInsensitiveContains(title)
            }) else { throw TargetProblem.noWindow(title) }
            return .window(window.windowID)
        }
        let main = CGMainDisplayID()
        let displays = content.displays.sorted { ($0.displayID == main ? 0 : 1, $0.frame.minX) < ($1.displayID == main ? 0 : 1, $1.frame.minX) }
        let number = body.display ?? 1
        guard number >= 1, number <= displays.count else { throw TargetProblem.noDisplay(number) }
        return .display(displays[number - 1].displayID)
    }

    // MARK: - Screenshot

    private func captureScreenshot(_ request: HTTPRequest) async -> HTTPResponse {
        let body = (try? decode(CaptureTargetBody.self, from: request)) ?? CaptureTargetBody()
        let target: RecordingTarget
        do {
            target = try await Self.target(body)
        } catch let problem as TargetProblem {
            return problem.response
        } catch {
            return .error(500, error.localizedDescription)
        }
        guard let image = await Self.screenshot(target) else {
            return .error(500, "The screenshot couldn't be taken.")
        }
        NotificationService.notify(title: String(localized: "\(Self.clientName(request)) took a screenshot"), body: String(localized: "Through Aktar\u{2019}s local API."))
        let scale = Double(NSScreen.main?.backingScaleFactor ?? 2)
        guard body.upload == true else {
            guard let png = CaptureImageIO.data(image, scale: scale) else { return .error(500, "The screenshot couldn't be encoded.") }
            return HTTPResponse(status: 200, body: png, contentType: "image/png")
        }
        guard let capture = CaptureCenter.shared.add(image, scale: scale),
              let input = CaptureCenter.uploadInput(from: capture.currentImageURL, captureID: capture.id, date: capture.createdAt) else {
            return .error(500, "The screenshot couldn't be saved.")
        }
        defer { try? FileManager.default.removeItem(at: input.fileURL.deletingLastPathComponent()) }
        return await uploadWaiting(input)
    }

    /// The image of `target` now, at the display's full resolution.
    static func screenshot(_ target: RecordingTarget) async -> CGImage? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return nil }
        let configuration = SCStreamConfiguration()
        configuration.showsCursor = false
        let filter: SCContentFilter
        switch target {
        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id }) else { return nil }
            filter = SCContentFilter(desktopIndependentWindow: window)
            configuration.ignoreShadowsSingleWindow = true
        case .display(let id), .area(let id, _):
            guard let display = content.displays.first(where: { $0.displayID == id }) else { return nil }
            filter = SCContentFilter(display: display, excludingWindows: [])
        }
        let scale = CGFloat(filter.pointPixelScale)
        configuration.width = Int(filter.contentRect.width * scale)
        configuration.height = Int(filter.contentRect.height * scale)
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    /// Uploads like a capture (the routed destination) and answers with the
    /// upload, as `POST /v1/uploads` does.
    private func uploadWaiting(_ input: UploadInput) async -> HTTPResponse {
        guard let result = await appState.uploadManager.uploadAndWait(input) else {
            return .error(404, "No destination to upload to. Add one in Aktar's Settings.")
        }
        return respond(result, status: 201)
    }

    // MARK: - Recording

    private func startRecording(_ request: HTTPRequest) async -> HTTPResponse {
        guard RecordingSession.current == nil else {
            return .error(409, "A recording is already running. Stop it first.")
        }
        let body = (try? decode(CaptureTargetBody.self, from: request)) ?? CaptureTargetBody()
        if let seconds = body.maxSeconds, !(seconds > 0) {
            return .error(400, "maxSeconds must be a positive number.")
        }
        let target: RecordingTarget
        do {
            target = try await Self.target(body)
        } catch let problem as TargetProblem {
            return problem.response
        } catch {
            return .error(500, error.localizedDescription)
        }
        let maxSeconds = min(body.maxSeconds ?? Self.defaultRecordingSeconds, Self.maxRecordingSeconds)
        var format: RecordingSettings.Format?
        if let name = body.format?.lowercased() {
            switch name {
            case "gif": format = .gif
            case "mp4", "video": format = .video
            default: return .error(400, "format must be \"mp4\" or \"gif\".")
            }
        }
        var failure: Error?
        let session = await RecordingSession.start(
            target: target, paste: nil, appState: appState,
            requestedBy: Self.clientName(request), maxSeconds: maxSeconds, audio: body.audio,
            format: format, webcam: body.webcam, clicks: body.clicks, keys: body.keys,
            onError: { failure = $0 }
        )
        guard let session else {
            return .error(500, failure?.localizedDescription ?? "The recording couldn't start.")
        }
        return .json(201, ["recording": Self.recordingDTO(session)])
    }

    /// Stops the recording and answers once its upload is done (or, when
    /// nothing goes up, with the file's place on this Mac).
    private func stopRecording() async -> HTTPResponse {
        guard let session = RecordingSession.current else {
            return .error(404, "No recording is running.")
        }
        let capture: CapturesFolder.Capture
        do {
            capture = try await withCheckedThrowingContinuation { continuation in
                session.onFinish = { continuation.resume(with: $0) }
                session.stop()
            }
        } catch {
            return .error(500, error.localizedDescription)
        }
        var finished = capture
        if session.options.format == .gif {
            do {
                try await CaptureCenter.shared.makeCaptureGIF(capture.id)
            } catch {
                return .error(500, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            finished = CaptureCenter.shared.capture(capture.id) ?? capture
        }
        guard let input = CaptureCenter.uploadInput(from: finished.outputURL, captureID: capture.id, filename: CaptureCenter.outputFilename(finished)) else {
            return .error(500, "The recording couldn't be prepared for upload.")
        }
        defer { try? FileManager.default.removeItem(at: input.fileURL.deletingLastPathComponent()) }
        return await uploadWaiting(input)
    }

    static func recordingDTO(_ session: RecordingSession?) -> RecordingDTO? {
        guard let session else { return nil }
        let state: String = switch session.state {
        case .preparing: "starting"
        case .recording: "recording"
        case .paused: "paused"
        case .stopping, .finished: "stopping"
        case .failed: "failed"
        }
        return RecordingDTO(state: state, elapsedSeconds: (session.elapsed * 10).rounded() / 10, maxSeconds: session.maxSeconds, requestedBy: session.requestedBy)
    }

    struct RecordingDTO: Encodable {
        let state: String
        let elapsedSeconds: Double
        let maxSeconds: Double?
        let requestedBy: String?
    }

    // MARK: - Text recognition

    private func recognizeText(_ request: HTTPRequest) async -> HTTPResponse {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AktarOCR-\(UUID().uuidString)", isDirectory: true)
        let file = folder.appendingPathComponent("image")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let staged = request.bodyFile {
                try FileManager.default.copyItem(at: staged, to: file)
            } else {
                guard !request.body.isEmpty else { return .error(400, "Send the image's bytes as the request body.") }
                try request.body.write(to: file)
            }
        } catch {
            return .error(500, "The image couldn't be staged.")
        }
        defer { try? FileManager.default.removeItem(at: folder) }
        guard NSImage(contentsOf: file) != nil else {
            return .error(415, "The body isn't an image Aktar can read.")
        }
        let pieces = await Task.detached(priority: .userInitiated) { TextRecognition.pieces(in: file) }.value
        let rows = TextRecognition.rows(from: pieces)
        let lines = rows.map { row in
            TextLineDTO(text: row.map(\.text).joined(separator: " "), box: Self.union(row.map(\.box)))
        }
        return .json(200, TextDTO(text: TextRecognition.format(rows, as: .plain), lines: lines))
    }

    private static func union(_ boxes: [CGRect]) -> [Double] {
        let box = boxes.dropFirst().reduce(boxes.first ?? .zero) { $0.union($1) }
        return [box.minX, box.minY, box.width, box.height].map { (Double($0) * 10_000).rounded() / 10_000 }
    }

    struct TextDTO: Encodable {
        let text: String
        let lines: [TextLineDTO]
    }

    /// `box`: x, y, width, height as fractions of the image, from its
    /// top left corner.
    struct TextLineDTO: Encodable {
        let text: String
        let box: [Double]
    }

    // MARK: - Pages

    private struct GalleryBody: Decodable {
        var uploadIds: [String]
        var title: String?
    }

    private func createGallery(_ request: HTTPRequest) async -> HTTPResponse {
        guard let body = try? decode(GalleryBody.self, from: request), !body.uploadIds.isEmpty else {
            return .error(400, "uploadIds is required: the IDs of uploads already made.")
        }
        let requested = body.uploadIds.compactMap(UUID.init(uuidString:))
        guard requested.count == body.uploadIds.count else { return .error(400, "uploadIds has an ID that isn't one.") }
        let manager = appState.uploadManager
        var records = requested.compactMap { manager.repository.record(id: $0) }.filter { $0.trashedAt == nil }
        guard records.count == requested.count else { return .error(404, "No upload with one of those IDs.") }
        // Limited uploads are left out: the page would show them to every
        // visitor (docs/aktar-edge.md, E2).
        records.removeAll { $0.isEdgeLimited }
        guard !records.isEmpty else { return .error(400, "Uploads with a download limit can't be in a gallery.") }
        let ids = records.map(\.id)
        let items = records.map { manager.bulkItem($0) }
        guard let hostID = BulkEligibility.galleryHosts(items).first?.id,
              let host = appState.destinationStore.destinations.first(where: { $0.id == hostID }) else {
            return .error(409, "None of these uploads is on a destination that can hold share pages.")
        }
        do {
            let result = try await manager.shareAsGallery(ids, host: host, deleteAfterDays: nil)
            if let title = body.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                manager.repository.library.updateGallery(result.gallery, memberIDs: result.gallery.members, title: title)
            }
            return .json(201, ["gallery": GalleryDTO(id: result.gallery.id.uuidString, url: result.link.absoluteString, title: result.gallery.title, count: result.gallery.members.count)])
        } catch {
            return .error(502, error.localizedDescription)
        }
    }

    struct GalleryDTO: Encodable {
        let id: String
        let url: String
        let title: String
        let count: Int
    }

    private func createSharePage(id: String) async -> HTTPResponse {
        guard let uuid = UUID(uuidString: id), let record = appState.uploadManager.repository.record(id: uuid) else {
            return .error(404, "No upload with that ID.")
        }
        if let problem = EdgeLocalAPI.sharePageProblem(objectKey: record.objectKey, edgeLimit: record.edgeLimit) {
            return .error(400, problem)
        }
        do {
            let (url, created) = try await appState.uploadManager.ensureSharePage(for: record)
            return .json(created ? 201 : 200, ["sharePage": ["url": url.absoluteString]])
        } catch let error as UploadManager.SharePageError {
            return .error(error == .downloadLimit ? 400 : 409, error.localizedDescription)
        } catch {
            return .error(502, error.localizedDescription)
        }
    }

    // MARK: - GIF

    /// Convert to GIF for an upload that is a video: the GIF goes up as a
    /// new upload, the answer is that upload.
    private func convertUploadToGIF(id: String) async -> HTTPResponse {
        guard let uuid = UUID(uuidString: id), let record = appState.uploadManager.repository.record(id: uuid) else {
            return .error(404, "No upload with that ID.")
        }
        guard GIFTasks.canConvert(record) else {
            return .error(400, "That upload isn't a video.")
        }
        guard let folder = try? TempFiles.newFolder(in: TempFiles.localAPI) else {
            return .error(500, "No room for the GIF.")
        }
        defer { try? FileManager.default.removeItem(at: folder) }
        var video: URL
        if let captureID = record.captureId.flatMap(UUID.init(uuidString:)), let capture = CaptureCenter.shared.capture(captureID), capture.isRecording {
            video = capture.currentVideoURL
        } else {
            let ext = (record.objectKey as NSString).pathExtension
            video = folder.appendingPathComponent("video").appendingPathExtension(ext.isEmpty ? "mp4" : ext)
            do {
                try await appState.uploadManager.downloadForTranscript(record, to: video)
            } catch {
                return .error(502, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
        let name = GIFOptions.filename(forVideo: record.localFilename)
        let output = folder.appendingPathComponent(name)
        do {
            _ = try await GIFTasks.shared.make(video: video, name: name, to: output)
        } catch {
            return .error(500, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        return await uploadWaiting(UploadInput(fileURL: output, originalFilename: name, source: .filePicker))
    }

    // MARK: - File requests

    private struct FileRequestBody: Decodable {
        var destinationId: String?
        var title: String?
        var expiresIn: Double?
        var maxFiles: Int?
        var maxBytes: Int64?
        var note: String?
    }

    private func createFileRequest(_ request: HTTPRequest) async -> HTTPResponse {
        let body = (try? decode(FileRequestBody.self, from: request)) ?? FileRequestBody()
        let store = appState.destinationStore
        guard let destination = body.destinationId.flatMap({ id in store.destinations.first { $0.id.uuidString == id } }) ?? store.defaultDestination else {
            return .error(404, "No destination with that ID.")
        }
        var draft = FileRequestService.Draft(destination: destination)
        draft.title = body.title ?? ""
        draft.note = body.note ?? ""
        if let seconds = body.expiresIn {
            // Presigned upload links work for 7 days at most.
            guard seconds >= 3_600, seconds <= 7 * 86_400 else { return .error(400, "expiresIn is in seconds, from 3600 (1 hour) to 604800 (7 days).") }
            draft.duration = seconds
        }
        if let files = body.maxFiles {
            guard (1...FileRequests.slotOptions.max()!).contains(files) else { return .error(400, "maxFiles must be from 1 to \(FileRequests.slotOptions.max()!).") }
            draft.slots = files
        }
        if let bytes = body.maxBytes {
            guard bytes > 0, bytes <= FileRequests.sizeOptions.max()! else { return .error(400, "maxBytes must be from 1 to \(FileRequests.sizeOptions.max()!).") }
            draft.maxBytes = bytes
        }
        do {
            let created = try await appState.fileRequests.create(draft)
            return .json(201, ["fileRequest": FileRequestDTO(id: created.id, url: created.link, expiresAt: created.expiresAt, maxFiles: created.slotCount)])
        } catch {
            return .error(409, error.localizedDescription)
        }
    }

    struct FileRequestDTO: Encodable {
        let id: String
        let url: String
        let expiresAt: Date
        let maxFiles: Int
    }

    // MARK: - Stats

    private func stats(_ request: HTTPRequest) -> HTTPResponse {
        let days = request.query["days"].flatMap(Int.init) ?? 30
        guard (1...3_650).contains(days) else { return .error(400, "days must be from 1 to 3650.") }
        let since = Date.now.addingTimeInterval(-Double(days) * 86_400)
        let manager = appState.uploadManager
        let records = appState.destinationStore.destinations
            .flatMap { manager.repository.records(destinationID: $0.id) }
            .filter { $0.createdAt >= since }
        var perDestination: [UUID: (count: Int, bytes: Int64)] = [:]
        for record in records {
            let current = perDestination[record.destinationID] ?? (0, 0)
            perDestination[record.destinationID] = (current.count + 1, current.bytes + Int64(record.byteSize))
        }
        let names = Dictionary(uniqueKeysWithValues: appState.destinationStore.destinations.map { ($0.id, $0.name) })
        let clicks = records.compactMap { manager.shortLinks.active(for: $0.id)?.clicks ?? nil }.reduce(0, +)
        return .json(200, StatsDTO(
            days: days,
            uploads: records.count,
            bytes: records.reduce(0) { $0 + Int64($1.byteSize) },
            destinations: perDestination.map { StatsDTO.Destination(id: $0.key.uuidString, name: names[$0.key], uploads: $0.value.count, bytes: $0.value.bytes) }
                .sorted { $0.uploads > $1.uploads },
            shortLinkClicks: clicks
        ))
    }

    struct StatsDTO: Encodable {
        struct Destination: Encodable {
            let id: String
            let name: String?
            let uploads: Int
            let bytes: Int64
        }

        let days: Int
        let uploads: Int
        let bytes: Int64
        let destinations: [Destination]
        /// Clicks the app knows of, from the short links' last check.
        let shortLinkClicks: Int
    }
}

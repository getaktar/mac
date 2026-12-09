import AppKit
import UniformTypeIdentifiers
import Vision

/// "Check for sensitive info before uploading" (docs/capture-editor.md,
/// "Sensitive info"): images through Vision's text recognition, text
/// files as they are, both through `SensitiveInfo`, entirely on this Mac.
/// An upload someone made waits on a sheet when something is found; one
/// nobody is there for goes on, and a notification says what was found.
/// No check takes longer than 3 seconds: past that, the upload goes on.
@MainActor
enum SensitiveCheck {
    nonisolated static let timeout: Duration = .seconds(3)
    nonisolated static let maxImagePixels = 50_000_000
    nonisolated static let maxTextBytes = 1_000_000

    static var isEnabled: Bool { CaptureSettings.checksSensitiveInfo }

    enum Target: Sendable {
        case image
        case text
    }

    /// What was found in one file.
    struct Finding: Sendable {
        let target: Target
        let kinds: [SensitiveInfo.Kind]
        /// Images: the boxes, in pixels of the image (origin top left).
        let boxes: [CGRect]
        /// Text: the text and its matches, for masking.
        let text: String?
        let matches: [SensitiveInfo.Match]
    }

    // MARK: - Which uploads

    /// Nobody to ask: a watched folder's file, the local API, Shortcuts.
    nonisolated static func isUnattended(_ input: UploadInput) -> Bool {
        input.watch != nil || input.isUnattended
    }

    /// An upload made by hand, of a file the check reads.
    static func wantsCheck(_ input: UploadInput) -> Bool {
        !isUnattended(input) && !input.skipsSensitiveCheck && input.request == nil
            && input.replacing == nil && input.remote == nil && target(for: input.fileURL) != nil
    }

    /// Images up to 50 megapixels; `text/*`, JSON, YAML and `.env` files up
    /// to 1 MB.
    nonisolated static func target(for url: URL) -> Target? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey]),
              values.isRegularFile == true else { return nil }
        let name = url.lastPathComponent.lowercased()
        let type = values.contentType ?? UTType(filenameExtension: url.pathExtension)
        if let type, type.conforms(to: .image) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width * height <= maxImagePixels else { return nil }
            return .image
        }
        let isText = type.map { $0.conforms(to: .text) || $0.conforms(to: .json) || $0.conforms(to: .yaml) } ?? false
        let isEnv = name == ".env" || name.hasPrefix(".env.") || name.hasSuffix(".env")
        guard isText || isEnv, (values.fileSize ?? .max) <= maxTextBytes else { return nil }
        return .text
    }

    // MARK: - Looking

    /// What the file holds, or nil when nothing (or it couldn't be read).
    nonisolated static func scan(_ url: URL) -> Finding? {
        switch target(for: url) {
        case .image: return scanImage(url)
        case .text: return scanText(url)
        case nil: return nil
        }
    }

    nonisolated static func scanText(_ url: URL) -> Finding? {
        guard let data = try? Data(contentsOf: url), data.count <= maxTextBytes else { return nil }
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        let matches = SensitiveInfo.matches(in: text)
        guard !matches.isEmpty else { return nil }
        return Finding(target: .text, kinds: matches.map(\.kind), boxes: [], text: text, matches: matches)
    }

    /// Each recognized line through the patterns; a match's box is the
    /// part of the line Vision puts it in.
    nonisolated static func scanImage(_ url: URL) -> Finding? {
        guard let image = CaptureImageIO.load(url) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Corrections would "fix" keys into words.
        request.usesLanguageCorrection = false
        request.automaticallyDetectsLanguage = true
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil else { return nil }
        var kinds: [SensitiveInfo.Kind] = []
        var boxes: [CGRect] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let line = candidate.string
            // Matched with a label's spaces joined; same length, so the
            // ranges are the line's.
            for match in SensitiveInfo.matches(in: SensitiveInfo.joiningLabelWords(line)) {
                kinds.append(match.kind)
                let normalized: CGRect
                if let range = Range(match.range, in: line), let box = try? candidate.boundingBox(for: range) {
                    normalized = box.boundingBox
                } else {
                    normalized = observation.boundingBox
                }
                boxes.append(SensitiveRedaction.pixelBox(normalized, width: image.width, height: image.height))
            }
        }
        guard !kinds.isEmpty else { return nil }
        return Finding(target: .image, kinds: kinds, boxes: boxes, text: nil, matches: [])
    }

    /// The scans of every file at once, given 3 seconds in all; a file not
    /// done by then counts as clean.
    static func scanAll(_ urls: [URL]) async -> [URL: Finding] {
        await withTaskGroup(of: (URL, Finding?)?.self) { group in
            for url in urls {
                group.addTask { (url, await Task.detached(priority: .userInitiated) { scan(url) }.value) }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            var found: [URL: Finding] = [:]
            var done = 0
            for await result in group {
                guard let result else { break }
                if let finding = result.1 { found[result.0] = finding }
                done += 1
                if done == urls.count { break }
            }
            group.cancelAll()
            return found
        }
    }

    // MARK: - Asking

    /// The inputs to upload after the check: as they were, with a blurred
    /// or masked file in place of theirs, or without the ones cancelled or
    /// taken to the editor.
    static func review(_ inputs: [UploadInput]) async -> [UploadInput] {
        let checked = inputs.filter(wantsCheck)
        let findings = await scanAll(checked.map(\.fileURL))
        guard !findings.isEmpty else { return inputs }
        var result: [UploadInput] = []
        for input in inputs {
            guard wantsCheck(input), let finding = findings[input.fileURL] else {
                result.append(input)
                continue
            }
            if let kept = ask(input, finding) { result.append(kept) }
        }
        return result
    }

    private static func ask(_ input: UploadInput, _ finding: Finding) -> UploadInput? {
        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
        NSApp.activate(ignoringOtherApps: true)
        let summary = SensitiveInfo.summary(finding.kinds)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.informativeText = String(localized: "\(input.originalFilename) is about to be uploaded. Found on this Mac; nothing was sent anywhere.")
        switch finding.target {
        case .image:
            alert.messageText = String(localized: "This image shows \(summary).")
            if let thumbnail = CaptureImageIO.thumbnail(input.fileURL, maxPixels: 256) {
                alert.icon = NSImage(cgImage: thumbnail, size: .zero)
            }
            alert.addButton(withTitle: String(localized: "Blur and Upload"))
            alert.addButton(withTitle: String(localized: "Review in Editor"))
            alert.addButton(withTitle: String(localized: "Upload As Is"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                guard let blurred = blur(input, finding) else {
                    NSSound.beep()
                    return nil
                }
                return blurred
            case .alertSecondButtonReturn:
                if let id = prepare(input, finding)?.id { CaptureCenter.shared.edit(id, sensitiveReviewed: true) }
                return nil
            case .alertThirdButtonReturn:
                return skipping(input)
            default:
                return nil
            }
        case .text:
            alert.messageText = String(localized: "This text has \(summary).")
            alert.addButton(withTitle: String(localized: "Mask and Upload"))
            alert.addButton(withTitle: String(localized: "Upload As Is"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                return mask(input, finding)
            case .alertSecondButtonReturn:
                return skipping(input)
            default:
                return nil
            }
        }
    }

    private static func skipping(_ input: UploadInput) -> UploadInput {
        var input = input
        input.skipsSensitiveCheck = true
        return input
    }

    // MARK: - Blur and mask

    /// The capture behind the input (one made for an image file that had
    /// none), with pixelate items over what was found, saved with its
    /// export.
    private static func prepare(_ input: UploadInput, _ finding: Finding) -> CapturesFolder.Capture? {
        let center = CaptureCenter.shared
        let folder = center.folder
        var exported = false
        var capture: CapturesFolder.Capture?
        if let id = input.captureID, let existing = folder.capture(id) {
            capture = existing
            // The boxes are of what was checked: the last export, if any.
            exported = existing.hasRendered
        } else {
            capture = center.add(fileAt: input.fileURL)
        }
        guard let capture, let original = CaptureImageIO.load(capture.originalURL) else { return nil }
        var document = folder.document(capture.id)
            ?? CaptureDocument(width: original.width, height: original.height, scale: CaptureImageIO.scale(of: capture.originalURL))
        SensitiveRedaction.addPixelation(over: finding.boxes, to: &document, exported: exported)
        document.touch()
        guard let rendered = CaptureRenderer.render(document, image: original),
              let png = CaptureImageIO.data(rendered, scale: document.imageScale) else { return nil }
        do {
            try folder.save(document: document, rendered: png, for: capture.id)
        } catch {
            return nil
        }
        center.refresh()
        return folder.capture(capture.id)
    }

    private static func blur(_ input: UploadInput, _ finding: Finding) -> UploadInput? {
        guard let capture = prepare(input, finding),
              let folder = try? TempFiles.newFolder(in: TempFiles.clipboard) else { return nil }
        let base = (input.originalFilename as NSString).deletingPathExtension
        let name = (base.isEmpty ? "capture" : base) + ".png"
        let url = folder.appendingPathComponent(name)
        do {
            try FileManager.default.copyItem(at: capture.renderedURL, to: url)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        TempFiles.removeIfOwned(input.fileURL)
        var blurred = input.withFile(url, filename: name)
        blurred.captureID = capture.id
        blurred.skipsSensitiveCheck = true
        return blurred
    }

    private static func mask(_ input: UploadInput, _ finding: Finding) -> UploadInput? {
        guard let text = finding.text, let folder = try? TempFiles.newFolder(in: TempFiles.clipboard) else { return nil }
        let url = folder.appendingPathComponent(input.originalFilename.isEmpty ? "text.txt" : input.originalFilename)
        do {
            try Data(SensitiveInfo.masked(text, matches: finding.matches).utf8).write(to: url, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        TempFiles.removeIfOwned(input.fileURL)
        var masked = input.withFile(url, filename: input.originalFilename)
        masked.skipsSensitiveCheck = true
        return masked
    }

    // MARK: - Nobody to ask

    /// Uploads that don't wait: checked alongside, and a notification
    /// names what was found.
    static func notifyInBackground(_ inputs: [UploadInput]) {
        let files = inputs.filter { $0.remote == nil && $0.request == nil && !$0.skipsSensitiveCheck }
            .map { (url: $0.fileURL, name: $0.originalFilename) }
        guard !files.isEmpty else { return }
        Task {
            let findings = await scanAll(files.map(\.url))
            for file in files {
                guard let finding = findings[file.url] else { continue }
                NotificationService.notifySensitiveInfo(filename: file.name, summary: SensitiveInfo.summary(finding.kinds))
            }
        }
    }
}

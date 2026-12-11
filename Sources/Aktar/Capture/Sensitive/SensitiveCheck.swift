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
    /// PDFs, ZIPs and folders take longer to read (docs/checks-and-extras.md,
    /// part 1): a batch with one of them gets this long instead.
    nonisolated static let longTimeout: Duration = .seconds(10)
    nonisolated static let maxImagePixels = 50_000_000
    nonisolated static let maxTextBytes = 1_000_000

    static var isEnabled: Bool { CaptureSettings.checksSensitiveInfo }

    typealias Target = SensitiveFiles.Target

    /// What was found in one file.
    struct Finding: Sendable {
        let target: Target
        let kinds: [SensitiveInfo.Kind]
        /// Images: the boxes, in pixels of the image (origin top left).
        let boxes: [CGRect]
        /// Text: the text and its matches, for masking.
        let text: String?
        let matches: [SensitiveInfo.Match]
        /// PDFs, ZIPs and folders: what was found where.
        var items: [SensitiveFiles.Item] = []
        /// Images: each box's match, its middle left out.
        var previews: [String] = []

        /// Only the image boxes at `indices`.
        func keeping(_ indices: Set<Int>) -> Finding {
            let order = boxes.indices.filter(indices.contains)
            return Finding(target: target, kinds: order.map { kinds[$0] }, boxes: order.map { boxes[$0] }, text: text, matches: matches, items: items, previews: order.map { previews.indices.contains($0) ? previews[$0] : "" })
        }

        /// What the notification says after "Aktar found".
        func summary(filename: String) -> String {
            switch target {
            case .image, .text: SensitiveInfo.summary(kinds)
            case .pdf, .zip, .folder: SensitiveFiles.contents(items)
            }
        }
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

    nonisolated static func target(for url: URL) -> Target? {
        SensitiveFiles.target(for: url)
    }

    // MARK: - Looking

    /// What the file holds, or nil when nothing (or it couldn't be read).
    nonisolated static func scan(_ url: URL) -> Finding? {
        switch target(for: url) {
        case .image: return scanImage(url)
        case .text: return scanText(url)
        case .pdf: return scanFile(.pdf, SensitiveFiles.scanPDF(url))
        case .zip: return scanFile(.zip, SensitiveFiles.scanZIP(url))
        case .folder: return scanFile(.folder, SensitiveFiles.scanFolder(url))
        case nil: return nil
        }
    }

    nonisolated private static func scanFile(_ target: Target, _ items: [SensitiveFiles.Item]?) -> Finding? {
        guard let items, !items.isEmpty else { return nil }
        return Finding(target: target, kinds: items.flatMap(\.kinds), boxes: [], text: nil, matches: [], items: items)
    }

    nonisolated static func scanText(_ url: URL) -> Finding? {
        guard let data = try? Data(contentsOf: url), data.count <= maxTextBytes,
              let text = SensitiveFiles.text(of: data) else { return nil }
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
        var previews: [String] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let line = candidate.string
            // Matched with a label's spaces joined; same length, so the
            // ranges are the line's.
            for match in SensitiveInfo.matches(in: SensitiveInfo.joiningLabelWords(line)) {
                kinds.append(match.kind)
                previews.append(SensitiveInfo.preview((line as NSString).substring(with: match.range)))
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
        return Finding(target: .image, kinds: kinds, boxes: boxes, text: nil, matches: [], previews: previews)
    }

    /// The scans of every file at once, given 3 seconds in all (10 when
    /// there's a PDF, ZIP or folder); a file not done by then counts as
    /// clean.
    static func scanAll(_ urls: [URL]) async -> [URL: Finding] {
        let limit = urls.contains { target(for: $0)?.isSlow == true } ? longTimeout : timeout
        return await withTaskGroup(of: (URL, Finding?)?.self) { group in
            for url in urls {
                group.addTask { (url, await Task.detached(priority: .userInitiated) { scan(url) }.value) }
            }
            group.addTask {
                try? await Task.sleep(for: limit)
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
            switch SensitiveImageReview.run(input: input, finding: finding) {
            case .blur(let indices):
                guard let blurred = blur(input, finding.keeping(indices)) else {
                    NSSound.beep()
                    return nil
                }
                return blurred
            case .editor:
                if let id = prepare(input, finding)?.id { CaptureCenter.shared.edit(id, sensitiveReviewed: true) }
                return nil
            case .uploadAnyway:
                return skipping(input)
            case .cancel:
                return nil
            }
        case .pdf, .zip, .folder:
            alert.messageText = SensitiveFiles.summary(filename: input.originalFilename, items: finding.items) + "."
            alert.icon = NSWorkspace.shared.icon(forFile: input.fileURL.path)
            // A folder is zipped by Aktar, so files can be left out of it.
            let leavesOut = finding.target == .folder
            if leavesOut { alert.addButton(withTitle: String(localized: "Leave Out These Files")) }
            alert.addButton(withTitle: String(localized: "Upload As Is"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            let response = alert.runModal()
            switch (leavesOut, response) {
            case (true, .alertFirstButtonReturn):
                var trimmed = skipping(input)
                trimmed.leftOutPaths = SensitiveFiles.leftOutPaths(finding.items)
                return trimmed
            case (true, .alertSecondButtonReturn), (false, .alertFirstButtonReturn):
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
        guard let rendered = CaptureRenderer.render(document, image: original, layers: folder.layers(capture.id, document: document)),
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
                NotificationService.notifySensitiveInfo(filename: file.name, summary: finding.summary(filename: file.name))
            }
        }
    }
}

import AppKit
import AVFoundation
import ScreenCaptureKit

/// What is recorded (docs/screen-recording.md, part 1 "Starting").
enum RecordingTarget: Equatable, Sendable {
    /// A whole display.
    case display(CGDirectDisplayID)
    /// A fixed rectangle of one display, in its points (top left origin).
    case area(CGDirectDisplayID, CGRect)
    /// One window, followed when it moves.
    case window(CGWindowID)

    var displayID: CGDirectDisplayID? {
        switch self {
        case .display(let id), .area(let id, _): id
        case .window: nil
        }
    }
}

/// The capture side of a recording: ScreenCaptureKit for the screen and
/// the system audio, AVCaptureSession for the microphone (macOS 14 has no
/// microphone in ScreenCaptureKit), everything handed to a
/// `FragmentedMP4Writer`. Aktar's own windows are never in it.
final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum RecorderError: LocalizedError {
        case noContent
        case windowGone
        case microphone

        var errorDescription: String? {
            switch self {
            case .noContent: String(localized: "macOS didn\u{2019}t hand over the screen. Check Screen Recording for Aktar in System Settings.")
            case .windowGone: String(localized: "The window isn\u{2019}t on screen anymore.")
            case .microphone: String(localized: "The microphone couldn\u{2019}t be opened.")
            }
        }
    }

    let writer: FragmentedMP4Writer
    let options: RecordingOptions
    /// Where it is on screen (Cocoa coordinates) for the border, nil for
    /// a window (it moves).
    let screenFrame: CGRect?
    /// Called once when ScreenCaptureKit stops by itself (the window
    /// closed, the display went away).
    var onStreamStopped: (@Sendable (Error?) -> Void)?

    /// Made in init, with this recorder as its delegate (SCStream takes
    /// its delegate only when it's made).
    private var stream: SCStream?
    private let captureQueue = DispatchQueue(label: "com.getaktar.recording.capture")
    private var microphone: AVCaptureSession?
    private var stopping = false

    private init(filter: SCContentFilter, configuration: SCStreamConfiguration, writer: FragmentedMP4Writer, options: RecordingOptions, screenFrame: CGRect?) throws {
        self.writer = writer
        self.options = options
        self.screenFrame = screenFrame
        super.init()
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
        if options.systemAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: captureQueue)
        }
        self.stream = stream
    }

    /// Sets everything up; nothing is recorded until `start()`.
    /// `includedWindowIDs`: Aktar's windows that belong in the recording
    /// (the webcam bubble, clicks and keys; docs/recording-tools.md).
    static func make(target: RecordingTarget, options: RecordingOptions, fileURL: URL, includedWindowIDs: [CGWindowID] = [], onSegment: FragmentedMP4Writer.SegmentHandler?) async throws -> ScreenRecorder {
        guard var content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else {
            throw RecorderError.noContent
        }
        // Windows ordered in a moment ago may not be listed yet.
        var included = content.windows.filter { includedWindowIDs.contains($0.windowID) }
        for _ in 0 ..< 5 where included.count < includedWindowIDs.count {
            try? await Task.sleep(for: .milliseconds(100))
            if let again = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) {
                content = again
                included = content.windows.filter { includedWindowIDs.contains($0.windowID) }
            }
        }
        let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let configuration = SCStreamConfiguration()
        let filter: SCContentFilter
        var pixels: CGSize
        var refreshRate = 60.0
        var screenFrame: CGRect?

        switch target {
        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id }) else { throw RecorderError.windowGone }
            filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = CGFloat(filter.pointPixelScale)
            pixels = CGSize(width: filter.contentRect.width * scale, height: filter.contentRect.height * scale)
            configuration.ignoreShadowsSingleWindow = true
            if let screen = NSScreen.screens.first(where: { $0.frame.intersects(Self.cocoaFrame(of: window.frame)) }) {
                refreshRate = Double(screen.maximumFramesPerSecond)
            }
        case .display(let id), .area(let id, _):
            guard let display = content.displays.first(where: { $0.displayID == id }) else { throw RecorderError.noContent }
            filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: included)
            let screen = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
            let scale = screen?.backingScaleFactor ?? CGFloat(filter.pointPixelScale)
            refreshRate = Double(screen?.maximumFramesPerSecond ?? 60)
            if case .area(_, let rect) = target {
                configuration.sourceRect = rect
                pixels = CGSize(width: rect.width * scale, height: rect.height * scale)
                if let screen {
                    screenFrame = CGRect(x: screen.frame.minX + rect.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
                }
            } else {
                pixels = CGSize(width: CGFloat(display.width) * scale, height: CGFloat(display.height) * scale)
                screenFrame = screen?.frame
            }
        }

        var options = options
        options.frameRate = RecordingMath.frameRate(options.frameRate, refreshRate: refreshRate)
        let size = RecordingMath.outputSize(pixels: pixels)
        configuration.width = size.width
        configuration.height = size.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.frameRate))
        configuration.showsCursor = options.showsCursor
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        configuration.queueDepth = 8
        configuration.scalesToFit = true
        configuration.capturesAudio = options.systemAudio
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = Int(FragmentedMP4Writer.sampleRate)
        configuration.channelCount = 2

        let writer = try FragmentedMP4Writer(fileURL: fileURL, width: size.width, height: size.height, options: options, onSegment: onSegment)
        do {
            return try ScreenRecorder(filter: filter, configuration: configuration, writer: writer, options: options, screenFrame: screenFrame)
        } catch {
            writer.discard()
            throw error
        }
    }

    func start() async throws {
        if let id = options.microphoneID {
            try startMicrophone(id)
        }
        do {
            try await stream?.startCapture()
        } catch {
            microphone?.stopRunning()
            throw error
        }
    }

    /// Stops capturing; the writer is finished by the session.
    func stop() async {
        guard !stopping else { return }
        stopping = true
        microphone?.stopRunning()
        try? await stream?.stopCapture()
    }

    // MARK: - Microphone

    private func startMicrophone(_ id: String) throws {
        guard let device = AVCaptureDevice(uniqueID: id) ?? AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: device) else { throw RecorderError.microphone }
        let session = AVCaptureSession()
        let output = AVCaptureAudioDataOutput()
        guard session.canAddInput(input), session.canAddOutput(output) else { throw RecorderError.microphone }
        session.addInput(input)
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: captureQueue)
        session.startRunning()
        microphone = session
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        writer.appendAudio(sampleBuffer, from: .microphone)
    }

    // MARK: - SCStreamOutput, SCStreamDelegate

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        switch type {
        case .screen:
            guard Self.isCompleteFrame(sampleBuffer) else { return }
            writer.appendVideo(sampleBuffer)
        case .audio:
            writer.appendAudio(sampleBuffer, from: .system)
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        guard !stopping else { return }
        stopping = true
        microphone?.stopRunning()
        onStreamStopped?(error)
    }

    /// ScreenCaptureKit also sends idle and blank frames; only complete
    /// ones carry a new picture.
    private static func isCompleteFrame(_ sample: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }

    /// A window's frame from ScreenCaptureKit (top left origin) in Cocoa
    /// coordinates.
    private static func cocoaFrame(of frame: CGRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
    }
}

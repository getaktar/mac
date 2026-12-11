import AppKit

/// The overlay toolbar's Options menu in record mode: frame rate, system
/// audio, microphone, cursor, webcam, clicks, cursor highlight and keys,
/// the same values as Settings > Recording.
@MainActor
final class RecordingOptionsButton: NSObject, NSMenuDelegate {
    private static var handlers: [RecordingOptionsButton] = []

    static func make() -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.bezelStyle = .rounded
        let handler = RecordingOptionsButton()
        handlers = [handler]
        button.menu?.delegate = handler
        handler.rebuild(button.menu!)
        return button
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild(menu)
    }

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()
        // A pull-down's first item is its title.
        let title = NSMenuItem(title: String(localized: "Options"), action: nil, keyEquivalent: "")
        title.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        menu.addItem(title)

        // Format: Video or GIF (docs/recording-tools.md, part 1).
        for format in RecordingSettings.Format.allCases {
            let item = NSMenuItem(title: format.title, action: #selector(pickFormat(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = format.rawValue
            item.state = RecordingSettings.format == format ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let isGIF = RecordingSettings.format == .gif

        let rates = RecordingMath.frameRates(refreshRate: Double(NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60))
        for rate in rates {
            let item = NSMenuItem(title: String(localized: "\(rate) fps"), action: #selector(pickRate(_:)), keyEquivalent: "")
            item.target = self
            item.tag = rate
            item.state = RecordingSettings.frameRate == rate ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let audio = NSMenuItem(title: String(localized: "System Audio"), action: #selector(toggleSystemAudio), keyEquivalent: "")
        audio.target = isGIF ? nil : self
        audio.action = isGIF ? nil : #selector(toggleSystemAudio)
        audio.state = RecordingSettings.systemAudio && !isGIF ? .on : .off
        menu.addItem(audio)

        let microphones = NSMenuItem(title: String(localized: "Microphone"), action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        let off = NSMenuItem(title: String(localized: "Off"), action: #selector(pickMicrophone(_:)), keyEquivalent: "")
        off.target = self
        off.representedObject = ""
        off.state = RecordingSettings.microphoneID == nil ? .on : .off
        submenu.addItem(off)
        for device in MicrophonePermission.devices() {
            let item = NSMenuItem(title: device.localizedName, action: #selector(pickMicrophone(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = device.uniqueID
            item.state = RecordingSettings.microphoneID == device.uniqueID ? .on : .off
            submenu.addItem(item)
        }
        // Greyed out for a GIF: it has no sound.
        microphones.submenu = isGIF ? nil : submenu
        menu.addItem(microphones)

        let cursor = NSMenuItem(title: String(localized: "Show the Cursor"), action: #selector(toggleCursor), keyEquivalent: "")
        cursor.target = self
        cursor.state = RecordingSettings.showsCursor ? .on : .off
        menu.addItem(cursor)

        // Part 2 of docs/recording-tools.md.
        menu.addItem(.separator())
        let webcam = NSMenuItem(title: String(localized: "Webcam"), action: nil, keyEquivalent: "")
        let cameras = NSMenu()
        let noCamera = NSMenuItem(title: String(localized: "Off"), action: #selector(pickWebcam(_:)), keyEquivalent: "")
        noCamera.target = self
        noCamera.representedObject = ""
        noCamera.state = RecordingSettings.webcamID == nil ? .on : .off
        cameras.addItem(noCamera)
        for device in CameraPermission.devices() {
            let item = NSMenuItem(title: device.localizedName, action: #selector(pickWebcam(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = device.uniqueID
            item.state = RecordingSettings.webcamID == device.uniqueID ? .on : .off
            cameras.addItem(item)
        }
        webcam.submenu = cameras
        menu.addItem(webcam)
        addToggle(menu, String(localized: "Show Clicks"), RecordingSettings.showsClicks, #selector(toggleClicks))
        addToggle(menu, String(localized: "Highlight the Cursor"), RecordingSettings.highlightsCursor, #selector(toggleHighlight))
        addToggle(menu, String(localized: "Show Keystrokes"), RecordingSettings.showsKeys, #selector(toggleKeys))
    }

    private func addToggle(_ menu: NSMenu, _ title: String, _ on: Bool, _ action: Selector) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = on ? .on : .off
        menu.addItem(item)
    }

    @objc private func pickWebcam(_ sender: NSMenuItem) {
        let id = sender.representedObject as? String
        RecordingSettings.webcamID = id?.isEmpty == false ? id : nil
    }

    @objc private func pickFormat(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let format = RecordingSettings.Format(rawValue: raw) {
            RecordingSettings.format = format
        }
    }

    @objc private func toggleClicks() { RecordingSettings.showsClicks.toggle() }
    @objc private func toggleHighlight() { RecordingSettings.highlightsCursor.toggle() }

    /// Turning keys on asks for Input Monitoring (only then).
    @objc private func toggleKeys() {
        RecordingSettings.showsKeys.toggle()
        if RecordingSettings.showsKeys, !InputMonitoringPermission.isGranted {
            InputMonitoringPermission.request()
        }
    }

    @objc private func pickRate(_ sender: NSMenuItem) { RecordingSettings.frameRate = sender.tag }
    @objc private func toggleSystemAudio() { RecordingSettings.systemAudio.toggle() }
    @objc private func toggleCursor() { RecordingSettings.showsCursor.toggle() }

    @objc private func pickMicrophone(_ sender: NSMenuItem) {
        let id = sender.representedObject as? String
        RecordingSettings.microphoneID = id?.isEmpty == false ? id : nil
    }
}

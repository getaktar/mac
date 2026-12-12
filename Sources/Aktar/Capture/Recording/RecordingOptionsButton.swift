import AppKit

/// The overlay toolbar's controls in record mode: Camera, Microphone,
/// System Audio and Effects, each a pull-down titled with what's chosen,
/// the same values as Settings > Recording.
@MainActor
final class RecordingOptionsButton: NSObject, NSMenuDelegate {
    enum Part {
        case camera, microphone, effects
    }

    private static var handlers: [RecordingOptionsButton] = []
    private let part: Part

    private init(part: Part) {
        self.part = part
    }

    /// Called once per toolbar, before the parts are made.
    static func reset() { handlers = [] }

    static func make(_ part: Part) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.bezelStyle = .rounded
        button.controlSize = .large
        let handler = RecordingOptionsButton(part: part)
        handlers.append(handler)
        button.menu?.delegate = handler
        handler.rebuild(button.menu!)
        return button
    }

    /// System Audio: on or off; off and greyed for a GIF.
    static func systemAudioToggle() -> NSButton {
        let handler = RecordingOptionsButton(part: .effects)
        handlers.append(handler)
        let isGIF = RecordingSettings.format == .gif
        let button = NSButton(title: String(localized: "System Audio"), target: handler, action: #selector(toggleSystemAudioButton(_:)))
        button.setButtonType(.pushOnPushOff)
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.image = NSImage(systemSymbolName: "speaker.wave.2", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.state = RecordingSettings.systemAudio && !isGIF ? .on : .off
        button.isEnabled = !isGIF
        return button
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild(menu)
    }

    /// After a pick, so the button's title shows it.
    func menuDidClose(_ menu: NSMenu) {
        DispatchQueue.main.async { [weak self, weak menu] in
            if let self, let menu { self.rebuild(menu) }
        }
    }

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()
        switch part {
        case .camera: buildCamera(menu)
        case .microphone: buildMicrophone(menu)
        case .effects: buildEffects(menu)
        }
    }

    /// A pull-down's first item is its title.
    private func addTitle(_ menu: NSMenu, _ title: String, _ symbol: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        menu.addItem(item)
    }

    private func buildCamera(_ menu: NSMenu) {
        let devices = CameraPermission.devices()
        let current = devices.first { $0.uniqueID == RecordingSettings.webcamID }
        addTitle(menu, current?.localizedName ?? String(localized: "No Camera"), current == nil ? "video.slash" : "web.camera")
        let off = NSMenuItem(title: String(localized: "No Camera"), action: #selector(pickWebcam(_:)), keyEquivalent: "")
        off.target = self
        off.representedObject = ""
        off.state = RecordingSettings.webcamID == nil ? .on : .off
        menu.addItem(off)
        menu.addItem(.separator())
        for device in devices {
            let item = NSMenuItem(title: device.localizedName, action: #selector(pickWebcam(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = device.uniqueID
            item.state = RecordingSettings.webcamID == device.uniqueID ? .on : .off
            menu.addItem(item)
        }
    }

    private func buildMicrophone(_ menu: NSMenu) {
        let isGIF = RecordingSettings.format == .gif
        let devices = MicrophonePermission.devices()
        let current = isGIF ? nil : devices.first { $0.uniqueID == RecordingSettings.microphoneID }
        addTitle(menu, current?.localizedName ?? String(localized: "No Microphone"), current == nil ? "mic.slash" : "mic")
        let off = NSMenuItem(title: String(localized: "No Microphone"), action: #selector(pickMicrophone(_:)), keyEquivalent: "")
        off.target = self
        off.representedObject = ""
        off.state = current == nil ? .on : .off
        menu.addItem(off)
        menu.addItem(.separator())
        for device in devices {
            // Greyed out for a GIF: it has no sound.
            let item = NSMenuItem(title: device.localizedName, action: isGIF ? nil : #selector(pickMicrophone(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = device.uniqueID
            item.state = current?.uniqueID == device.uniqueID ? .on : .off
            menu.addItem(item)
        }
    }

    /// "Effects · 3": how many of clicks, cursor highlight and keys are on.
    private func buildEffects(_ menu: NSMenu) {
        let count = [RecordingSettings.showsClicks, RecordingSettings.highlightsCursor, RecordingSettings.showsKeys].filter { $0 }.count
        addTitle(menu, count == 0 ? String(localized: "Effects") : String(localized: "Effects \u{00B7} \(count)"), "sparkles")
        addToggle(menu, String(localized: "Show Clicks"), RecordingSettings.showsClicks, #selector(toggleClicks))
        addToggle(menu, String(localized: "Highlight the Cursor"), RecordingSettings.highlightsCursor, #selector(toggleHighlight))
        addToggle(menu, String(localized: "Show Keystrokes"), RecordingSettings.showsKeys, #selector(toggleKeys))
        addToggle(menu, String(localized: "Show the Cursor"), RecordingSettings.showsCursor, #selector(toggleCursor))
        menu.addItem(.separator())
        // Format: Video or GIF (docs/recording-tools.md, part 1).
        for format in RecordingSettings.Format.allCases {
            let item = NSMenuItem(title: format.title, action: #selector(pickFormat(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = format.rawValue
            item.state = RecordingSettings.format == format ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let rates = RecordingMath.frameRates(refreshRate: Double(NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60))
        for rate in rates {
            let item = NSMenuItem(title: String(localized: "\(rate) fps"), action: #selector(pickRate(_:)), keyEquivalent: "")
            item.target = self
            item.tag = rate
            item.state = RecordingSettings.frameRate == rate ? .on : .off
            menu.addItem(item)
        }
    }

    @objc private func toggleSystemAudioButton(_ sender: NSButton) {
        RecordingSettings.systemAudio = sender.state == .on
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
        if RecordingSettings.webcamID != nil { PermissionWindow.shared.ask(.camera) }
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
        if RecordingSettings.showsKeys {
            PermissionWindow.shared.ask(.inputMonitoring)
        }
    }

    @objc private func pickRate(_ sender: NSMenuItem) { RecordingSettings.frameRate = sender.tag }
    @objc private func toggleCursor() { RecordingSettings.showsCursor.toggle() }

    @objc private func pickMicrophone(_ sender: NSMenuItem) {
        let id = sender.representedObject as? String
        RecordingSettings.microphoneID = id?.isEmpty == false ? id : nil
        if RecordingSettings.microphoneID != nil { PermissionWindow.shared.ask(.microphone) }
    }
}

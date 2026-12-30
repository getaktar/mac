import AppKit
import KeyboardShortcuts
import SwiftUI

// The pages of the Settings sidebar that gather settings from several
// features. Destinations, Watched Folders, Sync, Integrations and About
// have their own files.

/// Settings > Screenshots.
struct ScreenshotsSettingsView: View {
    @AppStorage(CaptureTool.settingKey) private var toolID = CaptureTool.system.rawValue

    var body: some View {
        SettingsPage(title: "Screenshots", subtitle: "Which tool takes the screenshot, and what happens after.") {
            CaptureSettingsSection()

            SettingsSection(title: "More") {
                SettingsCard {
                    if CaptureTool(rawValue: toolID) == .aktar {
                        SettingsLinkRow(page: .captureOptions)
                        SettingsCardDivider()
                    }
                    SettingsLinkRow(page: .copyText)
                    SettingsCardDivider()
                    SettingsLinkRow(page: .readQRCode)
                    SettingsCardDivider()
                    SettingsLinkRow(page: .steps)
                }
            }
        }
    }
}

/// Settings > Screen Recording.
struct RecordingSettingsView: View {
    var body: some View {
        SettingsPage(title: "Screen Recording", subtitle: "Record an area, a window or the whole screen as a video or a GIF.") {
            RecordingSettingsSection()

            SettingsSection(title: "More") {
                SettingsCard {
                    SettingsLinkRow(page: .recordingVideo)
                    SettingsCardDivider()
                    SettingsLinkRow(page: .recordingGIF)
                    SettingsCardDivider()
                    SettingsLinkRow(page: .recordingEffects)
                }
            }
        }
    }
}

/// The inner pages, by name.
struct SettingsSubpageContent: View {
    let page: SettingsSubpage
    @AppStorage(TextRecognition.Format.settingKey) private var textFormat = TextRecognition.Format.plain.rawValue

    var body: some View {
        SettingsSubpageView(page: page) {
            switch page {
            case .captureOptions:
                CaptureOptionsCard()
            case .copyText:
                SettingsCard {
                    ShortcutRow(name: .copyTextFromScreen, title: "Shortcut")
                    SettingsCardDivider()
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Copy text as")
                            Text("Markdown keeps tables as tables. JSON has every piece of text with its place in the picture.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Picker("Copy text as", selection: $textFormat) {
                            Text("Plain Text").tag(TextRecognition.Format.plain.rawValue)
                            Text("Markdown").tag(TextRecognition.Format.markdown.rawValue)
                            Text("JSON").tag(TextRecognition.Format.json.rawValue)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    .padding(12)
                }
            case .readQRCode:
                SettingsCard {
                    ShortcutRow(name: .readQRCode, title: "Shortcut")
                }
            case .steps:
                SettingsCard {
                    ShortcutRow(name: .startOrFinishSteps, title: "Shortcut")
                }
            case .recordingVideo:
                RecordingVideoCard()
            case .recordingGIF:
                RecordingGIFCard()
            case .recordingEffects:
                RecordingEffectsCard()
            case .localAPI:
                LocalAPISettingsContent()
            }
        }
    }
}

/// Settings > Shortcuts: every global shortcut, by what it does.
struct ShortcutsSettingsView: View {
    var body: some View {
        SettingsPage(title: "Shortcuts", subtitle: "Click a shortcut to record a new one, or press Delete to clear it. They work even when the panel is closed.") {
            SettingsSection(title: "Uploads") {
                SettingsCard {
                    ShortcutRow(
                        name: .uploadFromClipboard,
                        title: "Paste & upload from anywhere",
                        subtitle: "Uploads what\u{2019}s on the clipboard: a file, an image, text, or the file a copied link points to. Works even when the panel is closed. Click to record, or press Delete to clear it."
                    )
                    SettingsCardDivider()
                    ShortcutRow(
                        name: .uploadClipboardAndPaste,
                        title: "Upload clipboard and paste the link",
                        subtitle: "The same, then pastes the link where you\u{2019}re typing, ready for GitHub, Slack or Linear."
                    )
                    SettingsCardDivider()
                    ShortcutRow(
                        name: .renameAndUploadFromClipboard,
                        title: "Rename and upload clipboard",
                        subtitle: "Asks for the file\u{2019}s name first, then uploads it like the shortcut above."
                    )
                    SettingsCardDivider()
                    ShortcutRow(
                        name: .undoLastUpload,
                        title: "Undo the last upload",
                        subtitle: "For 10 seconds after an upload: deletes the file and its short link, and puts back what was on the clipboard. The upload\u{2019}s notification has Undo too."
                    )
                }
            }

            SettingsSection(title: "Screenshots") {
                SettingsCard {
                    ShortcutRow(
                        name: .captureAndUpload,
                        title: "Capture and upload",
                        subtitle: "Select an area, or press Space to pick a window. The screenshot is uploaded and its link copied."
                    )
                    SettingsCardDivider()
                    ShortcutRow(
                        name: .captureUploadAndPaste,
                        title: "Capture, upload and paste the link",
                        subtitle: "The same, then pastes the link where you were typing."
                    )
                    SettingsCardDivider()
                    ShortcutRow(
                        name: .copyTextFromScreen,
                        title: "Copy text from screen",
                        subtitle: "Select an area and its text is copied, read on this Mac. Nothing is uploaded."
                    )
                    SettingsCardDivider()
                    ShortcutRow(
                        name: .readQRCode,
                        title: "Read QR code",
                        subtitle: "Select an area with a QR code in it. Aktar shows what it says, with Open Link for a web link and Copy. Nothing is uploaded."
                    )
                    SettingsCardDivider()
                    ShortcutRow(
                        name: .startOrFinishSteps,
                        title: "Start or finish steps",
                        subtitle: "Starts a step-by-step guide: every capture becomes a numbered step with a caption. Press it again to finish and upload the guide as one page."
                    )
                }
            }

            SettingsSection(title: "Screen Recording") {
                SettingsCard {
                    ShortcutRow(
                        name: .recordScreen,
                        title: "Record screen",
                        subtitle: "Pick an area, a window or the whole screen and record it as an MP4. Press it again to stop."
                    )
                }
            }
        }
    }
}

/// Settings > Uploads & Links: what is copied after an upload (the old
/// Output page) and how uploads behave.
struct UploadsSettingsView: View {
    @Environment(AppState.self) private var appState
    @AppStorage(UploadManager.showNotificationKey) private var showNotification = true
    @AppStorage("closePopoverAfterUpload") private var closePopover = true
    @AppStorage(UploadManager.reuseDuplicatesKey) private var reuseDuplicates = true
    @AppStorage(UploadManager.instantLinksKey) private var instantLinks = true
    @AppStorage(CopiedLink.shiftDefaultsKey) private var shiftCopiedLink = CopiedLink.file.rawValue
    /// docs/checks-and-extras.md, part 2.
    @AppStorage(LinkHealthMonitor.defaultsKey) private var checksLinksDaily = true

    var body: some View {
        @Bindable var manager = appState.uploadManager

        SettingsPage(title: "Uploads & Links", subtitle: "Choose what is copied after an upload.") {
            SettingsSection(title: "Copied link format") {
                SettingsCard {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Format")
                            Text("What lands on the clipboard after each upload")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("Format", selection: $manager.outputMode) {
                            Text(verbatim: "URL").tag(OutputMode.url)
                            Text(verbatim: "Markdown").tag(OutputMode.markdown)
                            Text(verbatim: "HTML").tag(OutputMode.html)
                            Text("Custom").tag(OutputMode.custom)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    .padding(12)

                    if manager.outputMode == .custom {
                        SettingsCardDivider()
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("Template", text: $manager.customTemplate)
                                .textFieldStyle(.roundedBorder)
                                .font(AktarFont.mono)
                                .labelsHidden()
                            HStack(spacing: 6) {
                                Text("Insert").font(.caption).foregroundStyle(.secondary)
                                ForEach(["{url}", "{shortUrl}", "{file}", "{name}", "{ext}"], id: \.self) { variable in
                                    Button {
                                        manager.customTemplate += variable
                                    } label: {
                                        Text(verbatim: variable).font(.system(size: 11, design: .monospaced))
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                            Text("Also {longUrl} and {filename}. With a share page, {url} is the page and {file} the file itself.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                    }

                    SettingsCardDivider()
                    Text(verbatim: preview(manager))
                        .font(AktarFont.mono)
                        .textSelection(.enabled)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                        .padding(12)

                    SettingsCardDivider()
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Holding Shift copies")
                            Text("Hold Shift while dropping, pasting or choosing files to copy this link instead of the destination\u{2019}s Link to copy, without a short link.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Picker("Holding Shift copies", selection: $shiftCopiedLink) {
                            Text("Direct File Link").tag(CopiedLink.file.rawValue)
                            Text("Page Link").tag(CopiedLink.page.rawValue)
                            Text("Nothing Different").tag(CopiedLink.best.rawValue)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    .padding(12)
                }
            }

            SettingsSection(title: "After an upload") {
                SettingsCard {
                    SettingsToggleRow(
                        title: "Copy the link right away",
                        subtitle: "Copies the link as soon as Aktar knows where the file goes, before the upload finishes, so even a large video doesn\u{2019}t keep you waiting. The link works once the upload is done. Offline, it waits and uploads when you\u{2019}re back online.",
                        isOn: $instantLinks
                    )
                    SettingsCardDivider()
                    SettingsToggleRow(
                        title: "Show notification after upload",
                        subtitle: "Notify me when an upload completes",
                        isOn: $showNotification
                    )
                    SettingsCardDivider()
                    SettingsToggleRow(
                        title: "Close popover after upload",
                        subtitle: "Automatically close after a successful upload",
                        isOn: $closePopover
                    )
                }
            }

            SettingsSection(title: "Links") {
                SettingsCard {
                    SettingsToggleRow(
                        title: "Reuse links for duplicate files",
                        subtitle: "When a file you already uploaded to the same destination comes up again, Aktar copies its existing link instead of uploading it again.",
                        isOn: $reuseDuplicates
                    )
                    SettingsCardDivider()
                    SettingsToggleRow(
                        title: "Check shared links daily",
                        subtitle: "Once a day, Aktar asks each link of the last 90 days whether it still works, and tells you when one stopped. Only the links themselves are contacted.",
                        isOn: $checksLinksDaily
                    )
                }
            }
        }
    }

    /// The format applied to an example upload.
    private func preview(_ manager: UploadManager) -> String {
        let link = URL(string: "https://cdn.example.com/2026/12/k3f9a2.png")!
        return OutputFormatter.format(
            publicURL: link,
            mode: manager.outputMode,
            filename: "launch-hero.png",
            customTemplate: manager.customTemplate,
            fileURL: nil
        )
    }
}

/// Settings > Library: how it opens, and what Aktar keeps on this Mac to
/// search and show your uploads.
struct LibrarySettingsView: View {
    /// Nil until measured.
    @State private var thumbnailUsage: Int64?
    @State private var isConfirmingThumbnailClear = false

    var body: some View {
        SettingsPage(title: "Library", subtitle: "How the Library opens, and what Aktar keeps on this Mac to search and show your uploads.") {
            SettingsSection(title: "View") {
                SettingsCard {
                    LibraryDefaultLayoutRow()
                }
            }

            TextSearchSettingsSection()

            TranscriptSettingsSection()

            SettingsSection(title: "Thumbnails") {
                SettingsCard {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Thumbnails on this Mac")
                            Group {
                                if let thumbnailUsage {
                                    Text(verbatim: ByteCountFormatter.string(fromByteCount: thumbnailUsage, countStyle: .file))
                                } else {
                                    Text(verbatim: " ")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Clear\u{2026}") { isConfirmingThumbnailClear = true }
                            .disabled(thumbnailUsage == 0)
                    }
                    .padding(12)
                }
            }
            .confirmationDialog("Clear thumbnails on this Mac?", isPresented: $isConfirmingThumbnailClear) {
                Button("Clear Thumbnails", role: .destructive) { clearThumbnails() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Thumbnails are made again when they\u{2019}re shown, which can mean downloading files up to 25 MB. Thumbnails saved in buckets aren\u{2019}t affected. To stop making them, turn Thumbnails off for a destination.")
            }
        }
        .task { thumbnailUsage = await ThumbnailStore.diskUsage() }
    }

    private func clearThumbnails() {
        ThumbnailStore.shared.removeAll()
        RemoteThumbnailLoader.shared.removeAll()
        BackendPreview.removeAll()
        Task { thumbnailUsage = await ThumbnailStore.diskUsage() }
    }
}

/// Settings > Privacy & Security: what Aktar checks, and the macOS
/// permissions it uses.
struct PrivacySettingsView: View {
    /// Refreshed when Aktar comes back to the front (after System Settings).
    @State private var canRecordScreen = ScreenCapture.hasPermission
    @State private var canPaste = PasteService.hasPermission

    var body: some View {
        SettingsPage(title: "Privacy & Security", subtitle: "What Aktar checks before and after an upload, and what it may use on this Mac.") {
            SensitiveCheckSection()

            SettingsSection(title: "Permissions") {
                SettingsCard {
                    PermissionRow(
                        title: String(localized: "Screen Recording"),
                        subtitle: "For Capture, with Aktar\u{2019}s own overlay or macOS\u{2019}s screenshot tool.",
                        isAllowed: canRecordScreen
                    ) {
                        if !CGRequestScreenCaptureAccess() { SystemSettingsLink.open(.screenRecording) }
                        canRecordScreen = ScreenCapture.hasPermission
                    }
                    SettingsCardDivider()
                    PermissionRow(
                        title: PasteService.permissionPaneName,
                        subtitle: "For pasting links where you\u{2019}re typing: Aktar presses \u{2318}V for you.",
                        isAllowed: canPaste
                    ) {
                        if !CGRequestPostEventAccess() { SystemSettingsLink.open(.accessibility) }
                        canPaste = PasteService.hasPermission
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                canRecordScreen = ScreenCapture.hasPermission
                canPaste = PasteService.hasPermission
            }

            RequestsSettingsSection()
        }
    }
}

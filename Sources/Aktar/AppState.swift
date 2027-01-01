import AppKit
import KeyboardShortcuts
import Observation
import SwiftData

@MainActor
@Observable
final class AppState {
    /// First, before the history store below exists: whether this is a new
    /// install decides the default capture tool (docs/capture-editor.md).
    @ObservationIgnored private let settledCaptureTool: CaptureTool? = AppState.settleCaptureTool()
    let destinationStore = DestinationStore()
    let repository = UploadRepository()
    let uploadManager: UploadManager
    let watchService: WatchService
    /// File requests (docs/share-pages.md, part 4).
    let fileRequests: FileRequestService
    /// The text in images index (docs/library.md, part 5).
    let textIndex: TextIndexQueue
    /// Local transcripts and captions (docs/local-transcripts.md).
    let transcripts: TranscriptQueue
    /// History sync (docs/history-sync.md).
    let sync: SyncService
    /// Link health (docs/checks-and-extras.md, part 2).
    let linkHealth: LinkHealthMonitor
    /// Finder badges and menu (docs/checks-and-extras.md, part 5).
    let finderIndex: FinderIndexWriter
    /// Widgets (docs/checks-and-extras.md, part 6).
    let widgets: WidgetSnapshotWriter
    let updater = AppUpdater()
    /// The Settings tab to show next, by `SettingsTab` raw value; Settings
    /// switches to it and clears it.
    var requestedSettingsTab: String?
    /// What the onboarding window opens with when the panel asks for it:
    /// the import from another device, or the step-by-step bucket setup.
    /// The window clears it.
    var requestedOnboardingStart: OnboardingStart?
    /// A link from aktar://import for Settings > Destinations to open the
    /// import with; it clears it.
    var pendingImportLink: String?

    init() {
        // Before anything could be uploading from them.
        TempFiles.purgeAtLaunch()
        uploadManager = UploadManager(destinationStore: destinationStore, repository: repository)
        watchService = WatchService(uploadManager: uploadManager, destinationStore: destinationStore)
        fileRequests = FileRequestService(uploadManager: uploadManager, destinationStore: destinationStore)
        textIndex = TextIndexQueue(repository: repository, destinationStore: destinationStore)
        uploadManager.textIndex = textIndex
        transcripts = TranscriptQueue(repository: repository, destinationStore: destinationStore, textIndex: textIndex)
        transcripts.uploadManager = uploadManager
        uploadManager.transcripts = transcripts
        let textIndex = textIndex
        let transcripts = transcripts
        let finderIndex = FinderIndexWriter(repository: repository, uploadManager: uploadManager, destinations: destinationStore, watchService: watchService)
        self.finderIndex = finderIndex
        repository.onRecordRemoved = { id in
            textIndex.recordRemoved(id)
            transcripts.recordRemoved(id)
            finderIndex.removed(id)
        }
        repository.onRecorded = { record, url in finderIndex.recorded(record, fileURL: url) }
        sync = SyncService(repository: repository, destinationStore: destinationStore)
        // Records whose destination is here under another id (matched by
        // fingerprint) resolve to it; see DestinationStore.destination(for:).
        let sync = sync
        destinationStore.resolveElsewhere = { id, destinations, defaultID in
            sync.resolve(id, destinations: destinations, defaultID: defaultID)
        }
        // Tombstones older than 180 days, unless history sync is on.
        repository.library.purgeTombstones()
        textIndex.start()
        transcripts.start()
        linkHealth = LinkHealthMonitor(repository: repository, destinations: destinationStore)
        // A file uploaded again fixes its link; the next check has the last word.
        let linkHealth = linkHealth
        repository.onReplaced = { linkHealth.forget($0) }
        linkHealth.start()
        finderIndex.start()
        widgets = WidgetSnapshotWriter(repository: repository, destinations: destinationStore)
        widgets.start()
        NotificationService.requestAuthorizationIfNeeded()
        KeyboardShortcuts.onKeyDown(for: .uploadFromClipboard) { [weak self] in
            Task { @MainActor in self?.uploadFromClipboard() }
        }
        KeyboardShortcuts.onKeyDown(for: .renameAndUploadFromClipboard) { [weak self] in
            Task { @MainActor in self?.uploadFromClipboard(rename: true) }
        }
        KeyboardShortcuts.onKeyDown(for: .uploadClipboardAndPaste) { [weak self] in
            Task { @MainActor in self?.uploadFromClipboard(paste: true) }
        }
        KeyboardShortcuts.onKeyDown(for: .captureAndUpload) { [weak self] in
            Task { @MainActor in self?.capture(paste: false) }
        }
        KeyboardShortcuts.onKeyDown(for: .captureUploadAndPaste) { [weak self] in
            Task { @MainActor in self?.capture(paste: true) }
        }
        KeyboardShortcuts.onKeyDown(for: .recordScreen) { [weak self] in
            Task { @MainActor in self?.recordScreen() }
        }
        KeyboardShortcuts.onKeyDown(for: .readQRCode) {
            Task { @MainActor in await QRCodeReader.readFromScreen() }
        }
        KeyboardShortcuts.onKeyDown(for: .copyTextFromScreen) {
            Task { @MainActor in await ScreenTextReader.copyTextFromScreen() }
        }
        StepSession.shared.appState = self
        KeyboardShortcuts.onKeyDown(for: .startOrFinishSteps) {
            Task { @MainActor in StepSession.shared.toggle() }
        }
        KeyboardShortcuts.onKeyDown(for: .undoLastUpload) { [weak self] in
            Task { @MainActor in
                if self?.uploadManager.undoLatest() != true { NSSound.beep() }
            }
        }
        startExpirySweep()
        startTrashSweep()
        // 10 s after launch, every 15 minutes, after changes, on wake.
        sync.start()
        fileRequests.start()
        RemoteThumbnailLoader.shared.repository = repository
        destinationStore.onUpdate = { [weak self] old, new in
            self?.destinationUpdated(from: old, to: new)
        }
        destinationStore.onListChange = { [weak self] in self?.registerDestinationShortcuts() }
        // SFTP trust on first use: a key seen by a destination that had
        // none is saved with it, so a later change is noticed.
        let store = destinationStore
        SFTPBackend.hostKeyLearned = { id, endpoint, hostKey in
            Task { @MainActor in
                guard var destination = store.destinations.first(where: { $0.id == id }), destination.kind == .sftp || destination.kind == .scp,
                      destination.sshHostKey == nil, destination.endpoint == endpoint else { return }
                destination.sshHostKey = hostKey
                store.update(destination)
            }
        }
        // A folder destination's bookmark made again when it went stale.
        LocalFolderBackend.onStaleBookmark = { id, bookmark in
            Task { @MainActor in
                guard var destination = store.destinations.first(where: { $0.id == id }), destination.kind == .local else { return }
                destination.folderBookmark = bookmark
                store.update(destination)
            }
        }
        registerDestinationShortcuts()
        // The captures folder: Recent Captures and "Keep captures for".
        CaptureCenter.shared.start(appState: self)
        Self.current = self
        let destinations = destinationStore.destinations
        Task.detached(priority: .utility) {
            await MultipartUploader.cleanUp(destinations: destinations)
        }
    }

    /// Thumbnails turned off: the ones made for this destination go, here
    /// and in the bucket view's cache. Pointed at another bucket: what was
    /// made from the old one's files no longer applies. (Thumbnails saved
    /// in the bucket are left there; Settings asks about those.)
    private func destinationUpdated(from old: DestinationConfig, to new: DestinationConfig) {
        if new.thumbnailMode == .off, old.thumbnailMode != .off {
            repository.removeThumbnails(destinationID: new.id)
        }
        if new.thumbnailMode == .off || !DestinationTransfer.uploadsToSamePlace(new, as: old) || old.thumbnailMode != new.thumbnailMode
            || old.bucketThumbnailPrefix != new.bucketThumbnailPrefix {
            RemoteThumbnailLoader.shared.forget(destinationID: new.id)
        }
    }

    /// "Capture with": Aktar for a new install, macOS's tool for one that
    /// was there before Aktar had its own (its history store exists, made
    /// at the first launch of every earlier version). A choice already made
    /// stays.
    private static func settleCaptureTool() -> CaptureTool? {
        let store = ModelConfiguration(schema: UploadRepository.schema).url
        return CaptureTool.settleDefault(isExistingInstall: FileManager.default.fileExists(atPath: store.path))
    }

    /// The one running app's state, for Shortcuts actions, which macOS runs
    /// in the app without going through its windows.
    nonisolated(unsafe) static weak var current: AppState?

    /// Destinations whose shortcut has its handler. A handler is added once
    /// per destination; a removed destination's shortcut is cleared, so it
    /// never fires again.
    @ObservationIgnored private var shortcutDestinations: Set<UUID> = []

    private func registerDestinationShortcuts() {
        for destination in destinationStore.destinations where !shortcutDestinations.contains(destination.id) {
            shortcutDestinations.insert(destination.id)
            let id = destination.id
            KeyboardShortcuts.onKeyDown(for: .uploadToDestination(id)) { [weak self] in
                Task { @MainActor in self?.uploadFromClipboard(toDestinationID: id) }
            }
        }
    }

    /// A destination's shortcut: the clipboard goes there, never rerouted.
    func uploadFromClipboard(toDestinationID id: UUID) {
        guard let destination = destinationStore.destinations.first(where: { $0.id == id }),
              let input = ClipboardService.readInput() else { return }
        uploadManager.upload([input], to: destination)
    }

    /// Checks for expired uploads at launch and then hourly.
    private func startExpirySweep() {
        Task { [weak self] in
            while let manager = self?.uploadManager {
                await manager.deleteExpired()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    /// The trash (docs/trash.md): at launch the rule is set up where it
    /// isn't known to be there, then the app empties the trash itself for
    /// destinations without one, at launch and once a day.
    private func startTrashSweep() {
        Task { [weak self] in
            if let manager = self?.uploadManager, let store = self?.destinationStore {
                for destination in store.destinations where destination.usesTrash && !TrashRuleStore.shared.isActive(destination.id) {
                    await manager.setUpTrashRule(for: destination)
                }
            }
            while let manager = self?.uploadManager {
                await manager.sweepTrash()
                try? await Task.sleep(for: .seconds(86_400))
            }
        }
    }

    /// Removes a destination; its open file requests close first, while its
    /// keys are still there to empty them.
    func removeDestination(_ destination: DestinationConfig) {
        fileRequests.closeRequests(of: destination)
        // Its galleries are forgotten (docs/library.md, 3.4).
        repository.library.forgetGalleries(destinationID: destination.id)
        destinationStore.remove(destination)
    }

    /// Opens Settings on the tab with this raw value ("watchedFolders").
    func openSettings(tab: String) {
        requestedSettingsTab = tab
        NotificationCenter.default.post(name: .aktarOpenWindow, object: "settings")
    }

    /// "Watch Folder with Aktar" and the like: Settings opens on Watched
    /// Folders and asks to confirm `url` there (the folder picker grants
    /// lasting access, which the Finder service can't).
    func watchFolder(_ url: URL) {
        watchService.pendingAddURL = url
        openSettings(tab: "watchedFolders")
    }

    /// aktar://import: Settings opens the import with `link` filled in.
    /// Only the transfer code and pressing Import there add anything.
    func importDestination(link: String) {
        pendingImportLink = link
        openSettings(tab: SettingsTab.destinations.rawValue)
    }

    /// `rename` asks for the file's name first; see `RenamePrompt`.
    /// `paste` pastes the link into the app in front once it's copied
    /// (Upload and Paste); without the Accessibility permission it's only
    /// copied.
    /// `copied` overrides which link is copied (Shift held, see `CopiedLink`).
    func uploadFromClipboard(rename: Bool = false, paste: Bool = false, copied: CopiedLink? = nil) {
        // Before anything else can come to the front.
        let target = paste ? PasteRequest.frontmost() : nil
        guard let input = ClipboardService.readInput() else {
            if paste { NSSound.beep() }
            return
        }
        var inputs = rename ? RenamePrompt.rename([input]) : [input]
        if let copied { inputs = inputs.map { var input = $0; input.copiedLink = copied; return input } }
        guard !inputs.isEmpty else {
            TempFiles.removeIfOwned(input.fileURL)
            return
        }
        let canPaste = paste && PasteService.ensurePermission()
        uploadManager.upload(inputs, paste: canPaste ? target : nil)
    }

    /// Record Screen: Aktar's overlay in record mode, whatever "Capture
    /// with" says (the other tools don't record); stops a recording that
    /// runs.
    func recordScreen() {
        AktarCapture.start(paste: nil, appState: self, intent: .recording)
    }

    /// Capture: the screenshot tool picked in Settings (macOS's own by
    /// default) takes an area or a window, and it's uploaded like a pasted
    /// image ("Use for" decides where). With `paste`, the link is then
    /// pasted into the app that was in front.
    func capture(paste: Bool) {
        let target = paste ? PasteRequest.frontmost(for: ScreenCapture.toolTimeout) : nil
        if CaptureTool.current == .aktar {
            AktarCapture.start(paste: target, appState: self)
            return
        }
        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
        Task {
            guard let result = await ScreenCapture.capture() else { return }
            // Counted from the end of the capture, which takes its time.
            let request = target.map { PasteRequest(processID: $0.processID, deadline: Date.now.addingTimeInterval(30)) }
            let canPaste = paste && PasteService.ensurePermission()
            uploadManager.upload([result.input], paste: canPaste ? request : nil, clipboardBefore: result.clipboardBefore)
        }
    }
}

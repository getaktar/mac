import AppKit
import FinderSync

/// Aktar's Finder Sync extension (docs/checks-and-extras.md, part 5):
/// badges on uploaded files and on files being uploaded, and a right-click
/// menu. It reads what the app wrote to the App Group (`FinderIndex`);
/// a temporary link and Show in Aktar are asked of the app
/// (`FinderRequest`), Upload with Aktar is the app's service.
final class FinderSync: FIFinderSync {
    private static let uploadedBadge = "uploaded"
    private static let pendingBadge = "pending"

    /// Read by Finder's calls on any thread, written on the main one.
    private let lock = NSLock()
    private var storedIndex: [String: FinderIndex.Entry] = [:]
    private var index: [String: FinderIndex.Entry] {
        get { lock.withLock { storedIndex } }
        set { lock.withLock { storedIndex = newValue } }
    }

    override init() {
        super.init()
        let controller = FIFinderSyncController.default()
        controller.setBadgeImage(Self.badge("checkmark.circle.fill", color: .systemGreen), label: "Uploaded", forBadgeIdentifier: Self.uploadedBadge)
        controller.setBadgeImage(Self.badge("clock.fill", color: .systemOrange), label: "Uploading", forBadgeIdentifier: Self.pendingBadge)
        reload()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(indexChanged), name: FinderRequest.indexChanged, object: nil)
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    @objc private func indexChanged(_ notification: Notification) {
        // Delivered on the main run loop, where the observer was added.
        reload()
    }

    private static func badge(_ symbol: String, color: NSColor) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: 64, weight: .regular).applying(.init(paletteColors: [.white, color]))
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) ?? NSImage()
    }

    /// Reads the index and tells Finder which folders to watch; Finder
    /// then asks for the badges of the files it shows.
    private func reload() {
        let read = FinderIndex.read()
        let previous = index
        index = read?.byPath ?? [:]
        let folders = Set((read?.folders ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) })
        FIFinderSyncController.default().directoryURLs = folders
        // Files whose state changed get their badge again.
        let changed = Set(previous.keys).union(index.keys).filter { previous[$0]?.state != index[$0]?.state }
        for path in changed {
            setBadge(for: URL(fileURLWithPath: path))
        }
    }

    private func setBadge(for url: URL) {
        let identifier: String = switch index[url.path]?.state {
        case .uploaded: Self.uploadedBadge
        case .pending: Self.pendingBadge
        case nil: ""
        }
        FIFinderSyncController.default().setBadgeIdentifier(identifier, for: url)
    }

    override func requestBadgeIdentifier(for url: URL) {
        setBadge(for: url)
    }

    // MARK: - Menu

    private var selection: [URL] {
        FIFinderSyncController.default().selectedItemURLs() ?? []
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForItems else { return nil }
        let menu = NSMenu(title: "")
        let items = selection
        if items.count == 1, let url = items.first, let entry = index[url.path], entry.state == .uploaded {
            if entry.link != nil {
                menu.addItem(item(String(localized: "Copy Link"), #selector(copyLink(_:))))
            }
            if entry.temporaryLinks != false, entry.id != nil {
                let temporary = NSMenuItem(title: String(localized: "Copy Temporary Link"), action: nil, keyEquivalent: "")
                let submenu = NSMenu(title: "")
                for (title, seconds) in [(String(localized: "Valid for 1 Hour"), 3600), (String(localized: "Valid for 1 Day"), 86_400), (String(localized: "Valid for 7 Days"), 604_800)] {
                    let option = item(title, #selector(copyTemporaryLink(_:)))
                    option.tag = seconds
                    submenu.addItem(option)
                }
                temporary.submenu = submenu
                menu.addItem(temporary)
            }
            if entry.shortLink != nil {
                menu.addItem(item(String(localized: "Copy Short Link"), #selector(copyShortLink(_:))))
            }
            if entry.id != nil {
                menu.addItem(item(String(localized: "Show in Aktar"), #selector(showInAktar(_:))))
            }
        } else if !items.isEmpty {
            menu.addItem(item(String(localized: "Upload with Aktar"), #selector(upload(_:))))
        }
        return menu.items.isEmpty ? nil : menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private var selectedEntry: FinderIndex.Entry? {
        guard let url = selection.first else { return nil }
        return index[url.path]
    }

    private func copy(_ string: String?) {
        guard let string else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    @objc private func copyLink(_ sender: NSMenuItem) {
        copy(selectedEntry?.link)
    }

    @objc private func copyShortLink(_ sender: NSMenuItem) {
        copy(selectedEntry?.shortLink)
    }

    @objc private func copyTemporaryLink(_ sender: NSMenuItem) {
        guard let id = selectedEntry?.id.flatMap(UUID.init(uuidString:)) else { return }
        post(FinderRequest(action: .copyTemporaryLink, id: id, seconds: Int64(sender.tag)))
    }

    @objc private func showInAktar(_ sender: NSMenuItem) {
        guard let id = selectedEntry?.id.flatMap(UUID.init(uuidString:)) else { return }
        post(FinderRequest(action: .show, id: id))
    }

    private func post(_ request: FinderRequest) {
        DistributedNotificationCenter.default().postNotificationName(FinderRequest.notification, object: request.string, userInfo: nil, deliverImmediately: true)
    }

    /// The app's "Upload with Aktar" service, with the selection on its
    /// pasteboard (which also gives the app access to the files).
    @objc private func upload(_ sender: NSMenuItem) {
        let urls = selection
        guard !urls.isEmpty else { return }
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.getaktar.mac.finder-sync"))
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        if !NSPerformService("Upload with Aktar", pasteboard) {
            NSSound.beep()
        }
    }
}

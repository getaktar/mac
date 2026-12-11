import AppKit
import Foundation
import SwiftData
import WidgetKit

/// Writes what the widgets show (docs/checks-and-extras.md, part 6) to the
/// App Group whenever history changes, and answers the Quick upload
/// widget's links.
@MainActor
final class WidgetSnapshotWriter {
    private let repository: UploadRepository
    private let destinations: DestinationStore
    private var pending: Task<Void, Never>?
    private var lastWritten: Data?
    private var observer: NSObjectProtocol?
    /// The Quick upload widget's links carry it. Kept in the snapshot, so
    /// a widget's link still works when it launches the app.
    let token: String = {
        if let kept = WidgetSnapshot.read()?.token, kept.count == 32, kept.allSatisfy(\.isHexDigit) { return kept }
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }()

    init(repository: UploadRepository, destinations: DestinationStore) {
        self.repository = repository
        self.destinations = destinations
    }

    func start() {
        observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: repository.modelContext, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleWrite() }
        }
        scheduleWrite()
    }

    func scheduleWrite() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.write()
        }
    }

    /// The month's uploads per destination, with Statistics' estimate of
    /// what is stored now.
    static func storage(_ records: [UploadRecord], destinations: [DestinationConfig], now: Date = .now, calendar: Calendar = .current) -> [WidgetSnapshot.Storage] {
        let start = calendar.dateInterval(of: .month, for: now)?.start ?? now
        var month: [UUID: (files: Int, bytes: Int64)] = [:]
        var stored: [UUID: Int64] = [:]
        for record in records where record.remoteDeletedAt == nil && record.trashedAt == nil {
            if record.expiresAt.map({ $0 > now }) ?? true {
                stored[record.destinationID, default: 0] += Int64(record.byteSize)
            }
            if record.createdAt >= start {
                month[record.destinationID, default: (0, 0)].files += 1
                month[record.destinationID, default: (0, 0)].bytes += Int64(record.byteSize)
            }
        }
        var inputs: [CostEstimator.Input] = []
        let overrides = PriceOverride.all()
        var currencies: [UUID: String] = [:]
        for destination in destinations where month[destination.id] != nil {
            let override = overrides[destination.id.uuidString]
            guard let price = override?.price ?? CostEstimator.listPrice(preset: destination.preset, s3Provider: destination.s3Provider) else { continue }
            currencies[destination.id] = price.currency
            // One account per destination here: the key isn't read from the
            // Keychain for a widget.
            inputs.append(CostEstimator.Input(destinationID: destination.id, accountKey: destination.id.uuidString,
                                              storedBytes: stored[destination.id] ?? 0, price: price, isOverride: override != nil))
        }
        let costs = CostEstimator.estimate(inputs)
        return destinations.compactMap { destination in
            guard let totals = month[destination.id] else { return nil }
            let cost = costs[destination.id].flatMap { amount in currencies[destination.id].map { CostEstimator.format(amount, currency: $0) } }
            return WidgetSnapshot.Storage(id: destination.id.uuidString, name: destination.name, files: totals.files, bytes: totals.bytes, cost: cost)
        }
        .sorted { $0.bytes > $1.bytes }
    }

    private func write() {
        guard let container = AktarAppGroup.container, let url = WidgetSnapshot.url else { return }
        var descriptor = FetchDescriptor<UploadRecord>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        descriptor.predicate = #Predicate { $0.remoteDeletedAt == nil && $0.trashedAt == nil }
        let records = (try? repository.modelContext.fetch(descriptor)) ?? []
        let thumbnails = container.appendingPathComponent(WidgetSnapshot.thumbnailFolder, isDirectory: true)
        try? FileManager.default.createDirectory(at: thumbnails, withIntermediateDirectories: true)
        var recent: [WidgetSnapshot.Upload] = []
        var keep = Set<String>()
        for record in records.prefix(WidgetSnapshot.maxRecent) {
            let name = record.id.uuidString + ".png"
            let file = thumbnails.appendingPathComponent(name)
            var thumbnail: String?
            if FileManager.default.fileExists(atPath: file.path) {
                thumbnail = name
            } else if let image = ThumbnailStore.shared.image(for: record.id), let png = Self.png(image) {
                if (try? png.write(to: file, options: .atomic)) != nil { thumbnail = name }
            }
            if thumbnail != nil { keep.insert(name) }
            recent.append(WidgetSnapshot.Upload(id: record.id.uuidString, name: record.localFilename,
                                                link: record.shareURL?.absoluteString ?? record.publicURLString,
                                                date: record.createdAt, destination: record.destinationName, thumbnail: thumbnail))
        }
        // Thumbnails of uploads no longer shown.
        for old in (try? FileManager.default.contentsOfDirectory(atPath: thumbnails.path)) ?? [] where !keep.contains(old) {
            try? FileManager.default.removeItem(at: thumbnails.appendingPathComponent(old))
        }
        let snapshot = WidgetSnapshot(updatedAt: .now, recent: recent, storage: Self.storage(records, destinations: destinations.destinations), token: token)
        var comparable = snapshot
        comparable.updatedAt = .distantPast
        let check = comparable.data()
        guard check != lastWritten, let data = snapshot.data() else { return }
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        lastWritten = check
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// 128 px, the longer side.
    private static func png(_ image: NSImage) -> Data? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let side = CGFloat(WidgetSnapshot.thumbnailPixels)
        let scale = min(side / CGFloat(cgImage.width), side / CGFloat(cgImage.height), 1)
        let width = max(Int(CGFloat(cgImage.width) * scale), 1), height = max(Int(CGFloat(cgImage.height) * scale), 1)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let small = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: small).representation(using: .png, properties: [:])
    }

    // MARK: - Links from the widgets

    /// `aktar://widget/<action>?token=` and `aktar://widget/show?id=`.
    func handle(_ url: URL, appState: AppState) {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let query = Dictionary((components?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        let action = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if action == "show" {
            // Opening the Library is harmless whoever asks.
            if let id = query["id"].flatMap(UUID.init(uuidString:)) { LibraryNavigator.show(id) }
            return
        }
        // Uploading or recording only with the token a web page can't know.
        guard let given = query["token"], given == token, let action = WidgetSnapshot.Action(rawValue: action) else { return }
        switch action {
        case .paste: appState.uploadFromClipboard()
        case .capture: appState.capture(paste: false)
        case .record: appState.recordScreen()
        }
    }
}

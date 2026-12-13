import AppKit
import SwiftUI

// Long private links (docs/aktar-edge.md, E3): the date prompt and the
// Edge items of Copy Temporary Link.

/// "Until a Date…": a day from tomorrow to 2100-12-31; the link ends at
/// 23:59:59 that day.
@MainActor
enum EdgeDatePrompt {
    static func ask() -> Date? {
        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
        NSApp.activate(ignoringOtherApps: true)
        let range = EdgeLongLinks.dateRange()
        let alert = NSAlert()
        alert.messageText = String(localized: "Until a Date")
        alert.informativeText = String(localized: "The link works until the end of this day.")
        alert.addButton(withTitle: String(localized: "Copy Link"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = .yearMonthDay
        picker.minDate = range.lowerBound
        picker.maxDate = range.upperBound
        picker.dateValue = Calendar.current.date(byAdding: .month, value: 1, to: range.lowerBound) ?? range.lowerBound
        picker.sizeToFit()
        alert.accessoryView = picker
        alert.layout()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return min(max(picker.dateValue, range.lowerBound), range.upperBound)
    }
}

extension EdgeLinkActions {
    /// Copy Temporary Link > Valid for 30 Days / 1 Year / Until a Date… with Edge.
    static func copyLongLink(for record: UploadRecord, expires: Int, appState: AppState) {
        do {
            let entry = try appState.uploadManager.longLink(for: record, expires: expires)
            ClipboardService.copy(entry.url)
        } catch {
            show(error)
        }
    }
}

/// The Edge items of Copy Temporary Link, on a destination with Edge. Not
/// in Show QR Code: every long link is listed under its record to close.
struct RecordLongLinkMenuItems: View {
    let record: UploadRecord
    @Environment(AppState.self) private var appState

    var body: some View {
        if EdgeLinkActions.canMakeLinks(for: record, appState: appState) {
            Divider()
            ForEach(LinkChoice.edgeDays, id: \.self) { days in
                Button(EdgeLinkLabels.menuTitle(days: days)) {
                    EdgeLinkActions.copyLongLink(for: record, expires: EdgeLongLinks.expiry(days: days), appState: appState)
                }
            }
            Button("Until a Date\u{2026}") {
                guard let day = EdgeDatePrompt.ask() else { return }
                EdgeLinkActions.copyLongLink(for: record, expires: EdgeLongLinks.expiry(endOf: day), appState: appState)
            }
        }
    }
}

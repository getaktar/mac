// Accessibility helper for scripts/measure-memory.sh, compiled and run on the
// test Mac. Needs Accessibility for the process that runs it (over SSH:
// /usr/libexec/sshd-keygen-wrapper).
//
//   mem-ax status BUNDLE_ID    presses the app's menu bar item (opens or
//                              closes the menu bar panel)
//   mem-ax windows BUNDLE_ID   lists the app's windows (accessibility, and
//                              the window server's on-screen list)
//   mem-ax close BUNDLE_ID     presses the close button of every window
//                              that has one
import AppKit
import ApplicationServices

let args = CommandLine.arguments
guard args.count == 3 else {
    print("usage: mem-ax status|windows|close BUNDLE_ID")
    exit(2)
}
guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: args[2]).first else {
    print("not running")
    exit(1)
}
let ax = AXUIElementCreateApplication(app.processIdentifier)

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, name as CFString, &value)
    return value
}

func windows() -> [AXUIElement] {
    (attribute(ax, kAXWindowsAttribute) as? [AXUIElement]) ?? []
}

switch args[1] {
case "status":
    guard let bar = attribute(ax, "AXExtrasMenuBar"),
          let item = (attribute(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement])?.first else {
        print("no menu bar item")
        exit(1)
    }
    let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
    print(result == .success ? "pressed" : "press failed \(result.rawValue)")
case "windows":
    // Counts the accessibility elements under an element (to tell a window
    // with its content from an empty one).
    func count(_ element: AXUIElement, depth: Int) -> Int {
        guard depth < 12, let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] else { return 0 }
        return children.count + children.reduce(0) { $0 + count($1, depth: depth + 1) }
    }
    for window in windows() {
        print("ax:", (attribute(window, kAXTitleAttribute) as? String) ?? "(untitled)", "elements", count(window, depth: 0))
    }
    // What the window server has on screen for the app (no pixels read).
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
    for info in list where (info[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier {
        let bounds = info[kCGWindowBounds as String] as? [String: Any] ?? [:]
        print("on screen:", info[kCGWindowName as String] as? String ?? "(no name)", "layer", info[kCGWindowLayer as String] ?? "?",
              "size", bounds["Width"] ?? "?", "x", bounds["Height"] ?? "?")
    }
case "close":
    var closed = 0
    for window in windows() {
        guard let button = attribute(window, kAXCloseButtonAttribute) else { continue }
        if AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString) == .success { closed += 1 }
    }
    print("closed \(closed)")
default:
    print("unknown command")
    exit(2)
}

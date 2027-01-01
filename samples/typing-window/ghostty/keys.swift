// keys TITLE CODE|wSECONDS...
// Types key codes, but only while the focused window has TITLE in its title. Stops
// at the first key for which it has not, so that nothing reaches another window.
import Cocoa

func focusedTitle() -> String {
    guard let app = NSWorkspace.shared.frontmostApplication else { return "" }
    let element = AXUIElementCreateApplication(app.processIdentifier)
    var window: AnyObject?, title: AnyObject?
    guard AXUIElementCopyAttributeValue(element, "AXFocusedWindow" as CFString, &window) == .success, let window else { return "" }
    AXUIElementCopyAttributeValue(window as! AXUIElement, "AXTitle" as CFString, &title)
    return title as? String ?? ""
}

let arguments = CommandLine.arguments
guard arguments.count > 2 else { print("usage: keys TITLE CODE|wSECONDS..."); exit(2) }
for step in arguments.dropFirst(2) {
    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    if step.hasPrefix("w"), let seconds = Double(step.dropFirst()) {
        usleep(UInt32(seconds * 1e6))
        continue
    }
    guard let code = CGKeyCode(step) else { print("not a key code:", step); exit(2) }
    guard focusedTitle().contains(arguments[1]) else { print("stopped: another window has the focus"); exit(3) }
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
        event.flags = []
        event.post(tap: .cghidEventTap)
        usleep(35000)
    }
    usleep(40000)
}
print("typed")

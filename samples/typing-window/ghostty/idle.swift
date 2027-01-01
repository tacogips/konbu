// idle MAXWAIT: returns when nobody has touched keyboard or mouse for 5 seconds.
import Cocoa

let end = Date().addingTimeInterval(CommandLine.arguments.count > 1 ? Double(CommandLine.arguments[1]) ?? 60 : 60)
while CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) < 5 {
    if Date() > end { print("user busy"); exit(4) }
    usleep(300000)
}

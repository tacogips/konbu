// source [ID]: selects an input source if one is named, and prints the current one.
import Carbon
import Foundation

func name(_ s: TISInputSource) -> String {
    Unmanaged<CFString>.fromOpaque(TISGetInputSourceProperty(s, kTISPropertyInputSourceID)!).takeUnretainedValue() as String
}
if CommandLine.arguments.count > 1 {
    let wanted = CommandLine.arguments[1]
    let all = TISCreateInputSourceList(nil, false).takeRetainedValue() as! [TISInputSource]
    guard let s = all.first(where: { name($0) == wanted }), TISSelectInputSource(s) == noErr else {
        print("cannot select", wanted)
        exit(1)
    }
    RunLoop.current.run(until: Date().addingTimeInterval(1))
}
print("current", name(TISCopyCurrentKeyboardInputSource().takeRetainedValue()))

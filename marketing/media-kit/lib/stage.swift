// Window helper for the Air shoot (no Accessibility permission needed).
//   stage screen · stage locked · stage activate <pid> · stage hide-others <keep pid...> (prints hidden pids) · stage unhide <pid...>
//   stage bounds <pid> (largest window: x y w h scale) · stage winid <pid> (bar overlay, else largest)
import AppKit
import CoreGraphics

let args = Array(CommandLine.arguments.dropFirst())
func windows(_ pid: Int) -> [[String: Any]] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.filter { ($0[kCGWindowOwnerPID as String] as? Int) == pid }
}
func rect(_ w: [String: Any]) -> [Double] {
    let r = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
    return [r["X"] ?? 0, r["Y"] ?? 0, r["Width"] ?? 0, r["Height"] ?? 0]
}
func largest(_ pid: Int) -> [String: Any]? {
    windows(pid).filter { ($0[kCGWindowLayer as String] as? Int) == 0 }.max { rect($0)[2] * rect($0)[3] < rect($1)[2] * rect($1)[3] }
}
switch args.first {
case "screen":  // main screen visible frame, top-left origin: x y w h
    let s = NSScreen.main!, f = s.visibleFrame
    print(Int(f.minX), Int(s.frame.height - f.maxY), Int(f.width), Int(f.height))
case "locked":  // exit 0 when the screen is locked or no GUI session
    let d = CGSessionCopyCurrentDictionary() as? [String: Any]
    exit(d == nil || (d?["CGSSessionScreenIsLocked"] as? Bool ?? false) ? 0 : 1)
case "activate":
    NSRunningApplication(processIdentifier: pid_t(args[1])!)?.activate(options: [.activateAllWindows])
case "hide-others":
    let keep = Set(args.dropFirst().compactMap { pid_t($0) })
    for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular
        && !keep.contains(app.processIdentifier) && !app.isHidden && app.bundleIdentifier != "com.apple.finder" {
        if app.hide() { print(app.processIdentifier) }
    }
case "unhide":
    for p in args.dropFirst() { NSRunningApplication(processIdentifier: pid_t(p)!)?.unhide() }
case "bounds":
    guard let w = largest(Int(args[1])!) else { exit(1) }
    let r = rect(w)
    print(Int(r[0]), Int(r[1]), Int(r[2]), Int(r[3]), Int(NSScreen.main?.backingScaleFactor ?? 2))
case "winid":
    let mine = windows(Int(args[1])!)
    let overlay = mine.first { ($0[kCGWindowLayer as String] as? Int) == 25 }
    guard let w = overlay ?? largest(Int(args[1])!), let id = w[kCGWindowNumber as String] as? Int else { exit(1) }
    print(id)
default:
    FileHandle.standardError.write("unknown command\n".data(using: .utf8)!); exit(2)
}
// hide()/activate() are delivered asynchronously; give them a beat before the process exits.
RunLoop.current.run(until: Date().addingTimeInterval(0.3))

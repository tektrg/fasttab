import AppKit
import IndieCommandBar

/// The display AgentBar's windows appear on: the one the mouse is on (the main
/// display when it is on none). Shared by the panel and the corner tab so they
/// always land on the same screen.
enum SummonScreen {
    @MainActor
    static func visibleFrame(fallback: CGRect) -> CGRect {
        screen()?.visibleFrame ?? fallback
    }

    @MainActor
    static func screen() -> NSScreen? {
        NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.main
    }

    /// The key the panel's dragged size is remembered under for `screen` (`AgentPanelResize.displayKey`).
    @MainActor
    static func displayKey(for screen: NSScreen?, fallbackFrame: CGRect) -> String {
        let number = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        let uuid = number
            .flatMap { CGDisplayCreateUUIDFromDisplayID($0.uint32Value)?.takeRetainedValue() }
            .flatMap { CFUUIDCreateString(nil, $0) as String? }
        return AgentPanelResize.displayKey(uuid: uuid, frame: screen?.frame ?? fallbackFrame)
    }
}

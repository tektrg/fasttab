import CoreGraphics
import Foundation
import IndieCommandBar
import IndieEdgeReveal

/// The size the user dragged the panel to. Each part is nil until that axis was dragged (nil = the
/// default: `AgentPanelMetrics.width`, and the list height from Settings' "rows before scrolling").
///
/// `listHeight` is the body's cap, not the window height: the list still shrinks to few rows
/// ("Fit content"), and a detail screen (card, peek) still fills it plus the strip/search room.
struct AgentPanelSize: Codable, Equatable, Sendable {
    var width: CGFloat?
    var listHeight: CGFloat?
}

/// Edge-drag resize of the panel. Pure: limits, the drag math, the per-display key.
enum AgentPanelResize {
    /// Narrower than this and a row's name, status and buttons no longer fit side by side.
    static let minWidth: CGFloat = 480
    /// About three rows; a card still shows its header, a few lines and its button bar.
    static let minListHeight: CGFloat = 200
    /// The tallest the panel's non-body part gets (page strip, search box, board note, footer):
    /// the list height leaving room for it keeps the whole panel on the display.
    static let chromeHeight: CGFloat = AgentPanelMetrics.pageStripHeight + AgentPanelMetrics.searchFieldHeight
        + AgentPanelMetrics.dividerHeight + AgentPanelMetrics.noteHeight + AgentPanelMetrics.footerHeight

    static func maxWidth(in visibleFrame: CGRect) -> CGFloat {
        max(minWidth, visibleFrame.width - 2 * AgentPanelPlacement.edgeMargin)
    }

    static func maxListHeight(in visibleFrame: CGRect) -> CGFloat {
        max(minListHeight, visibleFrame.height - 2 * AgentPanelPlacement.edgeMargin - chromeHeight)
    }

    /// `size` kept between the minimums and what fits `visibleFrame` (a smaller display, or a
    /// resolution change since it was saved). Unset parts stay unset.
    static func clamped(_ size: AgentPanelSize, in visibleFrame: CGRect) -> AgentPanelSize {
        AgentPanelSize(
            width: size.width.map { min(max($0, minWidth), maxWidth(in: visibleFrame)) },
            listHeight: size.listHeight.map { min(max($0, minListHeight), maxListHeight(in: visibleFrame)) }
        )
    }

    /// The size after dragging `handle` by `pointerTravel` from `start` (the resolved width and
    /// list height when the drag began). Only the dragged axes are set; the other keeps `current`.
    static func resized(
        current: AgentPanelSize, start: CGSize, handle: CommandBarResizeHandle,
        pointerTravel: CGVector, anchor: CommandBarResizeAnchor, visibleFrame: CGRect
    ) -> AgentPanelSize {
        let change = anchor.sizeChange(for: handle, pointerTravel: pointerTravel)
        var size = current
        if handle.horizontalSide != nil { size.width = start.width + change.width }
        if handle.verticalSide != nil { size.listHeight = start.height + change.height }
        return clamped(size, in: visibleFrame)
    }

    /// Which sides stay put: the Placement setting's, or the hover spot's when the panel was drawn at
    /// a spot other than the default (`AgentPanelController.frame(for:listSettings:)`).
    static func anchor(placement: CommandBarPlacement, drawnAtSpot spot: EdgeRevealStyle?) -> CommandBarResizeAnchor {
        spot.flatMap(CommandBarResizeAnchor.init(spot:)) ?? CommandBarResizeAnchor(placement: placement)
    }

    /// The key a size is remembered under: the display's stable UUID, else its resolution.
    static func displayKey(uuid: String?, frame: CGRect) -> String {
        if let uuid, !uuid.isEmpty { return "uuid:\(uuid)" }
        return "frame:\(Int(frame.width))x\(Int(frame.height))"
    }

    /// Characters per search-box line at `width` (46 at the default 660 points), for
    /// `AgentPanelMetrics.searchFieldLineCount`.
    static func searchCharactersPerLine(width: CGFloat) -> Int {
        let textWidth: CGFloat = AgentPanelMetrics.width - 100
        return max(10, Int((46 * (width - 100) / textWidth).rounded(.down)))
    }
}

/// The dragged size per display, in the app's settings (`.standard` in the app; `TestDefaults` in tests).
/// Key `AgentBar.panelSize.v1`: a dictionary display key → `[width, listHeight]` entries.
struct AgentPanelSizeStore {
    static let key = "AgentBar.panelSize.v1"
    private static let widthKey = "width"
    private static let listHeightKey = "listHeight"

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func size(forDisplay display: String) -> AgentPanelSize {
        guard let entry = all[display] else { return AgentPanelSize() }
        return AgentPanelSize(
            width: (entry[Self.widthKey]).map { CGFloat($0) },
            listHeight: (entry[Self.listHeightKey]).map { CGFloat($0) }
        )
    }

    func save(_ size: AgentPanelSize, forDisplay display: String) {
        var stored = all
        var entry: [String: Double] = [:]
        if let width = size.width { entry[Self.widthKey] = Double(width) }
        if let height = size.listHeight { entry[Self.listHeightKey] = Double(height) }
        stored[display] = entry.isEmpty ? nil : entry
        write(stored)
    }

    /// "Rows before scrolling" changed in Settings: that choice wins over every dragged height.
    func forgetHeights() {
        var stored = all
        for (display, entry) in stored {
            var entry = entry
            entry[Self.listHeightKey] = nil
            stored[display] = entry.isEmpty ? nil : entry
        }
        write(stored)
    }

    private var all: [String: [String: Double]] {
        guard let raw = defaults.dictionary(forKey: Self.key) else { return [:] }
        var result: [String: [String: Double]] = [:]
        for (display, value) in raw {
            guard let entry = value as? [String: Any] else { continue }
            let numbers = entry.compactMapValues { ($0 as? NSNumber)?.doubleValue }.filter { $0.value.isFinite && $0.value > 0 }
            if !numbers.isEmpty { result[display] = numbers }
        }
        return result
    }

    private func write(_ stored: [String: [String: Double]]) {
        if stored.isEmpty { defaults.removeObject(forKey: Self.key) } else { defaults.set(stored, forKey: Self.key) }
    }
}

extension AgentPanelModel {
    /// The panel's width: dragged, else the default.
    var panelWidth: CGFloat { panelSize.width ?? AgentPanelMetrics.width }

    /// The list's height cap: dragged, else from Settings' "rows before scrolling".
    var panelListHeight: CGFloat {
        panelSize.listHeight ?? AgentPanelMetrics.maxListHeight(visibleRows: listSettings.maxVisibleRows)
    }
}

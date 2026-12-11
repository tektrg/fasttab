import CoreGraphics
import Foundation
import IndieCommandBar
import IndieEdgeReveal
import IndieTestSupport
import Testing
@testable import AgentBar

/// Edge-drag resize of the panel (`AgentPanelResize`, `AgentPanelSizeStore`).
struct AgentPanelResizeTests {
    typealias F = AgentListFixtures
    /// A 1512×945 laptop display under its menu bar.
    let visible = CGRect(x: 0, y: 0, width: 1512, height: 920)
    let bottomRight = CommandBarResizeAnchor(placement: .bottomRight)

    @Test func clampKeepsBetweenTheMinimumAndTheDisplay() {
        let tiny = AgentPanelResize.clamped(AgentPanelSize(width: 100, listHeight: 10), in: visible)
        #expect(tiny == AgentPanelSize(width: AgentPanelResize.minWidth, listHeight: AgentPanelResize.minListHeight))
        let huge = AgentPanelResize.clamped(AgentPanelSize(width: 5000, listHeight: 5000), in: visible)
        #expect(huge.width == visible.width - 40)
        #expect(huge.listHeight == visible.height - 40 - AgentPanelResize.chromeHeight)
        #expect(AgentPanelResize.clamped(AgentPanelSize(), in: visible) == AgentPanelSize())
    }

    /// The biggest allowed size still fits the display in every mode (list + note, detail).
    @Test func theLargestPanelStaysOnTheDisplay() {
        let largest = AgentPanelResize.clamped(AgentPanelSize(width: 9999, listHeight: 9999), in: visible)
        let few = F.presentation(F.snapshot([F.agent("a")]))
        let listTotal = AgentPanelMetrics.height(for: few, maxListHeight: largest.listHeight!, showsPageStrip: true, fitsContent: false)
        let detailTotal = AgentPanelMetrics.height(for: few, maxListHeight: largest.listHeight!, isDetail: true)
        #expect(listTotal <= visible.height - 40 + AgentPanelMetrics.noteHeight)
        #expect(detailTotal <= visible.height - 40)
    }

    @Test func aTinyDisplayStillGetsTheMinimum() {
        let small = CGRect(x: 0, y: 0, width: 300, height: 200)
        #expect(AgentPanelResize.maxWidth(in: small) == AgentPanelResize.minWidth)
        #expect(AgentPanelResize.maxListHeight(in: small) == AgentPanelResize.minListHeight)
    }

    @Test func draggingTheLeftEdgeOfABottomRightPanelWidensItAndKeepsTheHeight() {
        let start = CGSize(width: 660, height: 520)
        let size = AgentPanelResize.resized(
            current: AgentPanelSize(), start: start, handle: .left,
            pointerTravel: CGVector(dx: -100, dy: 40), anchor: bottomRight, visibleFrame: visible
        )
        #expect(size == AgentPanelSize(width: 760, listHeight: nil))
    }

    @Test func draggingTheTopCornerChangesBothAndKeepsAnEarlierWidth() {
        let start = CGSize(width: 700, height: 520)
        let top = AgentPanelResize.resized(
            current: AgentPanelSize(width: 700), start: start, handle: .top,
            pointerTravel: CGVector(dx: 50, dy: -120), anchor: bottomRight, visibleFrame: visible
        )
        #expect(top == AgentPanelSize(width: 700, listHeight: 400))
        let corner = AgentPanelResize.resized(
            current: AgentPanelSize(), start: start, handle: .topLeft,
            pointerTravel: CGVector(dx: 40, dy: 30), anchor: bottomRight, visibleFrame: visible
        )
        #expect(corner == AgentPanelSize(width: 660, listHeight: 550))   // 700 - 40: the left side moved right
    }

    @Test func aCentredPanelGrowsOnBothSides() {
        let size = AgentPanelResize.resized(
            current: AgentPanelSize(), start: CGSize(width: 660, height: 520), handle: .right,
            pointerTravel: CGVector(dx: 30, dy: 0), anchor: CommandBarResizeAnchor(placement: .topCenter), visibleFrame: visible
        )
        #expect(size.width == 720)
    }

    @Test func dragStopsAtTheLimits() {
        let size = AgentPanelResize.resized(
            current: AgentPanelSize(), start: CGSize(width: 660, height: 520), handle: .topLeft,
            pointerTravel: CGVector(dx: 900, dy: -900), anchor: bottomRight, visibleFrame: visible
        )
        #expect(size == AgentPanelSize(width: AgentPanelResize.minWidth, listHeight: AgentPanelResize.minListHeight))
    }

    @Test func anchorFollowsThePlacementUnlessDrawnAtASpot() {
        #expect(AgentPanelResize.anchor(placement: .bottomRight, drawnAtSpot: nil) == bottomRight)
        #expect(AgentPanelResize.anchor(placement: .bottomRight, drawnAtSpot: .notch) == CommandBarResizeAnchor(placement: .topCenter))
        #expect(Set(bottomRight.handles) == [.left, .top, .topLeft])
    }

    @Test func displayKeyPrefersTheStableUUID() {
        let frame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        #expect(AgentPanelResize.displayKey(uuid: "ABC", frame: frame) == "uuid:ABC")
        #expect(AgentPanelResize.displayKey(uuid: nil, frame: frame) == "frame:1512x982")
        #expect(AgentPanelResize.displayKey(uuid: "", frame: frame) == "frame:1512x982")
    }

    @Test func theDefaultSizeIsTodaysPanel() {
        #expect(AgentPanelResize.searchCharactersPerLine(width: AgentPanelMetrics.width) == 46)
        let few = F.presentation(F.snapshot([F.agent("a"), F.agent("b")]))
        #expect(AgentPanelMetrics.height(for: few, width: AgentPanelMetrics.width) == AgentPanelMetrics.height(for: few))
    }

    /// Narrower panel: row text and the search box wrap onto more lines, and the window counts them.
    @Test func aNarrowPanelReservesRoomForMoreWrappedLines() {
        let recap = String(repeating: "the agent is still working through the backlog ", count: 8)
        let rows = F.presentation(F.snapshot([F.agent("a", statusText: recap)]))
        #expect(AgentPanelMetrics.height(for: rows, width: AgentPanelResize.minWidth) > AgentPanelMetrics.height(for: rows, width: 1400))
        let query = String(repeating: "x", count: 60)
        #expect(AgentPanelMetrics.searchFieldLineCount(for: query, width: AgentPanelResize.minWidth)
            > AgentPanelMetrics.searchFieldLineCount(for: query, width: 1200))
    }

    @Test func storeRemembersEachDisplaySeparately() {
        let defaults = TestDefaults.make("AgentPanelResizeTests")
        let store = AgentPanelSizeStore(defaults: defaults)
        #expect(store.size(forDisplay: "uuid:A") == AgentPanelSize())
        store.save(AgentPanelSize(width: 800, listHeight: 300), forDisplay: "uuid:A")
        store.save(AgentPanelSize(width: 520), forDisplay: "uuid:B")
        let reopened = AgentPanelSizeStore(defaults: UserDefaults(suiteName: defaults.suiteName)!)
        #expect(reopened.size(forDisplay: "uuid:A") == AgentPanelSize(width: 800, listHeight: 300))
        #expect(reopened.size(forDisplay: "uuid:B") == AgentPanelSize(width: 520))
        // Double-click reset saves the default: the entry goes.
        store.save(AgentPanelSize(), forDisplay: "uuid:B")
        #expect(store.size(forDisplay: "uuid:B") == AgentPanelSize())
    }

    @Test func rowsBeforeScrollingWinsOverDraggedHeights() {
        let defaults = TestDefaults.make("AgentPanelResizeTests")
        let store = AgentPanelSizeStore(defaults: defaults)
        store.save(AgentPanelSize(width: 800, listHeight: 300), forDisplay: "uuid:A")
        store.save(AgentPanelSize(listHeight: 300), forDisplay: "uuid:B")
        store.forgetHeights()
        #expect(store.size(forDisplay: "uuid:A") == AgentPanelSize(width: 800))
        #expect(store.size(forDisplay: "uuid:B") == AgentPanelSize())
    }

    @Test func aCorruptStoredValueReadsAsDefault() {
        let defaults = TestDefaults.make("AgentPanelResizeTests")
        defaults.set(["uuid:A": "nonsense", "uuid:B": ["width": -5, "listHeight": "x"]], forKey: AgentPanelSizeStore.key)
        let store = AgentPanelSizeStore(defaults: defaults)
        #expect(store.size(forDisplay: "uuid:A") == AgentPanelSize())
        #expect(store.size(forDisplay: "uuid:B") == AgentPanelSize())
        defaults.set("not a dictionary", forKey: AgentPanelSizeStore.key)
        #expect(store.size(forDisplay: "uuid:A") == AgentPanelSize())
    }

    @Test @MainActor func theModelFallsBackToTheDefaultsAndRowSetting() {
        let defaults = makeScratchDefaults("panel-resize")
        let model = AgentPanelModel(
            store: FrecencyStore(defaults: defaults), triageStore: TriageStore(defaults: defaults),
            pages: AgentPagesModel(store: AgentSavedViewStore(defaults: defaults))
        )
        #expect(model.panelWidth == AgentPanelMetrics.width)
        #expect(model.panelListHeight == AgentPanelMetrics.maxListHeight(visibleRows: model.listSettings.maxVisibleRows))
        model.panelSize = AgentPanelSize(width: 900, listHeight: 333)
        #expect(model.panelWidth == 900)
        #expect(model.panelListHeight == 333)
    }
}

import AppKit
import Testing
@testable import AgentBar

/// The auto-shown corner card opens at the panel's size (the one the user dragged, per display) and
/// is exactly as tall as the panel's own card; its "‹ Back" / Esc goes to the full panel's list.
struct CornerCardSizeTests {
    private let screen = CGRect(x: 0, y: 0, width: 1_728, height: 1_080)
    private let footer = AgentPanelMetrics.footerHeight

    @Test func undraggedCardIsThePanelsDetailScreen() {
        let size = CornerTabPlacement.cardSize(for: AgentPanelSize(), maxVisibleRows: 9, in: screen)
        let panelDetail = AgentPanelMetrics.height(
            for: AgentListFixtures.presentation(nil), maxListHeight: AgentPanelMetrics.maxListHeight(visibleRows: 9), isDetail: true
        )
        #expect(size == CGSize(width: AgentPanelMetrics.width, height: panelDetail))
    }

    @Test func draggedPanelSizeIsUsed() {
        let dragged = AgentPanelSize(width: 900, listHeight: 600)
        let size = CornerTabPlacement.cardSize(for: dragged, maxVisibleRows: 9, in: screen)
        #expect(size.width == 900)
        #expect(size.height == AgentPanelMetrics.detailBodyHeight(maxListHeight: 600) + footer)
    }

    @Test func rowsBeforeScrollingSetsTheHeightWhenNotDragged() {
        let short = CornerTabPlacement.cardSize(for: AgentPanelSize(width: 700), maxVisibleRows: 5, in: screen)
        let tall = CornerTabPlacement.cardSize(for: AgentPanelSize(width: 700), maxVisibleRows: 12, in: screen)
        #expect(short.width == 700)
        #expect(short.height < tall.height)
    }

    @Test func neverTallerThanTheDisplay() {
        let small = CGRect(x: 0, y: 0, width: 1_280, height: 500)
        let size = CornerTabPlacement.cardSize(for: AgentPanelSize(listHeight: 2_000), maxVisibleRows: 9, in: small)
        #expect(size.height == small.height - 2 * AgentPanelPlacement.edgeMargin)
    }

    @Test func barDividerBodyAndFooterFillTheCard() {
        let size = CornerTabPlacement.cardSize(for: AgentPanelSize(listHeight: 450), maxVisibleRows: 9, in: screen)
        let body = CornerTabPlacement.cardBodyHeight(cardHeight: size.height)
        #expect(CornerTabPlacement.cardHeaderHeight + AgentPanelMetrics.dividerHeight + body + footer == size.height)
    }

    @Test func savedSizeForThisDisplayReachesTheCard() {
        let defaults = makeScratchDefaults("corner-card-size")
        let store = AgentPanelSizeStore(defaults: defaults)
        store.save(AgentPanelSize(width: 820, listHeight: 520), forDisplay: "uuid:A")
        let size = CornerTabPlacement.cardSize(
            for: AgentPanelResize.clamped(store.size(forDisplay: "uuid:A"), in: screen), maxVisibleRows: 9, in: screen
        )
        #expect(size.width == 820)
        #expect(size.height == AgentPanelMetrics.detailBodyHeight(maxListHeight: 520) + footer)
    }

    @Test func backOnTheCornerCardOpensThePanelList() {
        #expect(AgentPanelChrome.backTarget(isCorner: true) == .openPanelList)
        #expect(AgentPanelChrome.backTarget(isCorner: false) == .panelList)
    }

    @Test func plainEscIsBackUnlessTyping() {
        #expect(CornerCardKeys.isBack(keyCode: 53, modifiers: [], isTyping: false))
        #expect(!CornerCardKeys.isBack(keyCode: 53, modifiers: [], isTyping: true))
        #expect(!CornerCardKeys.isBack(keyCode: 53, modifiers: .command, isTyping: false))
        #expect(!CornerCardKeys.isBack(keyCode: 36, modifiers: [], isTyping: false))
    }
    // Back = the expand press: `CornerTabMachineTests.clickingTheCardOpensThePanelLikeTheChip`.
}

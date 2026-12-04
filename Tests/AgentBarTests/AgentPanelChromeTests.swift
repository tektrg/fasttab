import CoreGraphics
import Testing
@testable import AgentBar

/// Detail screens (a card or the peek) hide the page strip, search box and board note, and the body
/// takes their room: the panel is the detail plus the footer, with no gap.
struct AgentPanelChromeTests {
    typealias F = AgentListFixtures

    @Test func aCardOrThePeekIsADetailScreenButTheViewEditorIsNot() {
        #expect(AgentPanelChrome.isDetail(isCardOpen: true, isPeeking: false, isEditingView: false))
        #expect(AgentPanelChrome.isDetail(isCardOpen: false, isPeeking: true, isEditingView: false))
        #expect(!AgentPanelChrome.isDetail(isCardOpen: false, isPeeking: false, isEditingView: false))
        #expect(!AgentPanelChrome.isDetail(isCardOpen: false, isPeeking: false, isEditingView: true))
    }

    @Test func detailHidesStripSearchAndNote() {
        let detail = AgentPanelChrome.visible(isDetail: true, isCorner: false, hasPageStrip: true, hasBoardNote: true)
        #expect(detail == .init(pageStrip: false, searchField: false, boardNote: false))
    }

    @Test func theListKeepsItsChromeUnchanged() {
        let list = AgentPanelChrome.visible(isDetail: false, isCorner: false, hasPageStrip: true, hasBoardNote: true)
        #expect(list == .init(pageStrip: true, searchField: true, boardNote: true))
        let plain = AgentPanelChrome.visible(isDetail: false, isCorner: false, hasPageStrip: false, hasBoardNote: false)
        #expect(plain == .init(pageStrip: false, searchField: true, boardNote: false))
    }

    @Test func theCornerCardShowsNoChrome() {
        let corner = AgentPanelChrome.visible(isDetail: true, isCorner: true, hasPageStrip: true, hasBoardNote: true)
        #expect(corner == .init(pageStrip: false, searchField: false, boardNote: false))
    }

    @Test func detailBodyTakesTheFreedRoom() {
        let detail = AgentPanelMetrics.detailBodyHeight()
        #expect(detail == AgentPanelMetrics.fullBodyHeight() + AgentPanelMetrics.pageStripHeight
            + AgentPanelMetrics.dividerHeight + AgentPanelMetrics.searchFieldHeight)
        #expect(AgentPanelMetrics.peekBodyHeight() == detail)
    }

    @Test func detailWindowIsTheBodyPlusFooterNoGap() {
        let stale = F.presentation(F.snapshot([F.agent("a")], boardIsCurrent: false))
        let height = AgentPanelMetrics.height(
            for: stale, isAnswering: true, searchFieldLineCount: 3, showsRoutingRow: true, showsPageStrip: true, isDetail: true
        )
        #expect(height == AgentPanelMetrics.detailBodyHeight() + AgentPanelMetrics.footerHeight)
        // Never shorter than the list's tallest panel with a page strip: reading room only grows.
        let tallestList = AgentPanelMetrics.height(for: stale, isAnswering: true, showsPageStrip: true)
        #expect(height >= tallestList - AgentPanelMetrics.noteHeight)
    }

    @Test func notDetailKeepsTheOldHeight() {
        let few = F.presentation(F.snapshot([F.agent("a")]))
        #expect(AgentPanelMetrics.height(for: few, isAnswering: true, isDetail: false)
            == AgentPanelMetrics.height(for: few, isAnswering: true))
    }
}

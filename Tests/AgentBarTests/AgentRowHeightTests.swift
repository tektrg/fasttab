import CoreGraphics
import Testing
@testable import AgentBar

/// Agent rows are one line: the status text (recap, question asked…) is not drawn in the list, so a
/// long one never makes its row or the window taller. The full text still reaches the detail screen.
struct AgentRowHeightTests {
    typealias F = AgentListFixtures

    private static let recap = "recap: We're making value-focused App Store banners, starting with Parklet's "
        + "\"message about how much time you save every single week\" and then the other apps in the portfolio, "
        + "each one with its own headline and a short line under the screenshot so the story reads at a glance."

    @Test func aLongStatusDoesNotGrowTheList() {
        let plain = F.presentation(F.snapshot([F.agent("a", statusText: "waiting"), F.agent("b")]))
        let long = F.presentation(F.snapshot([F.agent("a", statusText: Self.recap), F.agent("b")]))
        #expect(AgentPanelMetrics.height(for: long) == AgentPanelMetrics.height(for: plain))
    }

    @Test func everyAgentRowIsOneRowHeight() {
        let rows = F.presentation(F.snapshot([F.agent("a", statusText: Self.recap)])).rows
        let headers = rows.filter { if case .header = $0 { true } else if case .groupHeader = $0 { true } else { false } }.count
        let agents = rows.count - headers
        #expect(AgentPanelMetrics.listContentHeight(for: rows)
            == CGFloat(agents) * AgentPanelMetrics.rowHeight + CGFloat(headers) * AgentPanelMetrics.headerHeight
            + AgentPanelMetrics.listVerticalPadding * 2)
    }

    @Test func aLongStatusIsNotCutWithAnEllipsis() {
        let long = String(repeating: "word ", count: 40).trimmingCharacters(in: .whitespaces)   // 199 chars
        #expect(StatusTextCleaner.singleLine(long, maxLength: LiveAgentMapper.statusTextMaxLength) == long)
    }
}

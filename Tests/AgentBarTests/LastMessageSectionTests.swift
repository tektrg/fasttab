import AppKit
import SwiftUI
import Testing
@testable import AgentBar

/// The "Last message" block: always shown in full (no expand/collapse toggle, owner 2026-12-04), growing
/// with the message and never scrolling inside. Heights are measured on the real hosted view, not assumed.
@MainActor @Suite(.serialized)
struct LastMessageSectionTests {
    private let longText = (1...30).map { "Line \($0) of a long, finished message from the agent." }.joined(separator: "\n\n")

    private func height(_ message: AnswerCard.Message, dark: Bool = false) -> CGFloat {
        let host = NSHostingView(rootView:
            LastMessageSection(message: message)
                .frame(width: AgentPanelMetrics.width)
                .environment(\.colorScheme, dark ? .dark : .light)
        )
        host.frame = CGRect(x: 0, y: 0, width: AgentPanelMetrics.width, height: 2000)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    @Test func theMessageShowsBelowTheTitleWithoutAnyClick() {
        let title = LastMessageSection.titleRowHeight
        #expect(height(.loading) > title)
        #expect(height(.none) > title)
        #expect(height(.text("ok")) > title)
    }

    @Test func aLongMessageGrowsFullHeightWithNoInnerScroll() {
        // 30 paragraphs are far taller than the old 240pt inner-scroll cap: the block grows instead.
        #expect(height(.text(longText)) > LastMessageSection.titleRowHeight + 600)
    }

    @Test func heightIsTheSameInLightAndDark() {
        #expect(height(.text(longText), dark: true) == height(.text(longText), dark: false))
    }

    @Test func theMessageArrivingGrowsTheBlockInPlace() {
        final class Box: ObservableObject { @Published var message: AnswerCard.Message = .loading }
        struct Wrapper: View {
            @ObservedObject var box: Box
            var body: some View { LastMessageSection(message: box.message).frame(width: AgentPanelMetrics.width) }
        }
        let box = Box()
        let host = NSHostingView(rootView: Wrapper(box: box))
        host.frame = CGRect(x: 0, y: 0, width: AgentPanelMetrics.width, height: 2000)
        host.layoutSubtreeIfNeeded()
        let loading = host.fittingSize.height
        box.message = .text(longText)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.height > loading)
    }
}

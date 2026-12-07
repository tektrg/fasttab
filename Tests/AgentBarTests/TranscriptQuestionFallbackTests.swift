import Foundation
import Testing
@testable import AgentBar

/// A waiting Claude Desktop / CLI session whose prompt the hook bridge does not hold: the dashboard's
/// `transcriptQuestion` (read from the transcript) is shown on the row, but never makes it answerable.
struct TranscriptQuestionFallbackTests {
    typealias S = StatusOnlyFixtures
    typealias H = HookFixtures

    static let transcriptQuestion = #"{"header": "Live refresh", "question": "Build the push server?", "questionCount": 1}"#

    static func needsYou(transcriptQuestion: String?, hookRequest: String? = nil) -> String {
        """
        {"kind": "blocked", "paneId": null, "detail": "Input needed", "agentSession": "\(S.desktopSession)",
         "source": "claude-desktop", "sinceSec": 12, "hookRequest": \(hookRequest ?? "null"),
         "transcriptQuestion": \(transcriptQuestion ?? "null")}
        """
    }

    static func mapped(transcriptQuestion: String?, hookRequest: String? = nil) throws -> AgentSnapshot? {
        try S.snapshot(
            agents: [S.desktopRow()],
            needsYou: [needsYou(transcriptQuestion: transcriptQuestion, hookRequest: hookRequest)]
        ).agents.first
    }

    @Test func theTranscriptQuestionIsShownOnTheRow() throws {
        let row = try #require(try Self.mapped(transcriptQuestion: Self.transcriptQuestion))
        #expect(row.section == .needsYou)
        #expect(row.statusText == "Live refresh: Build the push server?")
        #expect(row.promptExcerpt == "Build the push server?")
    }

    @Test func itIsNotAnswerableHereButOffersARedAnswerInClaude() throws {
        let row = try #require(try Self.mapped(transcriptQuestion: Self.transcriptQuestion))
        #expect(row.blocker == nil)
        #expect(row.hookRequest == nil)
        let specs = RowButtons.available(for: row)
        #expect(specs.map(\.button) == [.peek, .park, .openInClaude])
        // The question can only be answered in Claude Desktop (no hook holds it, e.g. past the hook's
        // lifetime): the way there is the row's red, always-visible chip, not a ⋯ menu item.
        let open = try #require(specs.first { $0.button == .openInClaude })
        #expect(open.isBlockedAction)
        #expect(open.label == "Answer in Claude")
        #expect(RowButtons.stripSpecs(specs).map(\.button) == [.openInClaude])
    }

    @Test func aWaitingDesktopRowWithNoQuestionTextAlsoGetsTheRedChip() throws {
        let row = try #require(try Self.mapped(transcriptQuestion: nil))
        let open = try #require(RowButtons.available(for: row).first { $0.button == .openInClaude })
        #expect(open.isBlockedAction)
        #expect(open.label == "Answer in Claude")
    }

    /// The live bug (2026-12-07): the chip was computed but drawn only on the SELECTED row, because the row view
    /// showed red buttons unselected only for a blocker or a wrap-up. Every red button shows unselected.
    @Test func theRedChipShowsOnAnUnselectedRowForAQuestionAndForAPermissionPrompt() throws {
        for question in [Self.transcriptQuestion, nil] {
            let row = try #require(try Self.mapped(transcriptQuestion: question))
            #expect(RowButtons.unselectedStrip(RowButtons.available(for: row)).map(\.label) == ["Answer in Claude"])
        }
        let working = try #require(try S.snapshot(agents: [S.desktopRow(status: "busy", hookState: "working")], needsYou: []).agents.first)
        #expect(RowButtons.unselectedStrip(RowButtons.available(for: working)).isEmpty)
    }

    @Test func aWorkingDesktopRowKeepsOpenInClaudeInTheMenu() throws {
        let row = try #require(try S.snapshot(agents: [S.desktopRow(status: "busy", hookState: "working")], needsYou: []).agents.first)
        let open = RowButtons.available(for: row).first { $0.button == .openInClaude }
        #expect(open?.isBlockedAction != true)
        #expect(open.map(\.label) != "Answer in Claude")
    }

    @Test func aHookRequestWinsOverTheTranscriptQuestion() throws {
        let row = try #require(try Self.mapped(transcriptQuestion: Self.transcriptQuestion, hookRequest: H.questionRequest))
        #expect(row.hookRequest?.requestId == "req_q1")
        #expect(row.statusText == "Fruit: Which fruit?")
    }

    @Test func withNeitherTheRowStaysGeneric() throws {
        let row = try #require(try Self.mapped(transcriptQuestion: nil))
        #expect(row.statusText == "Input needed")
        #expect(row.blocker == nil)
    }

    @Test func aMalformedTranscriptQuestionIsIgnored() throws {
        let row = try #require(try Self.mapped(transcriptQuestion: #"{"header": 7, "question": ["x"]}"#))
        #expect(row.statusText == "Input needed")
    }
}

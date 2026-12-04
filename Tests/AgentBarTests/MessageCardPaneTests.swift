import Foundation
import Testing
@testable import AgentBar

/// Which bottom pane the message card shows: a Desktop question's buttons IN PLACE of the text box while it is
/// open, "Message" swaps in the box, "Back to choices"/Esc swaps back, and the box returns once the question goes.
@MainActor
struct MessageCardPaneTests {
    private static func questionAgent() throws -> AgentSnapshot {
        try #require(try WrapUpQuestionMapperTests.mapped(question: WrapUpQuestionMapperTests.question))
    }

    private static func model() -> MessageCardModel {
        let model = MessageCardModel(sentLabelSeconds: 6, loadSessionContext: { _ in .empty })
        model.statusSource = MessageFakeSource()
        return model
    }

    @Test func anOpenQuestionShowsItsButtonsInsteadOfTheBox() throws {
        let model = Self.model()
        #expect(model.open(try Self.questionAgent()))
        #expect(model.card?.pane == .choices)
        #expect(model.card?.canGoBackToChoices == false)
    }

    @Test func noQuestionShowsTheBox() throws {
        let model = Self.model()
        var agent = try Self.questionAgent()
        agent.wrapUpQuestion = nil
        #expect(model.open(agent))
        #expect(model.card?.pane == .composer)
        model.showComposer()   // nothing to swap from
        #expect(model.card?.canGoBackToChoices == false)
    }

    @Test func messageSwapsInTheBoxAndBackToChoicesSwapsBack() throws {
        let model = Self.model()
        #expect(model.open(try Self.questionAgent()))
        model.showComposer()
        #expect(model.card?.pane == .composer)
        #expect(model.card?.canGoBackToChoices == true)
        model.setDraft("half typed")
        model.showChoices()
        #expect(model.card?.pane == .choices)
        #expect(model.card?.draft == "half typed")   // the draft survives the swap
    }

    @Test func escInTheBoxOverAQuestionGoesBackToTheButtonsThenCloses() throws {
        let model = Self.model()
        #expect(model.open(try Self.questionAgent()))
        model.showComposer()
        model.handleEscape()
        #expect(model.isOpen)
        #expect(model.card?.pane == .choices)
        model.handleEscape()
        #expect(!model.isOpen)
    }

    @Test func theBoxReturnsWhenTheQuestionGoesAway() throws {
        let model = Self.model()
        var agent = try Self.questionAgent()
        #expect(model.open(agent))
        agent.wrapUpQuestion = nil
        model.reconcile(with: [agent])
        #expect(model.isOpen)
        #expect(model.card?.pane == .composer)
        #expect(model.card?.canGoBackToChoices == false)
    }

    @Test func aNewQuestionBringsButtonsBackUnlessTheUserIsMidDraft() throws {
        var card = MessageCard(agent: try Self.questionAgent(), route: .inbox, rowId: "r")
        let first = try #require(card.wrapUpQuestion)
        let json = Data(#"{"ask": "Ship it?", "actions": [{"label": "Ship", "message": "Ship it."}]}"#.utf8)
        let second = try #require(WrapUpQuestion(try JSONDecoder().decode(DashboardWrapUpQuestion.self, from: json)))
        card.showComposer()
        card.updateQuestion(second)                 // empty box: the new question's buttons show
        #expect(card.pane == .choices)
        card.showComposer()
        card.setDraft("wait, one more thing")
        card.updateQuestion(first)                  // mid-draft: the box stays
        #expect(card.pane == .composer)
        card.updateQuestion(nil)
        #expect(card.pane == .composer && !card.canGoBackToChoices)
    }

    @Test func theFieldGrowsFromOneLineToTheCap() {
        #expect(GlassMessageField.clampedHeight(measured: 0, min: 20) == 20)
        #expect(GlassMessageField.clampedHeight(measured: 60, min: 20) == 60)
        #expect(GlassMessageField.clampedHeight(measured: 900, min: 20) == GlassMessageField.maxTextHeight)
    }
}

import Foundation

/// Sends a "typing" row's draft presses (`DraftCard`) to the dashboard. Owned by `MessageCardModel`, which opens,
/// follows and closes it with the message card. One request per row at a time, kept across a close and reopen of
/// the card; never sent or retried on its own.
@MainActor
final class DraftCardModel: ObservableObject {
    typealias Send = @Sendable (DraftActionRequest) async -> DraftActionOutcome

    static let sendingText = "Sending draft…"
    static let sentText = "Draft sent"

    @Published private(set) var card: DraftCard?

    /// A press came back sent: the host closes the card (the next status tick drops the row).
    var onSent: (_ agentID: String) -> Void = { _ in }

    private var send: Send?
    /// Rows with a draft press on its way.
    private var inFlight: Set<String> = []
    /// Bumped by `reset` (a new dashboard): replies from the old one are dropped.
    private var epoch = 0

    // MARK: - Opening and closing

    /// Opens on `agent`'s draft; nothing for a row without one.
    func open(_ agent: AgentSnapshot, send: @escaping Send) {
        guard let draft = agent.screenDraft, agent.isTypingDraft, let rowId = agent.rowId else {
            card = nil
            return
        }
        self.send = send
        card = DraftCard(agentID: agent.id, rowId: rowId, draft: draft)
    }

    /// Closes the card. A press on its way carries on; its row stays single-flight until the reply.
    func close() {
        card = nil
    }

    func reset() {
        epoch += 1
        inFlight = []
        close()
    }

    // MARK: - Reading

    /// The row's draft press is on its way (the row shows a spinner, both buttons stay off).
    func isSending(rowId: String) -> Bool { inFlight.contains(rowId) }

    var canSubmit: Bool { card.map { $0.canSubmit && !inFlight.contains($0.rowId) } ?? false }
    var canReplace: Bool { card.map { $0.canReplace && !inFlight.contains($0.rowId) } ?? false }

    // MARK: - Presses

    func edit(_ text: String) {
        guard var card else { return }
        card.edit(text)
        self.card = card
    }

    func pressSubmit() { press(.submit) }

    func pressReplace() { press(.replace) }

    private func press(_ mode: DraftCard.Mode) {
        guard var card, let send, !inFlight.contains(card.rowId) else { return }
        guard let request = card.begin(mode) else { return }
        self.card = card
        inFlight.insert(card.rowId)
        let epoch = epoch
        let agentID = card.agentID
        Task { [weak self] in
            let outcome = await send(request)
            self?.finish(outcome, rowId: request.rowId, agentID: agentID, epoch: epoch)
        }
    }

    private func finish(_ outcome: DraftActionOutcome, rowId: String, agentID: String, epoch: Int) {
        guard epoch == self.epoch else { return }
        inFlight.remove(rowId)
        if var card, card.rowId == rowId {
            card.finish(outcome)
            self.card = card
        } else {
            objectWillChange.send()
        }
        if case .sent = outcome { onSent(agentID) }
    }

    // MARK: - Following the dashboard

    /// Every status update: the open card follows its row's draft (`DraftCard.update`).
    func reconcile(with agent: AgentSnapshot) {
        guard var card, card.agentID == agent.id, let draft = agent.screenDraft else { return }
        card.update(draft)
        if card != self.card { self.card = card }
    }
}

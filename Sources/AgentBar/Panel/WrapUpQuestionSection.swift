import SwiftUI

/// The question a Claude Desktop turn ended on (its wrap_up box), IN PLACE of the message card's text box
/// (`MessageCard.pane`): the ask, the recap under it, and one button per action — a click sends that action's
/// message (`pressWrapUpAction`). The first action is the agent's recommendation, so it gets the accent border.
/// The actions are choices: solid (`agentBarChoice`), never glass; "Message" is a control: glass. One height.
/// "Message" swaps the buttons for the text box (`MessageCard.showComposer`).
struct WrapUpQuestionSection: View {
    let question: WrapUpQuestion
    let isEnabled: Bool
    let onAction: (WrapUpQuestion.Action) -> Void
    var onMessage: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(question.ask)
                .font(.avenir(size: 13, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            if !question.recap.isEmpty {
                Text(question.recap)
                    .font(.avenir(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            HStack(spacing: 8) {
                ForEach(Array(question.actions.enumerated()), id: \.offset) { index, action in
                    actionButton(action, isRecommended: index == 0)
                }
                Spacer(minLength: 0)
                Button { onMessage() } label: { Label("Message", systemImage: "text.bubble") }
                    .buttonStyle(.agentBarGlass())
                    .disabled(!isEnabled)
                    .help("Type your own message instead")
                    .lineLimit(1)
            }
            let consentLabels = question.actions.filter(\.mayNeedConfirming).map(\.label)
            if !consentLabels.isEmpty {
                Text("\(WrapUpQuestion.consentNote): \(consentLabels.joined(separator: ", "))")
                    .font(.avenir(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(AgentBarColors.warnBg)
    }

    private func actionButton(_ action: WrapUpQuestion.Action, isRecommended: Bool) -> some View {
        Button(action.label) { onAction(action) }
            .buttonStyle(.agentBarChoice(isRecommended: isRecommended))
            .disabled(!isEnabled)
            .help(action.message)
            .lineLimit(1)
    }
}

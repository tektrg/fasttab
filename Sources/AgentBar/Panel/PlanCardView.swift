import SwiftUI

/// The plan card: the permission card's shell for a plan-approval box (Claude's plan mode). Top to
/// bottom: who, what the agent last said, the plan itself (scrolls), then, fixed above the action
/// bar, the question and the box's own rows verbatim. Nothing is preselected. Keys are handled by
/// the search field (see `SearchFieldView`); the feedback row opens a text box (`MultiLineAnswerField`).
struct PlanCardView: View {
    @ObservedObject var permission: PermissionCardModel
    let card: PermissionCard
    let plan: PlanCardState
    let bodyHeight: CGFloat
    var copiedAgentID: String?
    var onCopy: () -> Void = {}
    var onOpen: () -> Void = {}
    var onBack: (() -> Void)?

    static let feedbackFieldHeight: CGFloat = 62

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AgentCardHeader(
                label: card.label, projectName: card.projectName, agentID: card.agentID,
                copiedAgentID: copiedAgentID, onCopy: onCopy, onOpen: onOpen, onBack: onBack
            )
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    LastMessageSection(message: card.message)
                    PlanTextView(file: card.planFile, path: plan.prompt.planPath)
                }
                .padding(.bottom, 4)
            }
            Divider()
            questionAndRows
            bottomBar
        }
        .frame(height: bodyHeight)
    }

    // MARK: - The box's own words

    private var questionAndRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(plan.prompt.title)
                .font(.avenir(size: 14, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 18)
                .padding(.top, 8)
            if let note = plan.changedNote {
                Text(note)
                    .font(.avenir(size: 11, weight: .medium))
                    .foregroundStyle(WarningTextColor.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 18)
            }
            if let warning = card.sentWarning {
                Text(warning)
                    .font(.avenir(size: 11, weight: .medium))
                    .foregroundStyle(WarningTextColor.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.horizontal, 18)
            }
            switch plan.phase {
            case .checking:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking the terminal's prompt before you answer…")
                }
                .font(.avenir(size: 12))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
            case .unavailable(let reason):
                Text(reason)
                    .font(.avenir(size: 12, weight: .medium))
                    .foregroundStyle(AgentBarColors.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 6)
            case .ready:
                VStack(spacing: 2) {
                    ForEach(plan.options, id: \.index) { option in row(option) }
                }
                .padding(.horizontal, 6)
                if plan.isTypingFeedback { feedbackField }
            }
        }
        .padding(.bottom, 4)
    }

    private func row(_ option: PermissionPrompt.Option) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(option.index)")
                .font(.avenirMono(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(option.label)
                .font(.avenir(size: 14, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(plan.highlightedIndex == option.index ? AnswerOptionRowView.selectionFill : .clear))
        .contentShape(Rectangle())
        .onTapGesture { permission.clickPlanOption(index: option.index) }
    }

    /// Return sends, Shift+Return adds a line, Esc goes back to the rows (`MultiLineAnswerField`).
    private var feedbackField: some View {
        VStack(alignment: .leading, spacing: 3) {
            ZStack(alignment: .topLeading) {
                MultiLineAnswerField(
                    text: Binding(get: { plan.feedbackText }, set: { permission.setFeedbackText($0) }),
                    onSubmit: { permission.pressSend() },
                    onLeave: { permission.handle(.escape) }
                )
                if plan.feedbackText.isEmpty {
                    Text("What should Claude change?   ↩ sends")
                        .font(.avenir(size: 13))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 2)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(height: Self.feedbackFieldHeight)
            .background(RoundedRectangle(cornerRadius: 8).fill(AgentBarColors.input))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(AgentBarColors.inputBorder))
            Text(plan.isFeedbackTooLong ? PlanCardState.feedbackTooLongNote : PlanCardState.feedbackNote)
                .font(.avenir(size: 11, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(plan.isFeedbackTooLong ? WarningTextColor.color : .secondary)
        }
        .padding(.horizontal, 18)
        .padding(.top, 4)
    }

    // MARK: - Action bar

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let confirmText = plan.confirmText {
                Text(confirmText)
                    .font(.avenir(size: 11, weight: .semibold))
                    .foregroundStyle(AgentBarColors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                switch plan.phase {
                case .unavailable:
                    Button("Open terminal") { permission.openTerminal() }
                        .buttonStyle(.agentBarGlass())
                case .checking, .ready:
                    Button(plan.actionTitle) { permission.pressSend() }
                        .buttonStyle(.agentBarGlass(prominent: true, tint: plan.isConfirmingPrivilege ? AgentBarGlassColors.dangerFill.color : nil))
                        .disabled(!plan.canSend)
                        .keepsColorWhenInactive()
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .frame(minHeight: AgentPanelMetrics.answerBottomBarHeight)
        .background(AgentBarColors.raised)
    }
}

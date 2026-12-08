import SwiftUI

/// The permission card: replaces the list while an agent's permission box is open. Top to
/// bottom: who, what the agent last said, the tool and the exact command or file it wants
/// (in full, monospaced, selectable), the choices, then the action bar. Fills exactly
/// `bodyHeight`, the height of the list it replaces. Keys are handled by the search field
/// (see `SearchFieldView`).
struct PermissionCardView: View {
    @ObservedObject var permission: PermissionCardModel
    let bodyHeight: CGFloat
    /// The agent whose details were just copied (for the "Copied" feedback), and the copy action.
    var copiedAgentID: String?
    var onCopy: () -> Void = {}
    var onOpen: () -> Void = {}
    /// The panel's "‹ Back" (nil in Focus mode and the corner card).
    var onBack: (() -> Void)?

    var body: some View {
        if let card = permission.card, let plan = card.plan {
            PlanCardView(
                permission: permission, card: card, plan: plan, bodyHeight: bodyHeight,
                copiedAgentID: copiedAgentID, onCopy: onCopy, onOpen: onOpen, onBack: onBack
            )
        } else if let card = permission.card {
            VStack(alignment: .leading, spacing: 0) {
                header(card)
                scrollingBody(card)
                bottomBar(card)
            }
            .frame(height: bodyHeight)
        }
    }

    // MARK: - Sections

    private func header(_ card: PermissionCard) -> some View {
        HStack(spacing: 8) {
            if let onBack { DetailBackButton(action: onBack) }
            Text(card.label)
                .font(.avenir(size: 14, weight: .semibold))
                .lineLimit(1)
            if let project = card.projectName {
                Text(project)
                    .font(.avenir(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            OpenAgentButton(onOpen: onOpen)
            CopyIdentityButton(isCopied: copiedAgentID == card.agentID, showsLabel: true, onCopy: onCopy)
        }
        .padding(.horizontal, 18)
        .frame(height: AgentPanelMetrics.answerHeaderHeight)
    }

    /// Everything between the header and the action bar scrolls together, so a long command is
    /// shown whole instead of being cut.
    private func scrollingBody(_ card: PermissionCard) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LastMessageSection(message: card.message)
                request(card.state.prompt)
                if let note = card.state.changedNote { noteLine(note) }
                choicesSection(card.state)
            }
            .padding(.bottom, 8)
        }
    }

    /// What is being asked for: the tool, and the exact command / file / detail. An edit box
    /// shows the file first, then its diff excerpt; everything is shown whole.
    private func request(_ prompt: PermissionPrompt) -> some View {
        let parts = prompt.detailParts
        return VStack(alignment: .leading, spacing: 6) {
            Text(prompt.isFileEdit ? "EDIT TO A FILE (\(prompt.tool.uppercased())) NEEDS YOUR OK" : "\(prompt.tool.uppercased()) NEEDS YOUR OK")
                .font(.avenir(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            if let agent = prompt.sourceAgent {
                Text("ASKED BY THE \(agent.uppercased()) SUBAGENT")
                    .font(.avenir(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                if prompt.isPlanText {
                    MarkdownBlocksView(blocks: MarkdownParser.parse(prompt.detail))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                Text(parts.headline.isEmpty ? "(no details shown)" : parts.headline)
                    .font(.avenirMono(size: 13, weight: prompt.isFileEdit ? .semibold : .regular))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let diff = parts.body {
                    Text(diff)
                        .font(.avenirMono(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                }
            }
            .textSelection(.enabled)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(AgentBarColors.raised))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(AgentBarColors.need.opacity(0.45)))
            if let reason = prompt.hookReason {
                Text("A safety hook asks: \(reason)")
                    .font(.avenir(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            Text(prompt.title)
                .font(.avenir(size: 15, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func noteLine(_ note: String) -> some View {
        Text(note)
            .font(.avenir(size: 11, weight: .medium))
            .foregroundStyle(WarningTextColor.color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 18)
            .padding(.bottom, 6)
    }

    @ViewBuilder
    private func choicesSection(_ state: PermissionCardState) -> some View {
        switch state.phase {
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking the terminal's prompt before you decide…")
            }
            .font(.avenir(size: 12))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 18)
            .padding(.top, 4)
        case .unavailable(let reason):
            Text(reason)
                .font(.avenir(size: 12, weight: .medium))
                .foregroundStyle(AgentBarColors.danger)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 18)
                .padding(.top, 4)
        case .ready:
            VStack(spacing: 4) {
                ForEach(state.choices, id: \.self) { choice in
                    choiceRow(choice, state: state)
                }
            }
            .padding(.horizontal, 6)
        }
    }

    private func choiceRow(_ choice: PermissionChoice, state: PermissionCardState) -> some View {
        let isHighlighted = state.highlighted == choice
        let option = state.prompt.option(for: choice)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(option.map { "\($0.index)" } ?? "")
                .font(.avenirMono(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(choice.title)
                    .font(.avenir(size: 14, weight: .semibold))
                if let label = option?.label {
                    Text(label)
                        .font(.avenir(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(isHighlighted ? AnswerOptionRowView.selectionFill : .clear))
        .agentBarGlass(shape: .rounded(8))
        .contentShape(Rectangle())
        .onTapGesture { permission.clickChoice(choice) }
    }

    private func bottomBar(_ card: PermissionCard) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if card.state.isConfirmingAlways { confirmAlwaysLine(card.state) }
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                switch card.state.phase {
                case .unavailable:
                    Button("Open terminal") { permission.openTerminal() }
                        .buttonStyle(.agentBarGlass())
                case .checking, .ready:
                    Button(card.state.actionTitle) { permission.pressSend() }
                        .buttonStyle(.agentBarGlass(prominent: true, tint: card.state.isConfirmingAlways ? AgentBarGlassColors.dangerFill.color : nil))
                        .disabled(!card.state.canSend)
                        .keepsColorWhenInactive()
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .frame(minHeight: AgentPanelMetrics.answerBottomBarHeight)
        .background(AgentBarColors.raised)
    }

    /// A hook suggestion's label already names the exact rule ("Always allow `…` in this project"); a pane box's
    /// "don't ask again" row is prefixed with the tool.
    static func confirmAlwaysText(_ state: PermissionCardState) -> String {
        let label = state.highlightedOptionLabel ?? ""
        if case .allowAlwaysSuggestion? = state.highlighted { return label }
        return "Always allow \(state.prompt.tool): \(label)"
    }

    /// What "Allow always" would allow for good, in the box's own words, next to the command.
    private func confirmAlwaysLine(_ state: PermissionCardState) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Self.confirmAlwaysText(state))
                .font(.avenir(size: 11, weight: .semibold))
                .foregroundStyle(AgentBarColors.danger)
                .fixedSize(horizontal: false, vertical: true)
            Text(state.prompt.detail)
                .font(.avenirMono(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .truncationMode(.middle)
        }
    }
}

import SwiftUI

/// The message card: replaces the list while a line is being typed to an agent. Top to bottom:
/// who, what the agent last said (for context), then ONE slot: a Desktop question's buttons while it is open
/// ("Message" swaps in the box), else the glass text box with its send arrow; then the bar with the state of the send. Fills exactly `bodyHeight`. Return sends (see `MultiLineAnswerField`,
/// the one place that owns the text focus), Esc goes back.
struct MessageCardView: View {
    @ObservedObject var message: MessageCardModel
    let bodyHeight: CGFloat
    /// The agent whose details were just copied (for the "Copied" feedback), and the copy action.
    var copiedAgentID: String?
    var onCopy: () -> Void = {}
    var onOpen: () -> Void = {}
    /// The panel's "‹ Back" (nil in Focus mode and the corner card).
    var onBack: (() -> Void)?
    /// False in Focus mode, whose left column already shows the last message: the text box then
    /// takes the whole card height instead of growing with its text.
    var showsLastMessage = true
    /// Focus mode: the box, placeholder, notes and Send in large type, and no small header (Focus
    /// mode's own header names the agent). Nil = the panel card.
    var largeTextSize: CGFloat?


    var body: some View {
        if let card = message.card {
            VStack(alignment: .leading, spacing: 0) {
                if largeTextSize == nil { header(card) }
                if showsLastMessage {
                    ScrollView {
                        LastMessageSection(message: card.message)
                            .padding(.bottom, 4)
                    }
                }
                // One slot at the bottom: a "typing" row's unsent draft, the question's buttons while it is open,
                // else the message box.
                if message.draft.card?.agentID == card.agentID {
                    DraftSectionView(model: message.draft, onLeave: { message.handleEscape() }, fontSize: largeTextSize)
                        .frame(maxHeight: showsLastMessage ? nil : .infinity, alignment: .bottom)
                } else {
                    switch card.pane {
                    case .choices:
                        if let question = card.wrapUpQuestion {
                            WrapUpQuestionSection(
                                question: question,
                                isEnabled: card.phase == .editing,
                                onAction: { message.pressWrapUpAction($0) },
                                onMessage: { message.showComposer() }
                            )
                            .frame(maxHeight: showsLastMessage ? nil : .infinity, alignment: .bottom)
                        }
                    case .composer:
                        if card.canGoBackToChoices { backToChoices }
                        composer(card)
                            .frame(maxHeight: showsLastMessage ? nil : .infinity)
                    }
                }
                bottomBar(card)
            }
            .frame(height: bodyHeight)
        }
    }

    // MARK: - Sections

    private func header(_ card: MessageCard) -> some View {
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

    /// "Back to choices": the box was opened over a still-open question.
    private var backToChoices: some View {
        Button { message.showChoices() } label: {
            Label("Back to choices", systemImage: "chevron.left")
                .font(.avenir(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.agentBarGlass(size: .compact))
        .help("Show the question's buttons again (Esc)")
        .padding(.horizontal, 22)
        .padding(.top, 6)
    }

    /// The glass message field (send arrow inside, trailing), then one line about the draft itself.
    private func composer(_ card: MessageCard) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            GlassMessageField(
                text: Binding(get: { card.draft }, set: { message.setDraft($0) }),
                placeholder: card.placeholder,
                canSend: message.canSend,
                sendHelp: card.sendTitle,
                isConfirming: card.isConfirming,
                fills: !showsLastMessage,
                fontSize: largeTextSize,
                onSubmit: { message.pressSend() },
                onLeave: { message.handleEscape() },
                onImages: card.acceptsImages ? { message.addImages($0) } : nil
            )
            if !card.images.isEmpty {
                MessageImageChips(images: card.images, removable: card.phase == .editing) { message.removeImage($0) }
            }
            draftLine(card)
        }
        .padding(.horizontal, 18)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    private func draftLine(_ card: MessageCard) -> some View {
        HStack(spacing: 8) {
            if let hint = card.draftHint {
                Text(hint)
                    .foregroundStyle(AgentBarColors.danger)
            } else if let compactHint = card.compactHint {
                Text(compactHint)
                    .foregroundStyle(.secondary)
            } else if card.showsLineBreakNote {
                Text("Line breaks are sent as spaces.")
                    .foregroundStyle(.secondary)
            } else if let caption = card.routeCaption {
                // Inbox route (Claude Desktop / CLI): said here so the fixed-height card never grows.
                Text(caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let counter = card.counterText {
                Text(counter)
                    .foregroundStyle(card.draftHint == nil ? .secondary : AgentBarColors.danger)
                    .monospacedDigit()
            }
        }
        .font(.avenir(size: largeTextSize.map { $0 * 0.62 } ?? 11, weight: .medium))
        .frame(minHeight: 14)
    }

    private func bottomBar(_ card: MessageCard) -> some View {
        HStack(spacing: 10) {
            statusText(card)
            Spacer(minLength: 0)
            // The arrow in the field sends; a non-plain send (Send anyway, Wake & send, Compact, Send again) is named here.
            if card.pane == .composer, card.sendTitle != "Send" {
                Text("↩ \(card.sendTitle)")
                    .font(.avenir(size: 11, weight: .semibold))
                    .foregroundStyle(card.isConfirming ? AnyShapeStyle(WarningTextColor.color) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, largeTextSize == nil ? 6 : 12)
        .frame(minHeight: AgentPanelMetrics.answerBottomBarHeight)
        .background(AgentBarColors.raised)
    }

    @ViewBuilder
    private func statusText(_ card: MessageCard) -> some View {
        let compact = message.compactProgress
        if card.phase == .sending {
            ProgressView().controlSize(.small)
            Text(card.sendingText)
                .font(.avenir(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        } else if compact.isBusy {
            compactStatus(compact)
        } else if let error = card.errorText {
            Text(error)
                .font(.avenir(size: 11, weight: .medium))
                .foregroundStyle(AgentBarColors.danger)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        } else if card.isConfirming {
            Text(card.confirmText)
                .font(.avenir(size: 11, weight: .medium))
                .foregroundStyle(WarningTextColor.color)
                .fixedSize(horizontal: false, vertical: true)
        } else if compact.line != nil {
            compactStatus(compact)
        }
    }

    /// The `/compact` job's progress line (`CompactProgress`), with its notes underneath.
    @ViewBuilder
    private func compactStatus(_ compact: CompactProgress) -> some View {
        if compact.isBusy { ProgressView().controlSize(.small) }
        VStack(alignment: .leading, spacing: 2) {
            if let line = compact.line {
                Text(line)
                    .foregroundStyle(compact.isFailure ? AgentBarColors.danger : Color.secondary)
            }
            if let detail = message.compactDetail {
                Text(detail)
                    .foregroundStyle(WarningTextColor.color)
            }
        }
        .font(.avenir(size: 11, weight: .medium))
        .lineLimit(3)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }
}

import SwiftUI

/// The answer card: replaces the list while an agent's question is open. Top to
/// bottom: who, what the agent last said, the question with numbered options,
/// then the Send button. Fills exactly `bodyHeight`, the height of the list it
/// replaces. Keys are handled by the search field (see `SearchFieldView`) and,
/// while typing an "Other" answer, by the text field in the option row.
struct AnswerCardView: View {
    @ObservedObject var answer: AnswerCardModel
    let bodyHeight: CGFloat
    /// The agent whose details were just copied (for the "Copied" feedback), and the copy action.
    var copiedAgentID: String?
    var onCopy: () -> Void = {}
    var onOpen: () -> Void = {}
    /// "‹ Back" (`AgentPanelChrome.backTarget`; nil in Focus mode).
    var onBack: (() -> Void)?

    var body: some View {
        if let card = answer.card {
            VStack(alignment: .leading, spacing: 0) {
                header(card)
                scrollingBody(card)
                bottomBar(card)
            }
            .frame(height: bodyHeight)
        }
    }

    // MARK: - Sections

    private func header(_ card: AnswerCard) -> some View {
        AgentCardHeader(
            label: card.label, projectName: card.projectName, agentID: card.agentID,
            copiedAgentID: copiedAgentID, onCopy: onCopy, onOpen: onOpen, onBack: onBack
        )
    }

    @ViewBuilder
    private func planLink(_ card: AnswerCard) -> some View {
        if let planFile = card.planFile {
            Button(action: { answer.openPlan() }) {
                Label("Likely plan: \(planFile.lastPathComponent)", systemImage: "doc.text")
                    .font(.avenir(size: 12))
                    .lineLimit(1)
            }
            .buttonStyle(.link)
            .help(planFile.path)
            .padding(.horizontal, 18)
            .padding(.bottom, 8)
        }
    }

    /// Everything between the header and the Send bar scrolls together, so a long
    /// question or long options are shown whole instead of being cut.
    private func scrollingBody(_ card: AnswerCard) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    LastMessageSection(message: card.message)
                    planLink(card)
                    // Where the ask starts: brought into view on open, so a long last message never
                    // hides the question and its options below the fold.
                    Color.clear.frame(height: 0).id(Self.askAnchor)
                    if let form = card.form {
                        AnswerFormView(answer: answer, form: form)
                    } else {
                        QuestionHeadingView(title: card.state.question.title, question: card.state.question.displayQuestion)
                        options(card)
                    }
                }
                .padding(.bottom, 8)
            }
            .onAppear { revealAsk(proxy) }
            .onChange(of: card.agentID) { revealAsk(proxy) }
            // The last message arrives after the card opens and pushes the ask down.
            .onChange(of: card.message) { revealAsk(proxy) }
            .onChange(of: card.state.highlightedPosition) {
                proxy.scrollTo(card.state.highlightedOption.index)
            }
            .onChange(of: card.state.phase) {
                proxy.scrollTo(card.state.highlightedOption.index)
            }
        }
    }

    private static let askAnchor = "answer-card-ask"

    /// The ask's start a third of the way down: the end of the last message stays above it for context.
    private func revealAsk(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async { proxy.scrollTo(Self.askAnchor, anchor: UnitPoint(x: 0, y: 0.3)) }
    }

    private func options(_ card: AnswerCard) -> some View {
        VStack(spacing: 2) {
            ForEach(Array(card.state.question.options.enumerated()), id: \.element.index) { position, option in
                AnswerOptionRowView(
                    option: option,
                    isMultiSelect: card.state.question.isMultiSelect,
                    isHighlighted: position == card.state.highlightedPosition,
                    isChecked: card.state.isChecked(option),
                    isTypingHere: option.isOther && card.state.phase == .typingOther,
                    typedTextNote: card.state.otherTextNote,
                    otherText: Binding(get: { card.state.otherText }, set: { answer.setOtherText($0) }),
                    onSubmitText: { answer.handle(.enter) },
                    onLeaveText: { answer.handle(.escape) },
                    onLeaveTextUp: { answer.handle(.leaveTypingUp) },
                    onLeaveTextDown: { answer.handle(.leaveTypingDown) }
                )
                .id(option.index)
                .onTapGesture { answer.clickOption(at: position) }
            }
        }
        .padding(.horizontal, 6)
    }

    @ViewBuilder
    private func bottomBar(_ card: AnswerCard) -> some View {
        if let form = card.form { formBottomBar(form) } else { singleBottomBar(card) }
    }

    /// Progress while the questions go out, the exact report when the batch stopped, else "N of M answered" and Submit.
    private func formBottomBar(_ form: AnswerFormState) -> some View {
        HStack(spacing: 10) {
            switch form.sendState {
            case .editing:
                Text("\(form.answeredCount) of \(form.form.questions.count) answered")
                    .font(.avenir(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Submit", action: { answer.pressSend() })
                    .buttonStyle(.agentBarGlass(prominent: true))
                    .disabled(!form.canSubmit)
                    .keepsColorWhenInactive()
            case .sending(let question):
                ProgressView().controlSize(.small)
                Text("Sending \(question + 1) of \(form.form.questions.count)…")
                    .font(.avenir(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            case .stopped:
                Text(form.report ?? "")
                    .font(.avenir(size: 11, weight: .medium))
                    .foregroundStyle(AgentBarColors.danger)
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                Button("Close", action: { answer.handle(.escape) })
                    .buttonStyle(.agentBarGlass())
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .frame(minHeight: AgentPanelMetrics.answerBottomBarHeight)
        .background(AgentBarColors.raised)
    }

    private func singleBottomBar(_ card: AnswerCard) -> some View {
        HStack(spacing: 10) {
            if let errorText = card.state.errorText {
                Text(errorText)
                    .font(.avenir(size: 11, weight: .medium))
                    .foregroundStyle(AgentBarColors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(sendTitle(card.state.question), action: { answer.pressSend() })
                .buttonStyle(.agentBarGlass(prominent: true))
                .keepsColorWhenInactive()
                .disabled(card.state.readyChoice == nil)
        }
        .padding(.horizontal, 18)
        .frame(minHeight: AgentPanelMetrics.answerBottomBarHeight)
        .background(AgentBarColors.raised)
    }

    private func sendTitle(_ question: AnswerableQuestion) -> String {
        question.isMultiSelect ? "Submit" : "Send"
    }
}

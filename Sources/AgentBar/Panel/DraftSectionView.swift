import SwiftUI

/// A "typing" row's unsent draft, IN PLACE of the message card's text box: the draft in an editable box,
/// its notes (collapsed paste, cut-off read, running turn), then Submit draft (primary) and Replace & send.
/// A "suggested" row shows Claude's suggestion the same way: "Suggested by Claude", Send suggestion (primary)
/// and Edit & send. Renders `DraftCard` (every word comes from it); every press goes through `DraftCardModel`
/// (one at a time, never retried).
struct DraftSectionView: View {
    @ObservedObject var model: DraftCardModel
    var onLeave: () -> Void = {}
    /// Focus mode's large type; nil = the panel card.
    var fontSize: CGFloat?

    var body: some View {
        if let card = model.card {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    DraftKindChipView(suggested: card.isSuggestion)
                    Text(card.headerText)
                        .font(.avenir(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                MultiLineAnswerField(
                    text: Binding(get: { card.editedText }, set: { model.edit($0) }),
                    onSubmit: { model.pressReplace() },
                    onLeave: onLeave,
                    fontSize: fontSize
                )
                .frame(minHeight: 60, maxHeight: 160)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(AgentBarColors.input))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(AgentBarColors.inputBorder))
                .disabled(!card.canEdit)
                ForEach(card.notes, id: \.self) { note in
                    Text(note)
                        .font(.avenir(size: 11, weight: .medium))
                        .foregroundStyle(WarningTextColor.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    status(card)
                    Spacer(minLength: 0)
                    Button(card.replaceTitle) { model.pressReplace() }
                        .buttonStyle(.agentBarGlass(size: .compact))
                        .disabled(!model.canReplace)
                        .help(card.replaceHelp)
                        .lineLimit(1)
                    Button(card.submitTitle) { model.pressSubmit() }
                        .buttonStyle(.agentBarGlass(prominent: true, size: .compact))
                        .disabled(!model.canSubmit)
                        .help(card.submitHelp)
                        .lineLimit(1)
                }
                .frame(minHeight: AgentBarControlSize.compact.height)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private func status(_ card: DraftCard) -> some View {
        switch card.phase {
        case .sending:
            ProgressView().controlSize(.small)
            Text(card.sendingText)
                .font(.avenir(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        case .sent:
            Text(card.sentText)
                .font(.avenir(size: 11, weight: .medium))
                .foregroundStyle(AgentBarColors.run)
        case .failed(let error):
            Text(error)
                .font(.avenir(size: 11, weight: .medium))
                .foregroundStyle(AgentBarColors.danger)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        case .idle:
            EmptyView()
        }
    }
}

/// The row's draft-kind chip: "Typing" (unsent text the owner typed, Needs you) or "Suggested" (Claude's suggested
/// next message, the Suggested group).
struct DraftKindChipView: View {
    let suggested: Bool

    var body: some View {
        if suggested { SuggestedChipView() } else { TypingChipView() }
    }
}

/// The "Typing" status chip: a row whose input box holds unsent text (Needs you › Typing). Same tinted
/// look as the row's other status badges (`CommandBarBadge`), with the keyboard symbol for its dot.
struct TypingChipView: View {
    static let text = DraftCard.draftChipText

    var body: some View {
        DraftChip(
            symbol: "keyboard", text: Self.text, foreground: AgentBarColors.need, background: AgentBarColors.needBg,
            accessibility: "Typing: unsent draft"
        )
    }
}

/// The "Suggested" chip: Claude left a suggested next message in an idle pane's empty box (Suggested). An offer,
/// not a question: the calm `ask` tint, never the red `need`.
struct SuggestedChipView: View {
    static let text = DraftCard.suggestionChipText

    var body: some View {
        DraftChip(
            symbol: "sparkles", text: Self.text, foreground: AgentBarColors.ask, background: AgentBarColors.askBg,
            accessibility: "Suggested by Claude"
        )
    }
}

/// The shared chip look (`CommandBarBadge`'s size and capsule), with an SF Symbol for its dot.
private struct DraftChip: View {
    let symbol: String
    let text: String
    let foreground: Color
    let background: Color
    let accessibility: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .imageScale(.small)
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(foreground)
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(Capsule().fill(background))
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibility)
    }
}

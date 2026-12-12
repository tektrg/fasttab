import SwiftUI

/// A "typing" row's unsent draft, IN PLACE of the message card's text box: the draft in an editable box,
/// its notes (collapsed paste, cut-off read, running turn), then Submit draft (primary) and Replace & send.
/// Renders `DraftCard`; every press goes through `DraftCardModel` (one at a time, never retried).
struct DraftSectionView: View {
    @ObservedObject var model: DraftCardModel
    var onLeave: () -> Void = {}
    /// Focus mode's large type; nil = the panel card.
    var fontSize: CGFloat?

    var body: some View {
        if let card = model.card {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    TypingChipView()
                    Text("Unsent draft in the terminal's input box")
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
                    Button("Replace & send") { model.pressReplace() }
                        .buttonStyle(.agentBarGlass(size: .compact))
                        .disabled(!model.canReplace)
                        .help("Clear the terminal's input box and send the text above (↩)")
                        .lineLimit(1)
                    Button("Submit draft") { model.pressSubmit() }
                        .buttonStyle(.agentBarGlass(prominent: true, size: .compact))
                        .disabled(!model.canSubmit)
                        .help("Press Enter on the draft as it is in the terminal")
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
            Text(DraftCardModel.sendingText)
                .font(.avenir(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        case .sent:
            Text(DraftCardModel.sentText)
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

/// The "Typing" status chip: a row whose input box holds unsent text (Needs you › Typing). Same tinted
/// look as the row's other status badges (`CommandBarBadge`), with the keyboard symbol for its dot.
struct TypingChipView: View {
    static let text = "Typing"

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "keyboard")
                .imageScale(.small)
            Text(Self.text)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(AgentBarColors.need)
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(Capsule().fill(AgentBarColors.needBg))
        .lineLimit(1)
        .fixedSize()
        .accessibilityLabel("Typing: unsent draft")
    }
}

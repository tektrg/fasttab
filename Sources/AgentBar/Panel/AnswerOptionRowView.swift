import IndieCommandBar
import SwiftUI

/// One option of the question: its number (the key that picks it), label and
/// description; a tick box in a multi-select; the text field on the free-text
/// row while the user types.
struct AnswerOptionRowView: View {
    @Environment(\.commandBarTheme) private var theme
    let option: AnswerableQuestion.Option
    let isMultiSelect: Bool
    let isHighlighted: Bool
    let isChecked: Bool
    let isTypingHere: Bool
    /// A tick box or radio dot drawn for every row (the multi-question form); nil keeps the single card's look.
    var choiceMarker: ChoiceMarker?
    /// What sending will change about the typed text (line breaks), when it will.
    var typedTextNote: String?
    @Binding var otherText: String
    let onSubmitText: () -> Void
    let onLeaveText: () -> Void
    /// ↑ / ↓ in the text field with the caret on its first / last line.
    var onLeaveTextUp: () -> Void = {}
    var onLeaveTextDown: () -> Void = {}

    enum ChoiceMarker { case checkbox, radio }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if choiceMarker == nil {   // the form is answered by clicking: no number keys to advertise
                Text("\(option.index)")
                    .font(.avenir(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.10)))
            }
            if let choiceMarker {
                marker(choiceMarker)
            } else if isMultiSelect && !option.isOther {
                marker(.checkbox)
            }
            VStack(alignment: .leading, spacing: 2) {
                if isTypingHere {
                    textField
                } else {
                    Text(option.label)
                        .font(.avenir(size: 13, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !option.description.isEmpty && !isTypingHere {
                    Text(option.description)
                        .font(.avenir(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if isTypingHere, let typedTextNote {
                    Text(typedTextNote)
                        .font(.avenir(size: 10))
                        .foregroundStyle(.secondary)
                }
                if isTypingHere && isMultiSelect {
                    Text("Sends only this text; ticked options are not sent with it.")
                        .font(.avenir(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        // A neutral selection inside cards: an accent tint behind the text read poorly with warm accents.
        .background(RoundedRectangle(cornerRadius: 8).fill(isHighlighted ? Self.selectionFill : .clear))
        .modifier(OptionGlass(isOn: !isTypingHere))
        .contentShape(Rectangle())
    }

    private func marker(_ kind: ChoiceMarker) -> some View {
        let symbol = switch kind {
        case .checkbox: isChecked ? "checkmark.square.fill" : "square"
        case .radio: isChecked ? "largecircle.fill.circle" : "circle"
        }
        return Image(systemName: symbol).foregroundStyle(isChecked ? theme.accentColor : .secondary)
    }

    /// Return sends; Shift+Return adds a line.
    private var textField: some View {
        MultiLineAnswerField(
            text: $otherText, onSubmit: onSubmitText, onLeave: onLeaveText,
            onLeaveUp: onLeaveTextUp, onLeaveDown: onLeaveTextDown
        )
            .frame(height: Self.textHeight)
            .overlay(alignment: .topLeading) {
                if otherText.isEmpty {
                    Text("Type your answer (⇧↩ for a new line)")
                        .font(.avenir(size: 13))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 2)
                        .allowsHitTesting(false)
                }
            }
    }

    /// The selected option's backing: the label colour at low opacity, so it keeps contrast in light
    /// and dark whatever the accent is.
    static let selectionFill = Color.primary.opacity(0.10)

    /// About three lines; longer text scrolls inside.
    static let textHeight: CGFloat = 52
}

/// An answer option is a button: glass (indie-design: glass on controls). While the user types in it,
/// it is a text box and stays solid.
private struct OptionGlass: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn { content.agentBarGlass(shape: .rounded(8)) } else { content }
    }
}

import SwiftUI

/// The "agent's latest message" block of a card: a fixed "Last message" title, then the whole message,
/// always shown (owner 2026-12-04: no expand/collapse). It grows to its full height with no inner scroll;
/// the card's own scroll view holds it.
struct LastMessageSection: View {
    let message: AnswerCard.Message

    static let titleRowHeight: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Last message")
                .font(.avenir(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 18)
                .frame(height: Self.titleRowHeight, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        switch message {
        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Reading the agent's last message…")
                    .lineLimit(1)
            }
            .font(.avenir(size: 12))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 18)
            .padding(.bottom, 8)
        case .text(let text):
            LastMessageView(text: text, showsTitle: false)
        case .none:
            Text("The agent hasn't said anything yet.")
                .font(.avenir(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 18)
                .padding(.bottom, 8)
        }
    }
}

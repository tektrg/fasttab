import SwiftUI
import IndieCommandBar

/// The newest routed message a row is still holding (see `AgentPanelModel.routedNotesByAgentID`).
/// Same shape as `UnpushedBadgeView` — a small capsule that fits the row's fixed height, older
/// notes riding along as a "+N" and the tooltip; the ✕ is the only way one goes away.
/// Its glyph is the inbox tray (a note delivered to the agent), never `pin.fill`: that marks a pinned agent (`PinGlyph`).
struct RoutedNoteBadgeView: View {
    @Environment(\.commandBarTheme) private var theme
    let notes: [RoutedNote]
    var onClear: (UUID) -> Void = { _ in }

    var body: some View {
        if let newest = notes.first {
            HStack(spacing: 4) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.avenir(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(newest.text)
                    .font(.avenir(size: 10, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if notes.count > 1 {
                    Text("+\(notes.count - 1)")
                        .font(.avenir(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                Button { onClear(newest.id) } label: {
                    Image(systemName: "xmark")
                        .font(.avenir(size: 8, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear note")
                .help("Clear note")
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(theme.accentColor.opacity(0.15)))
            .frame(maxWidth: 160, alignment: .trailing)
            .help(notes.map(\.text).joined(separator: "\n\n"))
        }
    }
}

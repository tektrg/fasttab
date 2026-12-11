import SwiftUI

/// The pin glyph after a pinned agent's name (its Pinned row and its own row). `pin.fill` means a pinned
/// agent only; a Parklet note routed to a session shows a tray (`RoutedNoteBadgeView`).
struct PinGlyph: View {
    var body: some View {
        Image(systemName: "pin.fill")
            .font(.avenir(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .help("Pinned")
            .accessibilityLabel("Pinned")
    }
}

/// A pin whose session is not running (gone, or ended with no pane): dimmed like an ended row, never
/// selectable (nothing to focus), and its Unpin button always shows, since the row never reveals a ⋯ menu.
/// Same as the web's Not running pinned row (`PinnedSection.tsx`).
struct PinnedOffRowView: View {
    let entry: PinnedEntry
    let onUnpin: () -> Void

    private var name: String { entry.agent?.label ?? entry.pin.name }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Circle()
                    .fill(AgentBarColors.ended)
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(name)
                            .font(.avenir(size: 14, weight: .semibold))
                            .lineLimit(1)
                        PinGlyph()
                    }
                    Text(AgentPins.notRunningText(entry.pin))
                        .font(.avenir(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .opacity(0.55)
            Spacer(minLength: 8)
            RowActionButtonView(
                spec: RowButtonSpec(button: .unpin, disabledReason: nil, hint: "Remove from Pinned"),
                state: nil, isHighlighted: false, onPress: onUnpin
            )
            .accessibilityLabel("Unpin \(name)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
        .frame(minHeight: AgentPanelMetrics.rowHeight)
        .padding(.horizontal, 10)
        .contentShape(Rectangle())
    }
}

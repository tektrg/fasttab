import SwiftUI
import IndieCommandBar

/// The persona confirm row's machine choice, e.g. `[Pro] [Air]` — the selected one filled
/// (`PersonaPick.machineChips` / `machineID`; Up/Down move it). Sized to the 20pt routing row
/// (`AgentPanelMetrics.routingRowHeight`): never taller, so the panel's fixed height budget holds.
struct PersonaMachineChips: View {
    @Environment(\.commandBarTheme) private var theme
    @Environment(\.agentBarOnAccent) private var onAccent
    let chips: [PersonaMachine]
    let selectedID: String?

    var body: some View {
        if !chips.isEmpty {
            HStack(spacing: 4) {
                ForEach(chips, id: \.id) { chip in
                    let isSelected = chip.id == selectedID
                    Text(chip.label)
                        .font(.avenir(size: 11, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? onAccent : Color.secondary)
                        .padding(.horizontal, 7)
                        .frame(height: 16)
                        .background(Capsule().fill(isSelected ? theme.accentColor : Color.secondary.opacity(0.15)))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .fixedSize()
        }
    }
}

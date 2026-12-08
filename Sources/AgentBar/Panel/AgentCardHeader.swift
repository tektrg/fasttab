import SwiftUI

/// The top line of a card: which agent (name, project) and the Copy button.
struct AgentCardHeader: View {
    let label: String
    let projectName: String?
    let agentID: String
    /// The agent whose details were just copied (for the "Copied" feedback), and the copy action.
    var copiedAgentID: String?
    var onCopy: () -> Void = {}
    var onOpen: () -> Void = {}
    /// The panel's "‹ Back" (nil in Focus mode and the corner card).
    var onBack: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            if let onBack { DetailBackButton(action: onBack) }
            Text(label)
                .font(.avenir(size: 14, weight: .semibold))
                .lineLimit(1)
            if let projectName {
                Text(projectName)
                    .font(.avenir(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            OpenAgentButton(onOpen: onOpen)
            CopyIdentityButton(isCopied: copiedAgentID == agentID, showsLabel: true, onCopy: onCopy)
        }
        .padding(.horizontal, 18)
        .frame(height: AgentPanelMetrics.answerHeaderHeight)
    }
}

/// "‹ Back" at the start of a detail screen's header (cards, peek): back to the list, same as Esc.
/// Never focusable: the hidden search box keeps the keyboard (`AgentPanelChrome`).
struct DetailBackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Back", systemImage: "chevron.left")
                .font(.avenir(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.agentBarGlass(padding: AgentBarGlassButtonStyle.smallPadding))
        .focusable(false)
        .help("Back to the list (Esc)")
        .accessibilityLabel("Back to the list")
    }
}

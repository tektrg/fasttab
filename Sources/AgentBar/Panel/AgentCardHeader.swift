import SwiftUI

/// The top line of a card: which agent (name, project) and the Copy button.
struct AgentCardHeader: View {
    /// Between icon buttons of one group (open / copy here; expand / ✕ on the corner card's bar).
    static let iconSpacing: CGFloat = 4

    let label: String
    let projectName: String?
    let agentID: String
    /// The agent whose details were just copied (for the "Copied" feedback), and the copy action.
    var copiedAgentID: String?
    var onCopy: () -> Void = {}
    var onOpen: () -> Void = {}
    /// "‹ Back" (`AgentPanelChrome.backTarget`; nil in Focus mode).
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
            // Appears only after a copy, left of the icons: never reserves room (it used to leave a
            // wide gap between open and copy).
            if copiedAgentID == agentID {
                Text("Copied")
                    .font(.avenir(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
            HStack(spacing: Self.iconSpacing) {
                OpenAgentButton(onOpen: onOpen)
                CopyIdentityButton(isCopied: copiedAgentID == agentID, onCopy: onCopy)
            }
        }
        .animation(.easeOut(duration: 0.35), value: copiedAgentID == agentID)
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
        .buttonStyle(.agentBarGlass(size: .compact))
        .focusable(false)
        .help("Back to the list (Esc)")
        .accessibilityLabel("Back to the list")
    }
}

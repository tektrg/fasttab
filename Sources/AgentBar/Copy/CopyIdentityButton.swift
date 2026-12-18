import SwiftUI

/// A small "copy this agent's name and pane ID" button. After a copy the icon turns into a
/// check and fades back on its own (a card header adds a "Copied" label, `AgentCardHeader`).
struct CopyIdentityButton: View {
    let isCopied: Bool
    let onCopy: () -> Void

    var body: some View {
        Button(action: onCopy) {
            Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                .font(.avenir(size: 11))
                .foregroundStyle(isCopied ? AgentBarColors.run : .secondary)
                .frame(width: 16, height: 16)
        }
        .buttonStyle(.agentBarGlassIcon)
        .help("Copy agent name, pane ID and folder")
        .accessibilityLabel("Copy agent details")
        .animation(.easeOut(duration: 0.35), value: isCopied)
    }
}

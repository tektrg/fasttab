import SwiftUI

/// A small "bring this agent to front" button, shown next to `CopyIdentityButton` on a card header.
struct OpenAgentButton: View {
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            Image(systemName: "arrow.up.forward.app")
                .font(.avenir(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
        }
        .buttonStyle(.agentBarGlassIcon)
        .help("Open agent")
        .accessibilityLabel("Open agent")
    }
}

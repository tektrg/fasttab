import SwiftUI
import IndieCommandBar

/// Strip at the bottom of the panel, always present: key hints (or, in their
/// place, the orange shortcut-problem notice) and the settings button. Failure
/// notices are not drawn here but as `FooterNoticeView` above it. Height is `AgentPanelMetrics.footerHeight`.
struct PanelFooterView: View {
    let notice: PanelFooterNotice?
    var hintContext = PanelFooterHints.Context()
    let onOpenSettings: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            message
            Spacer(minLength: 0)
            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.avenir(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: AgentBarControlSize.compact.height, height: AgentBarControlSize.compact.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(CommandBarShellCommand.openSettings.keyboardShortcut)   // shared ⌘,
            .help("Settings (⌘,)")
            .accessibilityLabel("Open Settings")
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity)
        .frame(height: AgentPanelMetrics.footerHeight)
        .background(stripNotice?.tint.opacity(0.12) ?? Color.clear)
    }

    @ViewBuilder
    private var message: some View {
        if let stripNotice {
            Text(stripNotice.text)
                .font(.avenir(size: 11, weight: .medium))
                .foregroundStyle(stripNotice.textColor)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(stripNotice.text)
        } else {
            // Shared keycap hints, one line (the footer has a fixed height): too narrow → the
            // lowest-priority hints drop out (`KeyHintFit`), never a wrap.
            FittingKeyHints(items: PanelFooterHints.guidance(for: hintContext).tokens,
                            priority: { KeyHintFit.priority(ofGlyph: $0.glyph) }) { token in
                GuidanceTokenView(token: token)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Only the non-closable notice lives in the strip.
    private var stripNotice: PanelFooterNotice? {
        notice.flatMap { $0.isDismissible ? nil : $0 }
    }
}

extension PanelFooterNotice {
    var tint: Color {
        switch self {
        case .switchFailed, .actionFailed: AgentBarColors.danger
        case .hotkeyUnavailable, .warning: AgentBarColors.warn
        case .created: AgentBarColors.run
        }
    }

    /// The notice's words (status tokens, AA as small text on the panel).
    var textColor: Color {
        switch self {
        case .switchFailed, .actionFailed: AgentBarColors.danger
        case .hotkeyUnavailable, .warning: WarningTextColor.color
        case .created: AgentBarColors.run
        }
    }
}

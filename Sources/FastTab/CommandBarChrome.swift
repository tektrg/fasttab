import SwiftUI
import IndieCommandBar
import IndieUpdate

struct PermissionBanner: View {
    let icon: String
    let tint: Color
    let message: String
    let actionTitle: String
    var secondaryActionTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil
    var dismissAction: (() -> Void)? = nil
    let action: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)

            Text(message)
                .font(.caption)
                .lineLimit(2)

            Spacer(minLength: 8)

            if let secondaryActionTitle, let secondaryAction {
                Button(secondaryActionTitle, action: secondaryAction)
                    .controlSize(.small)
            }

            Button(actionTitle, action: action)
                .commandBarProminentButtonStyle()
                .controlSize(.small)
                .tint(tint)

            if let dismissAction {
                Button(action: dismissAction) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss")
                .help("Dismiss")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(CommandBarSurfaceBackground(cornerRadius: 12))
    }
}

/// Compact, elevated update pill shown on the bottom utility row alongside the
/// settings button. Clicking the body (outside the Update / dismiss buttons)
/// opens a popover with the full release notes.
struct UpdateBannerPill: View {
    let status: UpdateStatus
    let banner: UpdateBannerConfig
    let onPrimaryAction: () -> Void
    let onDismiss: () -> Void

    @State private var isReleaseNotesPresented = false
    @State private var isHoveringBody = false

    private var releaseNotesInfo: (version: String, notes: String?)? {
        switch status {
        case .available(let version, let notes):
            return (version, notes)
        case .readyToRestart(let version):
            return (version, nil)
        default:
            return nil
        }
    }

    private var canOpenReleaseNotes: Bool {
        if case .available = status { return true }
        return false
    }

    private var displayTitle: String {
        if case .available(let version, _) = status {
            return "\(UpdateService.appName) \(version) is out"
        }
        return banner.message
    }

    var body: some View {
        HStack(spacing: 6) {
            bodyButton

            Button(banner.actionTitle, action: onPrimaryAction)
                .commandBarProminentButtonStyle()
                .controlSize(.mini)
                .tint(banner.tint)

            if banner.dismissable {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(3)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss")
                .help("Dismiss")
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 7)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    banner.tint.opacity(isHoveringBody ? 0.22 : 0.14),
                                    Color.purple.opacity(isHoveringBody ? 0.14 : 0.08)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                )
        }
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            banner.tint.opacity(isHoveringBody ? 0.75 : 0.5),
                            Color.purple.opacity(isHoveringBody ? 0.55 : 0.35),
                            banner.tint.opacity(0.25)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
        .shadow(color: banner.tint.opacity(0.18), radius: 6, y: 2)
        .popover(isPresented: $isReleaseNotesPresented, arrowEdge: .top) {
            releaseNotesPopover
        }
    }

    @ViewBuilder
    private var bodyButton: some View {
        let content = HStack(spacing: 6) {
            Image(systemName: canOpenReleaseNotes ? "sparkles" : banner.icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(banner.tint)
                .frame(width: 20, height: 20)
                .background(
                    Circle()
                        .fill(banner.tint.opacity(0.18))
                )

            Text(displayTitle)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            if canOpenReleaseNotes {
                Text("What's new")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(banner.tint)
                    .lineLimit(1)
                    .fixedSize()
            }

            Spacer(minLength: 4)
        }
        .contentShape(Rectangle())

        if canOpenReleaseNotes {
            Button {
                isReleaseNotesPresented.toggle()
            } label: {
                content
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isHoveringBody = hovering
                if hovering {
                    NSCursor.pointingHand.push()
                } else {
                    NSCursor.pop()
                }
            }
            .help("Click to view release notes")
        } else {
            content
                .help(banner.message)
        }
    }

    private var releaseNotesPopover: some View {
        let version = releaseNotesInfo?.version ?? ""
        let notes = releaseNotesInfo?.notes?.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(banner.tint)
                    .frame(width: 26, height: 26)
                    .background(
                        Circle()
                            .fill(banner.tint.opacity(0.16))
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text("What's New in \(UpdateService.appName)")
                        .font(.headline)
                    if !version.isEmpty {
                        Text("Version \(version)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()
            }

            Divider()

            ScrollView {
                Text(notes?.isEmpty == false ? notes! : "Bug fixes and improvements.")
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 220)

            HStack {
                Spacer()
                Button("Close") {
                    isReleaseNotesPresented = false
                }
                .controlSize(.small)

                Button(banner.actionTitle) {
                    isReleaseNotesPresented = false
                    onPrimaryAction()
                }
                .commandBarProminentButtonStyle()
                .controlSize(.small)
                .tint(banner.tint)
            }
        }
        .padding(14)
        .frame(width: 320)
    }
}

/// One-time celebratory pill shown after an update finishes and relaunches,
/// offering a "See what's new" button that opens the release notes popover.
struct PostUpdateWhatsNewPill: View {
    let banner: PostUpdateBanner
    let onMarkSeen: () -> Void

    @State private var isReleaseNotesPresented = false
    @State private var isHoveringBody = false

    private let tint: Color = .green

    var body: some View {
        HStack(spacing: 6) {
            Button {
                isReleaseNotesPresented = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 20, height: 20)
                        .background(
                            Circle()
                                .fill(tint.opacity(0.18))
                        )

                    Text("Updated to \(banner.version)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isHoveringBody = hovering
                if hovering {
                    NSCursor.pointingHand.push()
                } else {
                    NSCursor.pop()
                }
            }
            .help("Click to see what's new")

            Button("See what's new") {
                isReleaseNotesPresented = true
            }
            .commandBarProminentButtonStyle()
            .controlSize(.mini)
            .tint(tint)

            Button(action: onMarkSeen) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .padding(3)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Dismiss")
            .help("Dismiss")
        }
        .padding(.leading, 8)
        .padding(.trailing, 7)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    tint.opacity(isHoveringBody ? 0.22 : 0.14),
                                    Color.teal.opacity(isHoveringBody ? 0.14 : 0.08)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                )
        }
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            tint.opacity(isHoveringBody ? 0.75 : 0.5),
                            Color.teal.opacity(isHoveringBody ? 0.55 : 0.35),
                            tint.opacity(0.25)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
        .shadow(color: tint.opacity(0.18), radius: 6, y: 2)
        .popover(isPresented: $isReleaseNotesPresented, arrowEdge: .top) {
            releaseNotesPopover
        }
        .onChange(of: isReleaseNotesPresented) { wasPresented, isPresented in
            if wasPresented && !isPresented {
                onMarkSeen()
            }
        }
    }

    private var releaseNotesPopover: some View {
        let notes = banner.releaseNotes?.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 26, height: 26)
                    .background(
                        Circle()
                            .fill(tint.opacity(0.16))
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text("What's New in \(UpdateService.appName)")
                        .font(.headline)
                    Text("Version \(banner.version)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }

            Divider()

            ScrollView {
                Text(notes?.isEmpty == false ? notes! : "\(UpdateService.appName) has been updated to version \(banner.version).")
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 220)

            HStack {
                Spacer()
                Button("Done") {
                    isReleaseNotesPresented = false
                }
                .commandBarProminentButtonStyle()
                .controlSize(.small)
                .tint(tint)
            }
        }
        .padding(14)
        .frame(width: 320)
    }
}

struct SearchHeader: View {
    @Binding var searchText: String
    @FocusState.Binding var isSearchFocused: Bool
    let scopeChips: [ScopeChip]
    /// Non-nil while alias mode is active — rendered as a badge between the
    /// scope chips and the caret, the way a browser address bar shows the
    /// search engine you tabbed into.
    let activeAlias: SearchAlias?
    let onRemoveAlias: () -> Void
    let focusedChipID: UUID?
    let onRemoveChip: (ScopeChip) -> Void
    let onFocusChip: (ScopeChip) -> Void
    let onBackspaceAtEmpty: () -> Void
    let onLeftArrowAtEmpty: () -> Void
    let onUpArrow: () -> Void
    let onDownArrow: () -> Void
    /// The view switcher: one tab per page in swipe order (Recents/search,
    /// Stack, custom views, "＋ New View") — the same destinations as swiping
    /// horizontally or ⌘1…⌘9. The active tab wears the accent pill (the full
    /// search box for Recents, otherwise icon plus name); inactive tabs are
    /// just icons. The pill slides between tabs on switch. See
    /// `CommandBarViewTabStrip`.
    let activeView: CommandBarView
    let viewTabs: [CommandBarViewTab]
    let onSelectView: (CommandBarView) -> Void
    let onEditView: (UUID) -> Void
    let onDeleteView: (UUID) -> Void

    @Namespace private var tabHighlight

    private func selectTab(_ id: String) {
        if let view = CommandBarView(rawValue: id) { onSelectView(view) }
    }

    private func runTabMenuAction(_ tab: CommandBarViewTab, _ action: CommandBarRowAction) {
        guard let id = tab.view?.customID else { return }
        switch action.id {
        case FastTabViewMenu.editID: onEditView(id)
        case FastTabViewMenu.deleteID: onDeleteView(id)
        default: break
        }
    }

    var body: some View {
        CommandBarSearchHeaderFrame {
            if activeView == .recents {
                searchTab
                CommandBarViewTabStrip(
                    tabs: viewTabs.filter { $0.view != .recents },
                    activeID: activeView.rawValue,
                    highlight: tabHighlight,
                    onSelect: selectTab,
                    contextActions: FastTabViewMenu.actions(for:),
                    onContextAction: runTabMenuAction,
                    capsInlineIcons: true
                )
            } else {
                CommandBarViewTabStrip(
                    tabs: viewTabs,
                    activeID: activeView.rawValue,
                    highlight: tabHighlight,
                    onSelect: selectTab,
                    contextActions: FastTabViewMenu.actions(for:),
                    onContextAction: runTabMenuAction,
                    capsInlineIcons: false
                )
            }
        }
    }

    /// Active search tab: IndieCommandBar's search pill with Fast Tab's scope
    /// chips and alias badge inside.
    private var searchTab: some View {
        CommandBarSearchPill(
            text: $searchText,
            isFocused: $isSearchFocused,
            placeholder: searchFieldPlaceholder,
            highlight: tabHighlight,
            onUpArrow: onUpArrow,
            onDownArrow: onDownArrow,
            onLeftArrowAtEmpty: {
                guard !scopeChips.isEmpty else { return false }
                onLeftArrowAtEmpty()
                return true
            },
            onBackspaceAtEmpty: {
                guard !scopeChips.isEmpty else { return false }
                onBackspaceAtEmpty()
                return true
            }
        ) {
            CommandBarScopeChipsRow(
                chips: scopeChips.map { CommandBarScopeChip(id: $0.id, title: $0.displayLabel) },
                focusedChipID: focusedChipID,
                onRemove: { id in scopeChips.first { $0.id == id }.map(onRemoveChip) },
                onFocusChip: { id in scopeChips.first { $0.id == id }.map(onFocusChip) }
            )

            if let activeAlias {
                SearchAliasBadge(alias: activeAlias, onRemove: onRemoveAlias)
            }
        }
    }

    /// In alias mode the placeholder names the destination, so an empty input
    /// still says where Enter would take you.
    private var searchFieldPlaceholder: String {
        if let activeAlias { return "Search \(activeAlias.displayName)…" }
        return scopeChips.isEmpty ? "Search tabs, bookmarks, history…" : ""
    }
}

private struct SearchAliasBadge: View {
    @Environment(\.commandBarTheme) private var theme
    let alias: SearchAlias
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(alias.displayName)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Leave \(alias.displayName) search")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule().fill(theme.accentColor.opacity(0.18))
        )
        .overlay(
            Capsule().strokeBorder(theme.accentColor.opacity(0.32), lineWidth: 1)
        )
        .fixedSize()
    }
}

/// Fast Tab's appearance preference keys. The first three are Fast Tab's copy of the shared
/// appearance model (IndieCommandBar `CommandBarAppearanceSettings`, keys `.fastTab`, names unchanged).
extension CommandBarAppearanceKeys {
    /// Fast Tab's keys. The first three predate the shared model and keep their old
    /// names so stored choices survive (pinned by `AppearanceSettingsMigrationTests`).
    /// `.rowLimit` is the retired "Quick-open items" setting: still loaded and saved by the
    /// shared model under its old name, read by nothing (every open lists every tab).
    static let fastTab = CommandBarAppearanceKeys(prefix: "FastTab", renamed: [
        .background: "FastTab.appearance.outerGlassPanel",
        .rowLimit: "FastTab.appearance.quickOpenItemLimit",
    ])
}

enum CommandBarAppearance {
    static let keys = CommandBarAppearanceKeys.fastTab
    static let outerPanelKey = keys.background
    static let resultRowStyleKey = keys.rowStyle
    /// Accent colour (slice 8c). Missing = `.system`, the look before the setting existed.
    static let accentKey = keys.accent
    static let placementKey = keys.placement
    /// Position when opened by shortcut / menu bar: an edge or corner name, empty = floating at
    /// `placementKey`, or "followMouse". Hover opens ignore it (they use the hover spot's own anchor).
    static let edgeAnchorKey = keys.edgeAnchor
    /// Fast Tab's defaults: background on, Minimal rows, shortcut position = Notch (what the bar
    /// looked like for the default hover spot). No Size picker: the bar sizes itself. `rowLimit` is unused (no row cap).
    static let standard = CommandBarAppearanceSettings(background: true, rowStyle: .minimal, rowLimit: 5, edgeAnchor: .notch)

    /// Settings › Appearance through the shared section: Accent, Position when opened by shortcut
    /// (Follow the mouse, an edge or corner, or a floating spot), Background, Result rows. No Size picker (the
    /// bar sizes itself) and no row count (every open lists every tab).
    static let options = CommandBarAppearanceOptions(
        offersFitsContent: false, offersEdgeAnchors: true, offersRowLimit: false,
        rowLimitRange: CommandBarLayout.minQuickOpenItemLimit...CommandBarLayout.maxQuickOpenItemLimit,
        followMouseTitle: "Follow the mouse"
    )

    static func load(from defaults: UserDefaults = .standard) -> CommandBarAppearanceSettings {
        CommandBarAppearanceSettings.load(
            from: defaults, keys: keys, fallback: standard,
            rowLimitRange: CommandBarLayout.minQuickOpenItemLimit...CommandBarLayout.maxQuickOpenItemLimit
        )
    }
    static let menuBarIconVisibleKey = "FastTab.appearance.showMenuBarIcon"
    static let helperPanelVisibleKey = "FastTab.appearance.showHelperPanel"
    static let guideBarVisibleKey = "FastTab.appearance.showGuideBar"
}

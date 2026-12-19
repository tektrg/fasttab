import SwiftUI
import AppKit
import IndieCommandBar

/// A result row inside the shared swipe container. Fast Tab draws the row
/// (`ResultRowView`); `IndieCommandBar` handles offset, tail icon and removal.
struct SwipeableResultRow: View {
    let result: BrowserSearchResult
    let isSelected: Bool
    let faviconImage: NSImage?
    let showWindowName: Bool
    let showProfileName: Bool
    let pointerEdge: CommandBarSwipeEdge?
    let pointerOffset: CGFloat
    let keyboardEdge: CommandBarSwipeEdge?
    let isConfirmingRemoval: Bool
    let onHoverChange: (Bool) -> Void
    let onSelect: () -> Void
    let onCopy: () -> Void
    let onRemove: () -> Void
    var onPin: (() -> Void)? = nil
    /// FastTab List bridge (Read later / Move to Bookmarks); shown only when the row offers one.
    var onFastTabListBridge: (() -> Void)? = nil
    /// Other browsers available for "Open in Other Browser" on pinned tabs.
    var otherBrowserNames: [String] = []
    /// Called with the chosen browser name when the user picks "Open in Other Browser".
    var onOpenInOtherBrowser: ((String) -> Void)? = nil
    /// "Move Tab to New Window"; nil hides it (see `FastTabMoveToNewWindow.browser(for:)`).
    var onMoveToNewWindow: (() -> Void)? = nil

    @AppStorage(CommandBarAppearance.resultRowStyleKey) private var rowStyle: ResultRowStyle = .minimal

    var body: some View {
        CommandBarSwipeRow(
            pointerEdge: pointerEdge,
            pointerOffset: pointerOffset,
            keyboardEdge: keyboardEdge,
            isConfirmingRemoval: isConfirmingRemoval,
            iconSize: ResultSwipeMetrics.actionIconSize(for: rowStyle),
            action: FastTabSwipeActions.action(for:),
            onHoverChange: onHoverChange
        ) {
            ResultRowView(
                result: result,
                isSelected: isSelected,
                faviconImage: faviconImage,
                showWindowName: showWindowName,
                showProfileName: showProfileName,
                onSelect: onSelect,
                onCopy: onCopy,
                onRemove: onRemove,
                onPin: onPin,
                onFastTabListBridge: onFastTabListBridge,
                otherBrowserNames: otherBrowserNames,
                onOpenInOtherBrowser: onOpenInOtherBrowser,
                onMoveToNewWindow: onMoveToNewWindow
            )
        }
    }
}

private struct ResultRowView: View {
    @Environment(\.commandBarTheme) private var theme
    let result: BrowserSearchResult
    let isSelected: Bool
    let faviconImage: NSImage?
    let showWindowName: Bool
    let showProfileName: Bool
    let onSelect: () -> Void
    let onCopy: () -> Void
    let onRemove: () -> Void
    var onPin: (() -> Void)? = nil
    var onFastTabListBridge: (() -> Void)? = nil
    var otherBrowserNames: [String] = []
    var onOpenInOtherBrowser: ((String) -> Void)? = nil
    var onMoveToNewWindow: (() -> Void)? = nil

    @State private var isHovering = false
    @Environment(\.isCompactCommandBar) private var isCompact
    @AppStorage(CommandBarAppearance.resultRowStyleKey) private var rowStyle: ResultRowStyle = .minimal

    private var secondaryMetadata: [String] {
        result.secondaryMetadata(showWindowName: showWindowName, showProfileName: showProfileName)
    }

    private var isActionsVisible: Bool {
        CommandBarRowOverlayPolicy.isVisible(.hoverOrSelection, isHovering: isHovering, isSelected: isSelected)
    }

    /// Trailing clearance reserved while the action overlay is visible, so the
    /// minimal one-line title truncates before the buttons.
    ///
    /// Full style reserves nothing: its text fills the row and the overlay (solid, faded
    /// backdrop) covers it on hover. Reserving on hover re-wrapped the text and changed the
    /// row height; reserving always left a blank column beside every row.
    private var actionReserveWidth: CGFloat {
        CommandBarRowOverlayPolicy.reservedWidth(
            isVisible: isActionsVisible,
            isCompact: rowStyle == .minimal,
            buttonCount: 2,
            leadingFadeWidth: 0,
            trailingPadding: 0
        )
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                LeadingIconColumn(
                    browserName: result.browserName,
                    fallbackSymbol: result.isGhost ? "clock.arrow.circlepath" : result.type.symbolName,
                    faviconImage: faviconImage,
                    sourceType: result.type,
                    opacities: .init(rowDimming: result.type.dimmingOpacity, isGhost: result.isGhost)
                )
                .frame(maxHeight: .infinity, alignment: .top)

                Group {
                    if rowStyle == .minimal {
                        // Hover narrows the text, so ViewThatFits may drop the
                        // window chip (taller than plain text). Pin the height
                        // to the chip's so the row doesn't shrink on hover.
                        minimalContent
                            .frame(minHeight: windowTag != nil ? MetadataPill.height : nil)
                    } else {
                        fullContent
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
                .padding(.trailing, actionReserveWidth)
                .opacity(result.type.dimmingOpacity)

                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.vertical, rowStyle == .minimal ? 8 : 12)
        .overlay(alignment: .trailing) {
            RowActionOverlay(
                isSelected: isSelected,
                isHovering: isHovering,
                isVisible: isActionsVisible,
                leadingFadeWidth: 4,
                trailingPadding: 10
            ) {
                actionButtonCluster
            }
            .opacity(result.type.dimmingOpacity)
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? theme.accentColor.opacity(0.17) : (isHovering ? Color.primary.opacity(0.04) : Color.clear))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(isSelected ? theme.accentColor.opacity(0.3) : .clear, lineWidth: 1)
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .scaleEffect(isSelected ? 1.01 : 1)
        .animation(.spring(response: 0.24, dampingFraction: 0.88), value: isSelected)
        .onHover { hovering in
            isHovering = hovering
        }
    }

    /// Only pinned live tabs close into a ghost — everything else
    /// (unpinned tabs, sent links, bookmarks, history, and ghosts
    /// themselves) just closes/removes.
    private var closeActionTitle: String {
        switch result.type {
        case .tab:
            if result.isGhost { return "Delete Ghost Tab" }
            return result.isPinned ? "Close Tab (Keeps Ghost)" : "Close Tab"
        case .sent: return "Dismiss Link"
        case .bookmark: return "Delete Bookmark"
        case .history: return "Delete History Entry"
        case .fastTabList: return "Move to Trash"
        }
    }

    private var fastTabListBridge: FastTabListRowBridge? {
        onFastTabListBridge == nil ? nil : FastTabListRowBridge.forResult(result)
    }

    private var menuActions: [CommandBarRowAction] {
        FastTabRowMenu.actions(
            for: result,
            bridge: onFastTabListBridge == nil ? nil : fastTabListBridge,
            offersPin: onPin != nil,
            otherBrowsers: onOpenInOtherBrowser == nil ? [] : otherBrowserNames,
            offersMoveToNewWindow: onMoveToNewWindow != nil
        )
    }

    private func perform(_ action: CommandBarRowAction) {
        if let targetBrowser = FastTabRowMenu.otherBrowserName(from: action.id) {
            onOpenInOtherBrowser?(targetBrowser)
            return
        }
        switch action.id {
        case FastTabRowMenu.openID: onSelect()
        case FastTabRowMenu.listBridgeID: onFastTabListBridge?()
        case FastTabRowMenu.pinID: onPin?()
        case FastTabRowMenu.moveToNewWindowID: onMoveToNewWindow?()
        case CommandBarRowAction.copyID: onCopy()
        default: break
        }
    }

    @ViewBuilder
    private var actionButtonCluster: some View {
        RowActionMenu(actions: menuActions, font: .system(size: 11, weight: .semibold), style: .circle, onSelect: perform)
        RowCloseButton(
            keepsGhost: result.type == .tab && result.isPinned && !result.isGhost,
            help: closeActionTitle,
            action: onRemove
        )
    }

    @ViewBuilder
    private var fullContent: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                if result.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                if result.isPinnedAudibleTab || result.hasMediaIndicator {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }

                Group {
                    if isCompact {
                        Text(result.title)
                            .lineLimit(2)
                            .truncationMode(.tail)
                    } else {
                        HoverMarqueeText(result.title)
                    }
                }
                .font(.system(size: 13, weight: .regular, design: .default))
                .foregroundStyle(result.isDiscarded ? .tertiary : .primary)
                .fixedSize(horizontal: false, vertical: true)
            }

            // Wraps at the narrow edge-anchored width, where the type
            // glyph, pills, and URL can't share a single row.
            WrappingHStack(horizontalSpacing: 5, verticalSpacing: 4) {
                Image(systemName: result.type.symbolName)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)

                if let recency = result.relativeRecencyLabel {
                    MetadataPill(title: recency)
                }

                ForEach(secondaryMetadata, id: \.self) { metadata in
                    MetadataPill(title: metadata)
                }

                Text(result.secondaryBaseText)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
    }

    /// Which browser window (shown as its profile when known) the tab lives in, only when that's actually
    /// informative — several windows are open for the browser (the same
    /// signal Full mode uses to decide whether to show the window pill at
    /// all) and the tab has a real window name to show. Finder windows are
    /// excluded: their "window name" is just the folder name, already
    /// implied by the result's own title/path.
    private var windowTag: String? {
        guard showWindowName,
              result.type == .tab,
              result.browserName != "Finder",
              let windowName = result.windowName,
              !windowName.isEmpty else {
            return nil
        }
        // The profile (e.g. "Work") reads better than a page-title window name.
        if let profile = result.profileName, !profile.isEmpty { return profile }
        return windowName
    }

    /// Icon + title, single line. The window tag (if there are multiple
    /// windows open) and the URL/path's last segment are shown inline after
    /// the title when there's room — degrading from both, to just the
    /// window tag, to just the slug, to the title alone, whichever fits
    /// without truncating.
    @ViewBuilder
    private var minimalContent: some View {
        switch (windowTag, result.urlPathSlug) {
        case (let tag?, let slug?):
            ViewThatFits(in: .horizontal) {
                minimalLine(tag: tag, slug: slug)
                minimalLine(tag: tag)
                minimalLine(slug: slug)
                minimalTitle
            }
        case (let tag?, nil):
            ViewThatFits(in: .horizontal) {
                minimalLine(tag: tag)
                minimalTitle
            }
        case (nil, let slug?):
            ViewThatFits(in: .horizontal) {
                minimalLine(slug: slug)
                minimalTitle
            }
        case (nil, nil):
            minimalTitle
        }
    }

    private func minimalLine(tag: String? = nil, slug: String? = nil) -> some View {
        HStack(spacing: 6) {
            minimalTitle
                .layoutPriority(1)
            if let tag {
                MetadataPill(title: tag)
                    .fixedSize()
            }
            if let slug {
                Text("/\(slug)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .clipped()
    }

    private var minimalTitle: some View {
        HStack(spacing: 4) {
            if result.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            if result.isPinnedAudibleTab || result.hasMediaIndicator {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            HoverMarqueeText(result.title)
                .font(.system(size: 13, weight: .regular, design: .default))
                .foregroundStyle(result.isDiscarded ? .tertiary : .primary)
        }
        .clipped()
    }
}

private struct MetadataPill: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String

    /// caption2 line (~13pt) + 3pt vertical padding on each side.
    static let height: CGFloat = 19

    var body: some View {
        Text(title)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule(style: .continuous)
                    .fill(.regularMaterial)
                    .overlay(
                        Capsule(style: .continuous)
                            .fill(metadataPillTint)
                    )
            )
    }

    private var metadataPillTint: Color {
        colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.06)
    }
}

/// What the small circle at the bottom-right of a row's main icon shows
/// (owner decisions 2026-11-17): bookmark and history rows show where they
/// came from (grey bookmark / clock) instead of the browser logo; open tabs
/// and everything else keep the browser logo.
enum LeadingIconBadge: Equatable {
    case none
    case browser
    case bookmark
    case history

    /// `sourceType` nil = a caller that only draws open tabs (Stack).
    static func resolve(sourceType: BrowserResultType?, hasFavicon: Bool, hasBrowserIcon: Bool) -> LeadingIconBadge {
        switch sourceType {
        case .bookmark?, .history?:
            // No site icon and no browser icon: the main icon is already the
            // type's own symbol, so a badge would repeat it.
            guard hasFavicon || hasBrowserIcon else { return .none }
            return sourceType == .bookmark ? .bookmark : .history
        default:
            return hasFavicon ? .browser : .none
        }
    }

    var symbolName: String? {
        switch self {
        case .bookmark: return "bookmark.fill"
        case .history: return "clock.fill"
        case .none, .browser: return nil
        }
    }
}

/// Leading icon for a result row. When the result has a real favicon, it's
/// the main icon (top-left) and a small badge overlaps its bottom-right
/// corner: the browser's icon, or for bookmark/history rows the source
/// (`LeadingIconBadge`). When there's no favicon, the browser icon is the main
/// icon; bookmark/history rows still get their source badge on it.
struct LeadingIconColumn: View {
    static let iconSize: CGFloat = 16
    static let badgeHaloSize: CGFloat = 13
    static let badgeOffset: CGFloat = 4

    let browserName: String
    let fallbackSymbol: String
    let faviconImage: NSImage?
    /// The row's source; nil for callers that only draw open tabs.
    var sourceType: BrowserResultType? = nil
    var opacities = Opacities(rowDimming: 1, isGhost: false)

    /// Bookmark/history rows fade their site icon with the text, but the badge
    /// stays at full strength (owner 2026-11-17). A closed "ghost" tab fades both.
    struct Opacities: Equatable {
        let mainIcon: Double
        let badge: Double

        init(rowDimming: Double, isGhost: Bool) {
            let ghost = isGhost ? 0.6 : 1.0
            mainIcon = rowDimming * ghost
            badge = ghost
        }
    }

    private var badge: LeadingIconBadge {
        LeadingIconBadge.resolve(
            sourceType: sourceType,
            hasFavicon: faviconImage != nil,
            hasBrowserIcon: BrowserIconCache.icon(for: browserName, size: Self.iconSize) != nil
        )
    }

    var body: some View {
        LeadingResultIcon(browserName: browserName, fallbackSymbol: fallbackSymbol, faviconImage: faviconImage)
            .frame(width: Self.iconSize, height: Self.iconSize)
            .opacity(opacities.mainIcon)
            .overlay(alignment: .bottomTrailing) {
                let badge = badge
                if badge != .none {
                    Group {
                        if let symbol = badge.symbolName {
                            Image(systemName: symbol)
                                .font(.system(size: 7, weight: .bold))
                                .foregroundStyle(.secondary)
                        } else {
                            BrowserBadge(browserName: browserName, size: Self.badgeHaloSize - 3)
                        }
                    }
                    .frame(width: Self.badgeHaloSize, height: Self.badgeHaloSize)
                    .background(Circle().fill(.regularMaterial))
                    .opacity(opacities.badge)
                    .offset(x: Self.badgeOffset, y: Self.badgeOffset)
                }
            }
    }
}

struct BrowserBadge: View {
    let browserName: String
    var size: CGFloat = 14

    var body: some View {
        if let appIcon = BrowserIconCache.icon(for: browserName, size: size) {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            Image(systemName: "globe")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }
}

struct LeadingResultIcon: View {
    let browserName: String
    let fallbackSymbol: String
    let faviconImage: NSImage?

    var body: some View {
        if let faviconImage {
            Image(nsImage: faviconImage)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
        } else if let appIcon = BrowserIconCache.icon(for: browserName, size: 16) {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
        } else {
            Image(systemName: fallbackSymbol)
                .foregroundStyle(.secondary)
        }
    }
}

@MainActor
enum BrowserIconCache {
    private static let appPathByName: [String: String] = [
        "Google Chrome": "/Applications/Google Chrome.app",
        "Microsoft Edge": "/Applications/Microsoft Edge.app",
        "Brave Browser": "/Applications/Brave Browser.app",
        "Safari": "/Applications/Safari.app",
        "Finder": "/System/Library/CoreServices/Finder.app"
    ]

    private static var iconStore: [String: NSImage?] = [:]

    static func icon(for browserName: String, size: CGFloat) -> NSImage? {
        let key = "\(browserName)@\(Int(size))"
        if let cached = iconStore[key] { return cached }

        let resolvedPath: String? = {
            if let path = appPathByName[browserName], FileManager.default.fileExists(atPath: path) {
                return path
            }
            if let spec = ChromiumBrowserSpec.all.first(where: { $0.appName == browserName }),
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: spec.bundleIdentifier) {
                return url.path
            }
            if let plugin = FastTabPluginHost.enabledTabSourceBackends().first(where: { $0.appName == browserName }),
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: plugin.bundleIdentifier) {
                return url.path
            }
            let fallbackPath = "/Applications/\(browserName).app"
            return FileManager.default.fileExists(atPath: fallbackPath) ? fallbackPath : nil
        }()

        guard let appPath = resolvedPath else {
            iconStore[key] = .some(nil)
            return nil
        }

        let icon = NSWorkspace.shared.icon(forFile: appPath)
        let sized = icon.copy() as? NSImage ?? icon
        sized.size = NSSize(width: size, height: size)
        iconStore[key] = .some(sized)
        return sized
    }
}

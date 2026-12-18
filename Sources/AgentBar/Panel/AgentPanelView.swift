import AppKit
import SwiftUI
import IndieCommandBar

/// Panel content: the list or a status message, the optional stale-board note, then the search
/// field and the footer (a failure notice floats above it). Total height is dictated by
/// `AgentPanelMetrics`. Tab-tagged (`AgentPanelModel.taggedAgentID`): the list/status message and the
/// board note are both hidden — the target is already chosen (shown as a chip in the search field
/// itself), so there's nothing left to pick from, and showing it anyway would just be clutter.
///
/// `corner` set = the corner card (`Corner/`): the same panel, compact — a slim "Waiting for your
/// answer" bar (expand / ✕) instead of the page strip, only the open Answer/Review card as body, no
/// search field, no board note, no window-wide shortcuts.
struct AgentPanelView: View {
    /// The corner card's two extra actions, and its card body's height (the panel's dragged size,
    /// `CornerTabPlacement.cardSize`).
    struct CornerChrome {
        let onExpand: () -> Void
        let onDismiss: () -> Void
        var bodyHeight: CGFloat = AgentPanelMetrics.fullBodyHeight()
    }

    @ObservedObject var model: AgentPanelModel
    let onClose: () -> Void
    let onOpenSettings: () -> Void
    var corner: CornerChrome?

    private var bodyHeight: CGFloat {
        if let corner { return corner.bodyHeight }
        // The dragged height (`AgentPanelResize`), else "rows before scrolling".
        let maxListHeight = model.panelListHeight
        // A detail screen also takes the strip's and the search box's room (`AgentPanelChrome`).
        return model.isDetailScreen
            ? AgentPanelMetrics.detailBodyHeight(maxListHeight: maxListHeight)
            : AgentPanelMetrics.fullBodyHeight(maxListHeight: maxListHeight)
    }

    /// The cards' "‹ Back" (`AgentPanelChrome.backTarget`): the panel's list; on the corner card, the
    /// full panel on its list (the corner card goes away, as with expand).
    private var cardBack: (() -> Void)? {
        switch AgentPanelChrome.backTarget(isCorner: corner != nil) {
        case .panelList:
            let model = model
            return { model.backToList() }
        case .openPanelList:
            return corner?.onExpand
        }
    }

    private var chrome: AgentPanelChrome.Visible {
        AgentPanelChrome.visible(
            isDetail: model.isDetailScreen, isCorner: corner != nil, hasPageStrip: model.showsPageStrip,
            hasBoardNote: model.presentation.showsBoardNote && model.taggedAgentID == nil && model.newWorker?.isComposing != true
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // Search sits at the bottom, just above the footer: the panel is anchored to the screen's
            // bottom edge and grows upward (`AgentPanelPlacement`), so the box never moves as the list filters.
            VStack(spacing: 0) {
                if let corner {
                    CornerCardBar(chrome: corner)
                    Divider()
                }
                bodyContent
                // Hidden whenever the body collapses (`AgentPanelMetrics.height(isComposing:)`).
                if chrome.boardNote {
                    BoardNoteView()
                }
            }
            .overlay(alignment: .bottom) { failureNotice }
            .overlay(alignment: .bottomTrailing) { keyMenu }
            .overlay(alignment: .top) { if corner == nil { fallbackApproval } }
            // Page tabs sit at the bottom, directly above the search box (2026-11-18): near the
            // keyboard focus, and the list above keeps its top edge. Same height either way.
            // Detail screens (card, peek) hide the strip and the search box: reading room (`AgentPanelChrome`).
            if chrome.pageStrip {
                Divider().opacity(0.5)
                AgentPageStripView(pages: model.pages)
            }
            if corner == nil {
                if chrome.searchField { Divider() }
                // Hidden on a detail screen but still mounted, at zero height: it owns the card keys
                // (digits, arrows, Return, Esc) and keeps its first responder and text (gotcha 30).
                SearchFieldView(model: model, onClose: onClose)
                    .frame(height: chrome.searchField ? nil : 0, alignment: .top)
                    .clipped()
                    .opacity(chrome.searchField ? 1 : 0)
                    .allowsHitTesting(chrome.searchField)
                    .accessibilityHidden(!chrome.searchField)
            }
            PanelFooterView(
                notice: model.footerNotice,
                hintContext: .init(
                    isPeeking: corner == nil && model.peek != nil,
                    peekInputFocused: model.peekInputFocused,
                    hasHighlightedButton: model.highlightedButton != nil,
                    searchIsEmpty: model.query.isEmpty,
                    answerMode: model.answer.card?.hintMode,
                    permissionMode: model.permission.card?.hintMode,
                    messageMode: model.message.card?.hintMode,
                    hasDismissibleNotice: model.footerNotice?.isDismissible == true,
                    routingMode: model.routingState.map { switch $0 {
                        case .loading: .loading
                        case .confirming: .confirming
                        case .confirmingPersona(let pick): .init(confirming: pick)
                        case .startingPersona: .startingPersona
                    } },
                    isTagged: model.taggedAgentID != nil,
                    newWorkerMode: model.newWorker.map { mode in
                        guard let pick = mode.composingPick else { return .pickingFolder }
                        return pick.machineChips.isEmpty ? .composing : .composingMachines
                    }
                ),
                onOpenSettings: onOpenSettings
            )
        }
        .overlay(alignment: .top) { CopiedToast(copier: model.copier) }
        // The panel fills its window, whose width the user can drag (`AgentPanelResize`): filling
        // (not a fixed width) keeps the content in step with the frame on every drag step. The
        // corner card is framed at the same dragged width by its host (`CornerTabView`).
        .frame(maxWidth: .infinity)
        .frame(maxHeight: .infinity, alignment: .bottom)
        // Opaque, not the shared glass (owner 2026-12-08: glass was hard to read over busy desktops):
        // the design-system canvas surface (`AgentBarColors`), Fast Tab's corner radius, cobalt accent.
        .background(AgentBarColors.panel)
        .clipShape(RoundedRectangle(cornerRadius: CommandBarLayout.surfaceCornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: CommandBarLayout.surfaceCornerRadius, style: .continuous).strokeBorder(AgentBarColors.border))
        .environment(\.commandBarTheme, AgentBarTheme.theme(for: model.listSettings.accent))
        .tint(AgentBarColors.controlTint(for: model.listSettings.accent))
        .environment(\.agentBarControlTint, AgentBarColors.controlTint(for: model.listSettings.accent))
        .environment(\.agentBarOnAccent, AgentBarColors.onAccent(for: model.listSettings.accent))
        .confirmationDialog(
            "Attach across projects?",
            isPresented: Binding(get: { model.treeModel.pendingConfirm != nil }, set: { if !$0 { model.treeModel.cancelPendingAttach() } }),
            presenting: model.treeModel.pendingConfirm
        ) { pending in
            Button("Attach anyway") { model.treeModel.confirmPendingAttach() }
            Button("Cancel", role: .cancel) { model.treeModel.cancelPendingAttach() }
        } message: { pending in
            Text(pending.message)
        }
        .confirmationDialog(
            "Attach to which chief?",
            isPresented: Binding(get: { model.treeModel.pendingChiefPicker != nil }, set: { if !$0 { model.treeModel.cancelChiefPicker() } }),
            presenting: model.treeModel.pendingChiefPicker
        ) { picker in
            ForEach(picker.candidates) { candidate in
                Button(chiefPickerLabel(candidate)) { model.treeModel.chooseChiefForPendingIndent(candidate) }
            }
            Button("Cancel", role: .cancel) { model.treeModel.cancelChiefPicker() }
        } message: { picker in
            Text("\(picker.child.label) has no chief above it to attach to — pick one.")
        }
        // Hidden, not visible controls — `.keyboardShortcut` fires window-wide once the panel is
        // key, regardless of which control (if any) has first responder (same technique the old
        // Agent Hierarchy window used; List row selection keeps this working without a competing
        // handler since nothing else claims ⌘]/⌘[/⌘⌫).
        .background {
            let keys = corner != nil ? [] : AgentPanelKeys.shortcuts(
                isNewWorker: model.newWorker != nil, focusCount: model.focusCount,
                queryIsEmpty: model.query.isEmpty, canSwitchPages: model.canSwitchPages
            )
            Group {
                // None in New worker mode: the agent list (and its selection) is hidden there.
                // Focus mode (`FocusMode/`): answer every agent that needs you, one big card at a time.
                // ⌘K: the selected row's ⋯ menu as a numbered keyboard menu (`RowKeyMenu`). Works while
                // typing in search; while it is open the panel's key monitor routes keys to it.
                if corner == nil {
                    Button("Row actions", action: model.toggleKeyMenu).keyboardShortcut("k", modifiers: .command)
                }
                if keys.contains(.focus) {
                    Button("Focus", action: model.onOpenFocus).keyboardShortcut("f", modifiers: .command)
                }
                if keys.contains(.reportTo) {
                    Button("Report to nearest chief", action: model.treeModel.indentSelected).keyboardShortcut("]", modifiers: .command)
                }
                if keys.contains(.stopReporting) {
                    Button("Stop reporting (Unassigned)", action: model.treeModel.outdentSelected).keyboardShortcut("[", modifiers: .command)
                }
                // Only while the search is empty — otherwise ⌘⌫ belongs to the text field (delete to line start).
                if keys.contains(.stopReportingDelete) {
                    Button("Stop reporting", action: model.treeModel.outdentSelected).keyboardShortcut(.delete, modifiers: .command)
                }
                // ⌘1…⌘9: the Nth page of the strip (All = ⌘1), like Fast Tab's views.
                if keys.contains(.page(1)) {
                    ForEach(1...9, id: \.self) { number in
                        Button("Page \(number)") { model.pages.selectNumbered(number) }
                            .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command)
                    }
                }
            }
            .hidden()
        }
    }

    /// A candidate row in the chief picker: project plus a machine badge, so same-named chiefs on
    /// different machines/projects are still distinguishable. Same wording the old tree view used.
    private func chiefPickerLabel(_ chief: AgentTreeNode) -> String {
        let project = chief.project.isEmpty ? chief.label : chief.project
        return chief.machineBadge.map { "\(project) (\($0))" } ?? project
    }

    /// ⌘K's numbered menu of the selected row's ⋯ items (`RowKeyMenu`).
    @ViewBuilder
    private var keyMenu: some View {
        if corner == nil, let menu = model.keyMenu {
            RowKeyMenuView(
                menu: menu,
                agentLabel: model.presentation.agents.first { $0.id == menu.agentID }?.label ?? "",
                onChoose: { model.chooseKeyMenuItem(at: $0) }
            )
            .padding(12)
        }
    }

    /// A failure stays over the bottom of the body, above the search field, until dismissed.
    @ViewBuilder
    private var failureNotice: some View {
        if let notice = model.footerNotice, notice.isDismissible {
            FooterNoticeView(notice: notice) { model.dismissFooterNotice() }
        }
    }

    @ViewBuilder
    private var fallbackApproval: some View {
        if let pending = model.snapshot?.pendingFallback {
            FallbackApprovalBanner(pending: pending, isSending: model.isApprovingFallback) { model.approvePendingFallback() }
        }
    }

    @ViewBuilder
    private var bodyContent: some View {
        if model.pages.editor != nil {
            AgentViewEditorView(
                pages: model.pages,
                projectOptions: model.projectOptions,
                bodyHeight: bodyHeight
            )
        } else if model.answer.isOpen {
            AnswerCardView(
                answer: model.answer,
                bodyHeight: bodyHeight,
                copiedAgentID: model.copier.copiedAgentID,
                onCopy: { model.copyOpenCardIdentity() },
                onOpen: { model.openCardAgent() },
                onBack: cardBack
            )
        } else if model.permission.isOpen {
            PermissionCardView(
                permission: model.permission,
                bodyHeight: bodyHeight,
                copiedAgentID: model.copier.copiedAgentID,
                onCopy: { model.copyOpenCardIdentity() },
                onOpen: { model.openCardAgent() },
                onBack: cardBack
            )
        } else if corner != nil {
            // The blocker resolved between the corner's effect and this redraw (the controller drops
            // back to the pill on the next change); nothing to show for the instant between.
            Color.clear.frame(height: bodyHeight)
        } else if model.message.isOpen {
            MessageCardView(
                message: model.message,
                bodyHeight: bodyHeight,
                copiedAgentID: model.copier.copiedAgentID,
                onCopy: { model.copyOpenCardIdentity() },
                onOpen: { model.openCardAgent() },
                onBack: cardBack
            )
        } else if let peek = model.peek {
            PanePeekView(
                model: model,
                peek: peek,
                bodyHeight: bodyHeight
            )
        } else if let newWorker = model.newWorker {
            // Step 2 collapses the body like a Tab-tag compose (the target is the chip above the box).
            if !newWorker.isComposing {
                NewWorkerFolderListView(
                    model: model,
                    bodyHeight: bodyHeight
                )
            }
        } else if model.taggedAgentID != nil {
            // Composing: the target is already chosen (the chip in the search field), so the
            // list/status below has nothing left to contribute — matches
            // `AgentPanelMetrics.height(isComposing:)` collapsing this area to zero height.
            EmptyView()
        } else if !model.commandRows.isEmpty {
            CommandRowsView(model: model)
        } else if model.presentation.state == .list {
            AgentListView(
                model: model,
                rows: model.presentation.rows,
                fetchedAt: model.snapshot?.fetchedAt ?? Date()
            )
        } else {
            StatusMessageView(
                state: model.presentation.state,
                dashboardAddress: model.dashboardAddress,
                onNewWorker: model.enterNewWorkerMode
            )
        }
    }
}

/// Agent Bar's only look settings on the shared shell: its accent colour (cobalt unless Settings › Appearance
/// picks another) and app icon.
enum AgentBarTheme {
    /// Read once: the app icon does not change while running.
    @MainActor static let appIcon = NSApp.applicationIconImage

    @MainActor static func theme(for accent: CommandBarAccent) -> CommandBarTheme {
        CommandBarTheme(accentColor: AgentBarColors.accent(for: accent), appIcon: appIcon)
    }
}

/// The shared "copied" toast at the top of the panel while a ⌘C / copy button's feedback lasts.
private struct CopiedToast: View {
    @ObservedObject var copier: IdentityCopier

    var body: some View {
        ZStack {
            if copier.copiedAgentID != nil {
                CommandBarToast(message: "Agent details copied")
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: copier.copiedAgentID)
        .allowsHitTesting(false)
    }
}

/// The corner card's slim top bar: red dot, "Waiting for your answer", expand (opens the full
/// panel; so does a click on the bar) and ✕ (hide for now).
private struct CornerCardBar: View {
    let chrome: AgentPanelView.CornerChrome

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(AgentBarColors.need).frame(width: 9, height: 9)
            Text("Waiting for your answer").font(.avenir(size: 13, weight: .semibold))
            Spacer(minLength: 0)
            // One icon group, compact glass circles like the card header's open / copy (`AgentCardHeader`).
            HStack(spacing: AgentCardHeader.iconSpacing) {
                Button(action: chrome.onExpand) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.avenir(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.agentBarGlassIcon)
                .help("Open the full switcher")
                .accessibilityLabel("Open AgentBar")
                CornerDismissButton(action: chrome.onDismiss)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: CornerTabPlacement.cardHeaderHeight)
        .contentShape(Rectangle())
        .onTapGesture(perform: chrome.onExpand)
    }
}

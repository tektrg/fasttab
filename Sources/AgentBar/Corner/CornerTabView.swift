import IndieEdgeReveal
import SwiftUI

/// What the corner window currently shows: the summary pill, or the sole blocked agent's live
/// card (`CornerTabController`/`CornerTabMachine` decide which; this view only draws it).
enum CornerTabDisplayMode: Equatable {
    case pill
    case card
}

/// What the corner tab currently shows and whether it has slid in.
@MainActor
final class CornerTabViewState: ObservableObject {
    @Published var content = CornerTabContent(count: 0, newestName: "")
    @Published var isSlidIn = false
    @Published var mode: CornerTabDisplayMode = .pill
    /// The edge the tab slides in from (set by the hover spot).
    @Published var slide: CornerTabSlide = .fromRight
    /// The card's size, set each time it shows (`CornerTabPlacement.cardSize`: the panel's dragged size).
    @Published var cardSize = CornerTabPlacement.cardSize(
        for: AgentPanelSize(), maxVisibleRows: AgentPanelMetrics.defaultMaxVisibleRows,
        in: CGRect(x: 0, y: 0, width: 10_000, height: 10_000)
    )
}

/// The corner window's content: either the pill (an orange dot, "3 need you", and the newest
/// arrival's name; a grey dot and "Nothing needs you · AgentBar" when nobody needs the user; a red
/// dot and "waiting for your answer" while someone is blocked, and then the tab stays), or, once
/// exactly one agent is blocked with something answerable, that agent's live card (the compact `AgentPanelView`)
/// in its place. Same material and outline as the panel. Slides in from the screen edge of its hover spot
/// (the display's right edge by default); the window clips it.
struct CornerTabView: View {
    @ObservedObject var state: CornerTabViewState
    @ObservedObject var model: AgentPanelModel
    /// The pill tap, and the card's own expand affordance: both open the full panel.
    let onOpenPanel: () -> Void
    /// The ✕ on the pill and on the card: hide the corner without answering.
    let onDismiss: () -> Void
    let onOpenSettings: () -> Void

    private var contentSize: CGSize {
        state.mode == .card
            ? state.cardSize
            : CGSize(width: CornerTabPlacement.tabWidth, height: CornerTabPlacement.tabHeight)
    }

    var body: some View {
        let hidden = state.slide.hiddenOffset(for: contentSize)
        let window = state.slide.windowSize(for: contentSize)
        content
            .offset(x: state.isSlidIn ? 0 : hidden.width, y: state.isSlidIn ? 0 : hidden.height)
            .frame(width: window.width, height: window.height, alignment: state.slide.contentAlignment)
    }

    @ViewBuilder
    private var content: some View {
        switch state.mode {
        case .pill: pill
        case .card:
            // The main panel itself, compact (`AgentPanelView.corner`): same glass, card and footer.
            AgentPanelView(
                model: model, onClose: onDismiss, onOpenSettings: onOpenSettings,
                corner: .init(
                    onExpand: onOpenPanel, onDismiss: onDismiss,
                    bodyHeight: CornerTabPlacement.cardBodyHeight(cardHeight: state.cardSize.height)
                )
            )
            .frame(width: state.cardSize.width, height: state.cardSize.height)
        }
    }

    /// `need` (red) once someone must answer or approve (like the red Answer / Review button), else `warn`;
    /// grey when idle.
    private var dotColor: Color {
        if state.content.blockedCount > 0 { return AgentBarColors.need }
        return state.content.count == 0 ? .secondary : AgentBarColors.warn
    }

    private var pill: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(dotColor)
                .frame(width: 9, height: 9)
            Text(state.content.headline)
                .font(.avenir(size: 13, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
            Text("· \(state.content.detail)")
                .font(.avenir(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            CornerDismissButton(action: onDismiss)
        }
        .padding(.horizontal, 14)
        .frame(width: CornerTabPlacement.tabWidth, height: CornerTabPlacement.tabHeight)
        .background(AgentBarColors.panel)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(AgentBarColors.border))
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture(perform: onOpenPanel)
    }
}

/// The ✕ shared by the pill and the card header: hides the corner for now (the agent stays blocked
/// in the panel; only a new blocker or resting the pointer in the corner brings it back).
struct CornerDismissButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.avenir(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
        }
        .buttonStyle(.agentBarGlassIcon)
        .help("Hide for now")
        .accessibilityLabel("Dismiss")
    }
}

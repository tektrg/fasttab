import SwiftUI
import UIKit
import IndieMotion

// MARK: - Reader presentation (zoom out of the tapped card, back into it)
//
// Every screen that opens the reader uses `.readerPresentation(item:zoom:onDismiss:content:)`
// instead of `.fullScreenCover`. The reader grows out of the card marked
// `.readerZoomSource(url:)` underneath it and shrinks back into it (system spring; swipe
// down, pinch and the left-edge swipe close it; Reduce Motion handled by the system).
// The presentation owns the zoom namespace and hands it to the cards through the
// environment, so a screen only marks its cards. `zoom: false` (widgets, deep links,
// onboarding: no card on screen) is a plain full-screen cover.
//
// While a reader is shown, a second open (fast double tap) is ignored.
//
// One URL on screen twice (the Read tab shows an article under Last Opened, Recent Added and
// Your List at once) must not share a zoom id: with two sources the system picked neither and
// the reader appeared as a blank full-size cover. A screen with overlapping sections gives
// each one `.readerZoomScope("…")` and opens with that scope (`ReaderNavigationItem.zoomScope`).

enum ReaderZoom {
    /// The zoom source id of the card for `url` (or one highlight in it). A card that is
    /// gone (deleted, scrolled away) leaves the system's plain fallback, never a crash.
    /// `scope`: the section the card sits in, when the same URL can be on screen twice.
    static func id(for url: URL, highlightID: String? = nil, scope: String? = nil) -> String {
        let card = highlightID.map { "\(url.absoluteString)#highlight-\($0)" } ?? url.absoluteString
        return scope.map { "\($0)|\(card)" } ?? card
    }
}

extension View {
    /// Presents `ReaderView` for `item`, zooming out of its `.readerZoomSource` card.
    func readerPresentation<Reader: View>(
        item: Binding<ReaderNavigationItem?>,
        zoom: Bool = true,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (ReaderNavigationItem) -> Reader
    ) -> some View {
        modifier(ReaderPresentationModifier(item: item, zoom: zoom, onDismiss: onDismiss, reader: content))
    }

    /// Marks the card for `url` as where its reader (or in-app browser) zooms out of.
    /// No-op outside a zooming `.readerPresentation`.
    /// `cornerRadius`: the card's own corner (default: IndieZoom's).
    func readerZoomSource(url: URL?, highlightID: String? = nil, cornerRadius: CGFloat? = nil) -> some View {
        modifier(ReaderZoomSourceModifier(url: url, highlightID: highlightID, cornerRadius: cornerRadius))
    }

    /// For other full-screen covers of an article (the in-app browser): zoom out of the
    /// same card as the reader would.
    func readerZoomDestination(url: URL, scope: String? = nil) -> some View {
        modifier(ReaderZoomDestinationModifier(url: url, scope: scope))
    }

    /// Names the section the cards below sit in, so the same URL in two sections gets two zoom
    /// ids. Open with the same scope (`ReaderNavigationItem(…, zoomScope:)`).
    func readerZoomScope(_ scope: String?) -> some View {
        environment(\.readerZoomScope, scope)
    }
}

private struct ReaderZoomSourceModifier: ViewModifier {
    let url: URL?
    let highlightID: String?
    let cornerRadius: CGFloat?
    @Environment(\.readerZoomNamespace) private var namespace
    @Environment(\.readerZoomScope) private var scope

    func body(content: Content) -> some View {
        if let namespace, let url {
            content.indieZoomSource(id: ReaderZoom.id(for: url, highlightID: highlightID, scope: scope), in: namespace,
                                    cornerRadius: cornerRadius ?? IndieZoom.sourceCornerRadius)
        } else {
            content
        }
    }
}

private struct ReaderZoomDestinationModifier: ViewModifier {
    let url: URL
    let scope: String?
    @Environment(\.readerZoomNamespace) private var namespace

    func body(content: Content) -> some View {
        if let namespace {
            content.indieZoomDestination(id: ReaderZoom.id(for: url, scope: scope), in: namespace)
        } else {
            content
        }
    }
}

private struct ReaderZoomNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

private struct ReaderZoomScopeKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// The zoom namespace of the `.readerPresentation` this screen opens articles with.
    var readerZoomNamespace: Namespace.ID? {
        get { self[ReaderZoomNamespaceKey.self] }
        set { self[ReaderZoomNamespaceKey.self] = newValue }
    }

    /// The section the cards sit in (`.readerZoomScope`); nil on screens without overlap.
    var readerZoomScope: String? {
        get { self[ReaderZoomScopeKey.self] }
        set { self[ReaderZoomScopeKey.self] = newValue }
    }
}

private struct ReaderPresentationModifier<Reader: View>: ViewModifier {
    @Binding var item: ReaderNavigationItem?
    let zoom: Bool
    let onDismiss: (() -> Void)?
    let reader: (ReaderNavigationItem) -> Reader

    /// What the cover shows. A new `item` while one is shown is dropped (double tap).
    @State private var presented: ReaderNavigationItem?
    @Namespace private var namespace

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: coverBinding, onDismiss: onDismiss) { shown in
                if zoom {
                    reader(shown)
                        .environment(\.readerZoomNamespace, nil)
                        .indieZoomDestination(
                            id: ReaderZoom.id(for: shown.url, highlightID: shown.focusHighlightID,
                                              scope: shown.zoomScope),
                            in: namespace
                        )
                } else {
                    reader(shown)
                }
            }
            .environment(\.readerZoomNamespace, zoom ? namespace : nil)
            .onChange(of: item?.id, initial: true) { _, _ in sync() }
    }

    private var coverBinding: Binding<ReaderNavigationItem?> {
        Binding(
            get: { presented },
            set: { newValue in
                presented = newValue
                if newValue == nil { item = nil }
            }
        )
    }

    private func sync() {
        guard let item else {
            presented = nil
            return
        }
        if let presented {
            // Already reading: keep that article, forget the extra tap.
            if presented.id != item.id { self.item = presented }
            return
        }
        // The screen underneath stays live under the cover, so a search keyboard would
        // stay up over the reader's bottom bar: put it away first.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        presented = item
    }
}

// MARK: - Edge swipe

/// A left-edge pan, in window points.
public enum ReaderEdgeSwipe: Equatable {
    case changed(translation: CGFloat)
    case ended(translation: CGFloat, velocity: CGFloat)
    case cancelled

    init?(_ recognizer: UIPanGestureRecognizer) {
        let translation = recognizer.translation(in: nil).x
        switch recognizer.state {
        case .began, .changed: self = .changed(translation: translation)
        case .ended: self = .ended(translation: translation, velocity: recognizer.velocity(in: nil).x)
        case .cancelled, .failed: self = .cancelled
        default: return nil
        }
    }
}

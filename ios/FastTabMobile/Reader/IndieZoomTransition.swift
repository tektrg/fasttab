import SwiftUI

// Local stand-in for IndieLibKit IndieMotion's zoom API (owned by the Parklet chief).
// Same names and shape as the planned shared API: when it lands, delete this file and
// `import IndieMotion` where these are used.

extension View {
    /// The card a detail screen zooms out of (and back into).
    func indieZoomSource<ID: Hashable>(id: ID, in namespace: Namespace.ID) -> some View {
        matchedTransitionSource(id: id, in: namespace) { source in
            source.clipShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        }
    }

    /// The detail screen that zooms out of the `indieZoomSource` with the same `id`.
    func indieZoomDestination<ID: Hashable>(id: ID, in namespace: Namespace.ID) -> some View {
        navigationTransition(.zoom(sourceID: id, in: namespace))
    }
}

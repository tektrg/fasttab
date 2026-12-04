import Foundation

/// Whether the user is really in the reader, for the "while reading" Focus mode.
///
/// A reader counts from the moment it exists until it is gone for good (its lifetime token is
/// released), not by `onAppear`/`onDisappear`: those also fire when a sheet or cover is shown over
/// the reader, which must not end blocking. The app leaving the foreground pauses it.
struct ReaderPresence: Equatable, Sendable {
    /// Readers alive right now (one reader can open another).
    private(set) var liveReaders = 0
    private(set) var sceneActive = true

    var isReading: Bool { liveReaders > 0 && sceneActive }

    mutating func readerOpened() { liveReaders += 1 }
    mutating func readerClosed() { liveReaders = max(0, liveReaders - 1) }
    /// `.inactive` (app switcher, a system alert) keeps the current value; only active/background change it.
    mutating func scene(active: Bool) { sceneActive = active }
}

/// Lives as long as one reader screen (held as a `@StateObject`): created when the reader is
/// built, released when it is closed or popped — but not when something is presented over it.
final class ReaderPresenceToken: ObservableObject {
    @MainActor init() { FocusCoordinator.shared.readerOpened() }
    deinit { Task { @MainActor in FocusCoordinator.shared.readerClosed() } }
}

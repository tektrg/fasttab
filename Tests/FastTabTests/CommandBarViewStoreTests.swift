import Foundation
import IndieTestSupport
import Testing
@testable import FastTab

struct CommandBarViewStoreTests {
    @MainActor
    @Test func existingUserDefaultsToRecentsWithoutWritingToDefaults() {
        let defaults = TestDefaults.make("test.fasttab.viewstore.existing")

        // Mark onboarding completed
        defaults.set(true, forKey: "onboarding.v1.completed")

        let store = CommandBarViewStore(defaults: defaults)
        #expect(store.defaultView == .recents)
        #expect(store.activeView == .recents)

        // Ensure init did NOT write back to defaults
        #expect(defaults.string(forKey: CommandBarViewStore.defaultViewKey) == nil)
    }

    @MainActor
    @Test func freshInstallDefaultsToStackWithoutWritingToDefaults() {
        let defaults = TestDefaults.make("test.fasttab.viewstore.fresh")

        let store = CommandBarViewStore(defaults: defaults)
        #expect(store.defaultView == .stack)
        #expect(store.activeView == .stack)

        // Ensure init did NOT write back to defaults
        #expect(defaults.string(forKey: CommandBarViewStore.defaultViewKey) == nil)
    }

    @MainActor
    @Test func explicitSavedDefaultIsPreserved() {
        let defaults = TestDefaults.make("test.fasttab.viewstore.explicit")

        defaults.set(CommandBarView.stack.rawValue, forKey: CommandBarViewStore.defaultViewKey)

        let store = CommandBarViewStore(defaults: defaults)
        #expect(store.defaultView == .stack)
        #expect(store.activeView == .stack)
    }

    @MainActor
    @Test func legacyMyOrderDefaultMigratesToStack() {
        let defaults = TestDefaults.make("test.fasttab.viewstore.migrate.myorder")

        defaults.set("myOrder", forKey: CommandBarViewStore.defaultViewKey)

        let store = CommandBarViewStore(defaults: defaults)
        #expect(store.defaultView == .stack)
        #expect(store.activeView == .stack)
    }

    @MainActor
    @Test func legacyBookmarksDefaultFallsBackToRecents() {
        let defaults = TestDefaults.make("test.fasttab.viewstore.migrate.bookmarks")

        defaults.set("bookmarks", forKey: CommandBarViewStore.defaultViewKey)

        let store = CommandBarViewStore(defaults: defaults)
        #expect(store.defaultView == .recents)
        #expect(store.activeView == .recents)
    }

    @MainActor
    @Test func selectViewChangesActiveViewWithoutAlteringDefaultView() {
        let defaults = TestDefaults.make("test.fasttab.viewstore.select")

        let store = CommandBarViewStore(defaults: defaults)
        store.setDefaultView(.recents, defaults: defaults)

        store.selectView(.stack)
        #expect(store.activeView == .stack)
        #expect(store.defaultView == .recents)

        store.resetForOpen()
        #expect(store.activeView == .recents)
    }

    @MainActor
    @Test func hoverDefaultViewDefaultsToRecentsWithoutWritingToDefaults() {
        let defaults = TestDefaults.make("test.fasttab.viewstore.hover.default")

        let store = CommandBarViewStore(defaults: defaults)
        #expect(store.hoverDefaultView == .recents)
        #expect(defaults.string(forKey: CommandBarViewStore.hoverDefaultViewKey) == nil)

        // Switch to another view then call resetForHoverOpen
        store.selectView(.stack)
        #expect(store.activeView == .stack)

        store.resetForHoverOpen()
        #expect(store.activeView == .recents)
    }

    @MainActor
    @Test func explicitSavedHoverDefaultIsPreserved() {
        let defaults = TestDefaults.make("test.fasttab.viewstore.hover.explicit")

        defaults.set(CommandBarView.stack.rawValue, forKey: CommandBarViewStore.hoverDefaultViewKey)

        let store = CommandBarViewStore(defaults: defaults)
        #expect(store.hoverDefaultView == .stack)

        store.selectView(.recents)
        #expect(store.activeView == .recents)

        store.resetForHoverOpen()
        #expect(store.activeView == .stack)

        store.setHoverDefaultView(.recents, defaults: defaults)
        #expect(store.hoverDefaultView == .recents)
        #expect(defaults.string(forKey: CommandBarViewStore.hoverDefaultViewKey) == CommandBarView.recents.rawValue)
    }

    @MainActor
    @Test func slideDirectionCalculationOnForwardAndBackwardTransitions() {
        let store = CommandBarViewStore()
        store.resetForOpen(to: .recents)
        #expect(store.activeView == .recents)

        // Forward transition: recents (0) -> stack (1)
        store.selectView(.stack)
        #expect(store.activeView == .stack)
        #expect(store.slideDirection == .forward)

        // Backward transition: stack (1) -> recents (0)
        store.selectView(.recents)
        #expect(store.activeView == .recents)
        #expect(store.slideDirection == .backward)
    }

    @MainActor
    @Test func commandBarViewIndicesAndOrder() {
        let (store, _, cleanup) = Self.makeStore()
        defer { cleanup() }
        #expect(store.index(of: .recents) == 0)
        #expect(store.index(of: .stack) == 1)
        #expect(store.availableViews == [.recents, .stack, .newView])
    }
}

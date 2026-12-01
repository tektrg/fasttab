import Foundation
import IndieTestSupport
import Testing
@testable import FastTab

struct RowSwipeGestureStoreTests {
    @MainActor
    @Test func freshInstallDefaultsToFalseWithoutWritingToDefaults() {
        let defaults = TestDefaults.make("test.fasttab.rowswipe.fresh")

        let store = RowSwipeGestureStore(defaults: defaults)
        #expect(store.isEnabled == false)
        #expect(defaults.object(forKey: RowSwipeGestureStore.swipeGestureEnabledKey) == nil)
    }

    @MainActor
    @Test func existingUserDefaultsToFalseWithoutWritingToDefaults() {
        let defaults = TestDefaults.make("test.fasttab.rowswipe.existing")

        defaults.set(true, forKey: "onboarding.v1.completed")

        let store = RowSwipeGestureStore(defaults: defaults)
        #expect(store.isEnabled == false)
        #expect(defaults.object(forKey: RowSwipeGestureStore.swipeGestureEnabledKey) == nil)
    }

    @MainActor
    @Test func explicitSettingPreserved() {
        let defaults = TestDefaults.make("test.fasttab.rowswipe.explicit")

        defaults.set(true, forKey: RowSwipeGestureStore.swipeGestureEnabledKey)
        let store1 = RowSwipeGestureStore(defaults: defaults)
        #expect(store1.isEnabled == true)

        store1.isEnabled = false
        #expect(defaults.bool(forKey: RowSwipeGestureStore.swipeGestureEnabledKey) == false)
    }
}

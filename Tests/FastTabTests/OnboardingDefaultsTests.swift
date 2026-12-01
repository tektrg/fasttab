import Foundation
import IndieTestSupport
import Testing
@testable import FastTab

/// Settings toggles and runtime readers share one key + default per
/// preference; these pin the defaults so the UI can't drift from runtime again.
struct OnboardingDefaultsTests {
    private func freshDefaults() -> TestDefaults {
        TestDefaults.make("OnboardingDefaultsTests")
    }

    @Test func extensionIsOnWhenUnset() {
        let defaults = freshDefaults()

        #expect(ExtensionBetaPreference.defaultValue == true)
        #expect(ExtensionBetaPreference.isEnabled(in: defaults))

        defaults.set(false, forKey: ExtensionBetaPreference.defaultsKey)
        #expect(!ExtensionBetaPreference.isEnabled(in: defaults))
    }

    @Test func safariFDADataIsOffWhenUnset() {
        let defaults = freshDefaults()

        #expect(SafariBackend.includeFDADataDefaultValue == false)
        #expect(!SafariBackend.isFDADataIncluded(in: defaults))

        defaults.set(true, forKey: SafariBackend.includeFDADataDefaultsKey)
        #expect(SafariBackend.isFDADataIncluded(in: defaults))
    }

    @Test func safariStepOnlyOptsInWithFullDiskAccess() {
        // Skip never writes, so replaying onboarding keeps the user's setting.
        #expect(SafariBackend.onboardingFDADataChoice(continued: false, fullDiskAccessGranted: true) == nil)
        #expect(SafariBackend.onboardingFDADataChoice(continued: false, fullDiskAccessGranted: false) == nil)
        #expect(SafariBackend.onboardingFDADataChoice(continued: true, fullDiskAccessGranted: false) == nil)
        #expect(SafariBackend.onboardingFDADataChoice(continued: true, fullDiskAccessGranted: true) == true)
    }

    @Test func recentsEmptyHintNamesEnabledBrowsers() {
        #expect(SearchSource.recentsEmptyHint(enabled: [.chrome]) == "Open a tab in Chrome and try again.")
        #expect(SearchSource.recentsEmptyHint(enabled: [.safari, .chrome, .finder, .brave])
            == "Open a tab in Chrome, Brave or Safari and try again.")
        #expect(SearchSource.recentsEmptyHint(enabled: [.finder]) == "Open a Finder window and try again.")
    }
}

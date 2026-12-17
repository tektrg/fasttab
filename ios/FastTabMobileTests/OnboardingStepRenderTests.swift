import XCTest
import SwiftUI
import IndieAccount
import IndieTestSupport
@testable import FastTabMobile

/// Every onboarding screen renders inside `OnboardingFlowView` with nothing injected from
/// outside — the way the app presents it (a cover/sheet outside the TabView's environment).
/// A screen reading an environment object the flow doesn't provide traps here, as the Premium
/// step did in App Review (build 14: `@Environment(AccountSession.self)` missing).
@MainActor
final class OnboardingStepRenderTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() async throws {
        defaults = TestDefaults.make("OnboardingStepRenderTests")
    }

    override func tearDown() async throws {
        defaults = nil
    }

    private func makeSession() -> AccountSession {
        let keychain = InMemoryKeychain()
        let client = TheIndieAPIClient(
            baseURL: URL(string: "http://127.0.0.1:9")!,
            sessionTokens: SessionTokenStore(keychain: keychain),
            urlSession: URLSession(configuration: .ephemeral))
        return AccountSession(apiClient: client, keychain: keychain,
                              appSlug: IndieAccountConfiguration.fastTab.appSlug, userDefaults: defaults)
    }

    func testEveryStepRendersWithOnlyWhatTheFlowProvides() {
        let session = makeSession()
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        for step in OnboardingStep.allCases {
            let host = UIHostingController(rootView: OnboardingFlowView(route: .single(step), accountSession: session) { _ in })
            let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            window.rootViewController = host
            window.makeKeyAndVisible()
            for _ in 0..<3 {
                host.view.layoutIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            }
            XCTAssertGreaterThan(host.view.subviews.count, 0, "\(step) rendered nothing")
            window.isHidden = true
            window.rootViewController = nil
        }
    }
}

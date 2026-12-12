import StoreKit
import StoreKitTest
import XCTest
@testable import FastTabMobile

/// The local catalog (Config/FastTab.storekit) sells what the paywall promises: two Natural Voice
/// plans in one group, each with a 7-day free trial, and a purchase shows up as an entitlement.
@MainActor
final class NaturalVoiceStoreKitTests: XCTestCase {
    private var session: SKTestSession!

    override func setUp() async throws {
        session = try SKTestSession(configurationFileNamed: "FastTab")
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        // The shared simulator's storekitd sometimes refuses local testing ("not installed for
        // development", SKInternalErrorDomain 3): skip loudly instead of failing on the machine.
        let probe = try await Product.products(for: NaturalVoiceAccess.productIDs)
        if probe.isEmpty { throw XCTSkip("Local StoreKit returned no products on this simulator (storekitd refused the test session)") }
    }

    override func tearDown() async throws {
        session?.clearTransactions()
        session = nil
    }

    func testCatalogHasBothPlansWithASevenDayFreeTrial() async throws {
        let products = try await Product.products(for: NaturalVoiceAccess.productIDs)
        XCTAssertEqual(Set(products.map(\.id)), Set(NaturalVoiceAccess.productIDs))
        for product in products {
            let subscription = try XCTUnwrap(product.subscription)
            let intro = try XCTUnwrap(subscription.introductoryOffer, product.id)
            XCTAssertEqual(intro.paymentMode, .freeTrial)
            XCTAssertTrue(intro.period.unit == .week && intro.period.value == 1 || intro.period.unit == .day && intro.period.value == 7)
            let eligible = await subscription.isEligibleForIntroOffer
            XCTAssertTrue(eligible)
        }
        XCTAssertEqual(Set(products.compactMap(\.subscription?.subscriptionGroupID)).count, 1, "one group: switching plans is an upgrade, not a second subscription")
        XCTAssertEqual(products.first { $0.id == NaturalVoiceAccess.monthlyID }?.subscription?.subscriptionPeriod.unit, .month)
        XCTAssertEqual(products.first { $0.id == NaturalVoiceAccess.yearlyID }?.subscription?.subscriptionPeriod.unit, .year)
    }

    func testPurchaseBecomesACurrentEntitlementAndRefundRemovesIt() async throws {
        let products = try await Product.products(for: [NaturalVoiceAccess.monthlyID])
        let product = try XCTUnwrap(products.first)
        // Same machine problem, other symptom: storekitd never answers and purchase() waits forever,
        // hanging the whole suite (2026-12-06: held the shared simulator for 6.5 h). Bound it.
        guard let result = try await Self.within(seconds: 30, { try await product.purchase() }) else {
            throw XCTSkip("Local StoreKit did not answer the purchase within 30 s")
        }
        // No person can tap Cancel here: userCancelled means SKTestSession lost control of storekitd
        // (its own log: "Error deleting all transactions", SKInternalErrorDomain 3), so dialogs stayed
        // on and the headless purchase sheet was dismissed. A machine problem, not an app bug.
        if case .userCancelled = result { throw XCTSkip("Local StoreKit refused the test session (dialogs could not be disabled)") }
        guard case .success(.verified(let transaction)) = result else { return XCTFail("purchase: \(result)") }
        await transaction.finish()
        var owned: [String] = []
        for await entitlement in Transaction.currentEntitlements {
            if case .verified(let t) = entitlement { owned.append(t.productID) }
        }
        XCTAssertEqual(owned, [NaturalVoiceAccess.monthlyID])
        XCTAssertTrue(NaturalVoiceGate.isEntitled(state: .notPurchased, ownsOnDevice: !owned.isEmpty, now: Date()))

        try session.refundTransaction(identifier: UInt(transaction.id))
        // storekitd applies the refund asynchronously: reading entitlements right away can still see
        // the purchase (failed this way on the Air, 2026-12-12). Poll, bounded, like the app would
        // see it on its next ownership refresh.
        var afterRefund: [String] = []
        for _ in 0..<50 {
            afterRefund = await Self.activeEntitlements()
            if afterRefund.isEmpty { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertTrue(afterRefund.isEmpty, "still entitled 10 s after refund: \(afterRefund)")
    }

    /// Product IDs of verified, unrevoked current entitlements (same rule as `ownedProductIDs()`).
    private static func activeEntitlements() async -> [String] {
        var ids: [String] = []
        for await entitlement in Transaction.currentEntitlements {
            if case .verified(let t) = entitlement, t.revocationDate == nil { ids.append(t.productID) }
        }
        return ids
    }

    /// The operation's value, or nil if it hasn't finished after `seconds`. Unstructured on purpose:
    /// a task group would still wait for a purchase that ignores cancellation.
    private static func within<T: Sendable>(seconds: Double, _ operation: @escaping @Sendable () async throws -> T) async throws -> T? {
        let once = OnceBox()
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T?, Error>) in
            let work = Task {
                do { let v = try await operation(); if once.claim() { cont.resume(returning: v) } }
                catch { if once.claim() { cont.resume(throwing: error) } }
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                if once.claim() { work.cancel(); cont.resume(returning: nil) }
            }
        }
    }
}

/// First caller wins; resumes a continuation exactly once.
private final class OnceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}

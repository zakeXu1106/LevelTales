#if canImport(StoreKitTest)
import Foundation
import StoreKit
import StoreKitTest
import XCTest
@testable import LevelTales

@MainActor
final class LearningStoreKitTests: XCTestCase {
    func testLocalPurchaseRestoresEntitlementAndUnlocksGeneration() async throws {
        let session = try SKTestSession(configurationFileNamed: "Learning")
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        defer { session.clearTransactions() }

        let suite = "LearningStoreKitTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let purchases = LearningPurchases(preferences: defaults)
        await purchases.prepareForGeneration()
        XCTAssertFalse(purchases.isUnlocked)

        let complimentary = try XCTUnwrap(purchases.reserveGeneration())
        purchases.finishGeneration(complimentary, deliveredGeneratedStory: true)
        XCTAssertFalse(purchases.hasGenerationAllowance)

        try await waitUntil { !purchases.isLoadingProduct }
        let product = try XCTUnwrap(purchases.product)
        XCTAssertEqual(product.id, LearningPurchases.productID)
        XCTAssertEqual(product.type, .nonConsumable)
        XCTAssertFalse(product.isFamilyShareable)
        XCTAssertFalse(purchases.familySharingAllowed)
        XCTAssertFalse(product.displayPrice.isEmpty)

        await purchases.purchase()
        XCTAssertTrue(purchases.isUnlocked, purchases.status ?? "")
        let paid = try XCTUnwrap(purchases.reserveGeneration())
        purchases.finishGeneration(paid, deliveredGeneratedStory: true)
        XCTAssertTrue(purchases.hasGenerationAllowance)

        let relaunched = LearningPurchases(preferences: defaults)
        await relaunched.prepareForGeneration()
        XCTAssertTrue(relaunched.isUnlocked)
        await relaunched.restore()
        XCTAssertNil(relaunched.status)
        XCTAssertTrue(relaunched.isUnlocked, relaunched.status ?? "")
        XCTAssertTrue(relaunched.hasGenerationAllowance)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(condition())
    }
}
#endif

import XCTest
@testable import LevelTales

final class LearningEntitlementTests: XCTestCase {
    func testRestoreUsesCurrentPurchasesAndRemovesAbsentEntitlement() {
        var state = LearningEntitlementState()
        let purchase = LearningEntitlementState.Entry(id: 1, isRevoked: false, ownership: .purchased)

        XCTAssertFalse(state.isUnlocked)
        state.replace(with: [purchase], familySharingAllowed: false)
        XCTAssertTrue(state.isUnlocked)
        state.replace(with: [], familySharingAllowed: false)
        XCTAssertFalse(state.isUnlocked)
    }

    func testRefundReclaimsEntitlementAndCannotBeResurrectedByStaleRestore() {
        var state = LearningEntitlementState()
        let purchase = LearningEntitlementState.Entry(id: 1, isRevoked: false, ownership: .purchased)
        let refund = LearningEntitlementState.Entry(id: 1, isRevoked: true, ownership: .purchased)
        let repurchase = LearningEntitlementState.Entry(id: 2, isRevoked: false, ownership: .purchased)

        state.apply(purchase, familySharingAllowed: false)
        XCTAssertTrue(state.isUnlocked)
        state.apply(refund, familySharingAllowed: false)
        XCTAssertFalse(state.isUnlocked)
        state.replace(with: [purchase], familySharingAllowed: false)
        XCTAssertFalse(state.isUnlocked)
        state.apply(repurchase, familySharingAllowed: false)
        XCTAssertTrue(state.isUnlocked)
    }

    func testFamilySharingRequiresExplicitEnablement() {
        var state = LearningEntitlementState()
        let shared = LearningEntitlementState.Entry(id: 1, isRevoked: false, ownership: .familyShared)
        let unsupported = LearningEntitlementState.Entry(id: 2, isRevoked: false, ownership: .unsupported)

        state.replace(with: [shared], familySharingAllowed: false)
        XCTAssertFalse(state.isUnlocked)
        state.replace(with: [shared], familySharingAllowed: true)
        XCTAssertTrue(state.isUnlocked)
        state.replace(with: [unsupported], familySharingAllowed: true)
        XCTAssertFalse(state.isUnlocked)
    }

    func testRevokingOneTransactionPreservesAnotherValidEntitlement() {
        var state = LearningEntitlementState()
        let first = LearningEntitlementState.Entry(id: 1, isRevoked: false, ownership: .purchased)
        let second = LearningEntitlementState.Entry(id: 2, isRevoked: false, ownership: .familyShared)
        let refund = LearningEntitlementState.Entry(id: 1, isRevoked: true, ownership: .purchased)

        state.replace(with: [first, second], familySharingAllowed: true)
        state.apply(refund, familySharingAllowed: true)
        XCTAssertTrue(state.isUnlocked)
    }
}

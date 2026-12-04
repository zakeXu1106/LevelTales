import XCTest
@testable import LevelTales

final class ParentSessionPolicyTests: XCTestCase {
    func testSessionExpiresEvenInForeground() {
        let start = ContinuousClock.now
        var policy = ParentSessionPolicy()
        XCTAssertFalse(policy.isOpen(at: start))
        policy.unlock(at: start)
        XCTAssertTrue(policy.isOpen(at: start.advanced(by: .seconds(299))))
        XCTAssertFalse(policy.isOpen(at: start.advanced(by: .seconds(300))))
    }

    func testBriefInterruptionPreservesSessionButMinuteInBackgroundLocks() {
        let start = ContinuousClock.now
        var policy = ParentSessionPolicy()
        policy.unlock(at: start)
        policy.background(at: start)
        policy.resume(at: start.advanced(by: .seconds(20)))
        XCTAssertTrue(policy.isOpen(at: start.advanced(by: .seconds(61))))
        policy.background(at: start.advanced(by: .seconds(80)))
        policy.background(at: start.advanced(by: .seconds(130)))
        policy.resume(at: start.advanced(by: .seconds(140)))
        XCTAssertFalse(policy.isOpen(at: start.advanced(by: .seconds(140))))
    }
}

extension ParentSessionPolicyTests {
    func testChallengeRetriesTwiceThenLocksEvenWithRightAnswer() {
        var attempts = ParentChallengeAttempts()
        XCTAssertEqual(attempts.submit(correct: false), .retry)
        XCTAssertEqual(attempts.submit(correct: false), .retry)
        XCTAssertEqual(attempts.submit(correct: false), .locked)
        XCTAssertEqual(attempts.submit(correct: true), .locked)
    }

    func testChallengeCanPassAfterMistake() {
        var attempts = ParentChallengeAttempts()
        XCTAssertEqual(attempts.submit(correct: false), .retry)
        XCTAssertEqual(attempts.submit(correct: true), .passed)
    }
}

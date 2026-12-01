import Foundation
import XCTest
@testable import LevelTales

final class AdventureProgressTests: XCTestCase {
    func testChapterUnlocksInOrderAndCompletionIsIdempotent() {
        var progress = AdventureProgress(experience: .beginner)
        XCTAssertEqual(progress.next, .cup)
        XCTAssertFalse(progress.canOpen(.story))
        XCTAssertFalse(progress.complete(.request))
        for level in BreakfastLevel.allCases {
            XCTAssertTrue(progress.canOpen(level))
            XCTAssertTrue(progress.complete(level))
            XCTAssertFalse(progress.complete(level))
            XCTAssertTrue(progress.isComplete(level))
        }
        XCTAssertNil(progress.next)
        XCTAssertEqual(progress.completedCount, 4)
    }

    func testReopeningAndChangingAvatarPreserveProgressWithinProfile() throws {
        let domain = "AdventureProgressTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let profile = UUID()
        let repository = AdventureProgressRepository(preferences: defaults)
        var progress = AdventureProgress(experience: .words)
        XCTAssertTrue(progress.complete(.cup))
        progress.avatar = AdventureAvatar(hair: .bun, outfit: .sky)
        try repository.save(progress, profile: profile)

        let reopened = AdventureProgressRepository(preferences: try XCTUnwrap(UserDefaults(suiteName: domain)))
        XCTAssertEqual(reopened.load(profile: profile), progress)
        XCTAssertEqual(reopened.load(profile: profile)?.next, .request)
        XCTAssertNil(reopened.load(profile: UUID()))
    }
}

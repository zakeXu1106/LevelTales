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
        XCTAssertEqual(progress.completedCount, 12)
        XCTAssertEqual(AdventureChapter.allCases.map { $0.levels.count }, [4, 4, 4])
        XCTAssertTrue(AdventureChapter.allCases.allSatisfy(progress.hasFinished))
    }

    func testReopeningAndChangingAvatarPreserveProgressWithinProfile() throws {
        let domain = "AdventureProgressTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let profile = UUID()
        let repository = AdventureProgressRepository(preferences: defaults)
        var progress = AdventureProgress(experience: .words)
        XCTAssertTrue(progress.complete(.cup))
        progress.recordAttempt(question: BreakfastLevel.cup.lesson.question(for: .guided), correct: false)
        progress.avatar = AdventureAvatar(hair: .bun, outfit: .sky)
        try repository.save(progress, profile: profile)

        let reopened = AdventureProgressRepository(preferences: try XCTUnwrap(UserDefaults(suiteName: domain)))
        XCTAssertEqual(reopened.load(profile: profile), progress)
        XCTAssertEqual(reopened.load(profile: profile)?.next, .request)
        XCTAssertEqual(reopened.load(profile: profile)?.needsReview, [.cup])
        XCTAssertNil(reopened.load(profile: UUID()))
    }

    static let v14Snapshot = Data("""
        {"experience":"words","avatar":{"hair":"bun","outfit":"sky"},"completedCount":4,
         "milestones":[{"level":3,"date":0,"seconds":42}]}
        """.utf8)

    func testV14ProfileWithCompletedBreakfastResumesAtPark() throws {
        let suite = "V14Upgrade.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = UUID()
        let key = "learning.adventure.v1." + profile.uuidString
        defaults.set(Self.v14Snapshot, forKey: key)
        let repository = AdventureProgressRepository(preferences: defaults)
        var progress = try XCTUnwrap(repository.loadForUpgrade(profile: profile))
        XCTAssertEqual(defaults.data(forKey: key), Self.v14Snapshot)
        XCTAssertEqual(progress.next, .parkBall)
        XCTAssertTrue(progress.hasFinished(.breakfast))
        XCTAssertFalse(progress.hasFinished(.park))
        XCTAssertEqual(progress.milestones?.first?.level, .share)
        XCTAssertEqual(progress.avatar.outfit, .sky)
        XCTAssertTrue(progress.needsReview.isEmpty)
        XCTAssertTrue(progress.complete(.parkBall))
        try repository.save(progress, profile: profile)
        XCTAssertEqual(try repository.loadForUpgrade(profile: profile)?.completedCount, 5)
        XCTAssertEqual(try repository.restoreBackup(profile: profile).next, .parkBall)
        XCTAssertEqual(defaults.data(forKey: key), Self.v14Snapshot)
    }

    func testInvalidLegacySnapshotIsPreservedAndCannotBeOverwritten() throws {
        let suite = "BrokenV14Upgrade.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = UUID()
        let key = "learning.adventure.v1." + profile.uuidString
        let original = Data("{bad snapshot".utf8)
        defaults.set(original, forKey: key)
        let repository = AdventureProgressRepository(preferences: defaults)
        XCTAssertThrowsError(try repository.loadForUpgrade(profile: profile))
        XCTAssertThrowsError(try repository.save(AdventureProgress(experience: .beginner), profile: profile))
        XCTAssertEqual(defaults.data(forKey: key), original)
    }

    func testReadingAssessmentAndMissedTermsChangeDifficultyAndLaterStory() throws {
        let date = Date(timeIntervalSinceReferenceDate: 100)
        var progress = AdventureProgress(experience: .words)
        XCTAssertEqual(progress.tier(readingLevel: nil), .practice)
        XCTAssertEqual(progress.tier(readingLevel: 6), .challenge)
        XCTAssertNotEqual(progress.plan(for: .cup, readingLevel: 1).quiz.prompt,
                          progress.plan(for: .cup, readingLevel: 6).quiz.prompt)
        let cup = progress.plan(for: .cup, readingLevel: 4).quiz
        progress.recordAttempt(question: cup, correct: false, on: date)
        progress.recordAttempt(question: cup, correct: true, on: date)
        XCTAssertEqual(progress.plan(for: .cup, readingLevel: 6).tier, .guided)
        XCTAssertTrue(progress.skill(for: .cup).pendingReview)
        XCTAssertTrue(progress.complete(.cup))
        let water = progress.plan(for: .request, readingLevel: 6).quiz
        progress.recordAttempt(question: water, correct: false, on: date.addingTimeInterval(10))
        XCTAssertEqual(progress.tier(readingLevel: 6), .practice)
        XCTAssertEqual(progress.plan(for: .request, readingLevel: 6).review?.target, .cup)
        XCTAssertTrue(progress.complete(.request))

        let reading = progress.plan(for: .story, readingLevel: 6)
        let repeatWater = try XCTUnwrap(reading.review)
        XCTAssertEqual(repeatWater.target, .water)
        XCTAssertEqual(reading.storyPages.count, BreakfastLevel.story.storyPages.count + 1)
        XCTAssertEqual(reading.storyIcons.count, reading.storyPages.count)
        XCTAssertTrue(reading.storyPages.last?.contains("water") == true)
        progress.recordAttempt(question: repeatWater, correct: true, on: date.addingTimeInterval(20))
        XCTAssertFalse(progress.skill(for: .water).pendingReview)
        XCTAssertTrue(progress.skill(for: .cup).pendingReview)
        XCTAssertEqual(progress.tier(readingLevel: 6), .challenge)
    }

    func testEveryLessonHasThreeValidDifficultyVariantsAndStoryArtwork() {
        let progress = AdventureProgress(experience: .unsure)
        for level in BreakfastLevel.allCases {
            let plans = [1, 3, 6].map { progress.plan(for: level, readingLevel: $0) }
            XCTAssertEqual(Set(plans.map(\.quiz.prompt)).count, 3)
            for plan in plans {
                XCTAssertEqual(plan.quiz.items.count, 3)
                XCTAssertTrue(plan.quiz.items.indices.contains(plan.quiz.correct))
                XCTAssertEqual(plan.storyPages.count, plan.storyIcons.count)
                XCTAssertEqual(plan.storyPages.count, level.isStory ? 3 : 0)
            }
        }
    }
}

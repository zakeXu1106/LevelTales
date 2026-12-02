import Foundation
import XCTest
@testable import LevelTales

@MainActor
final class LearningStoreTests: XCTestCase {
    private func story(_ id: String) -> LearningStory {
        LearningStory(id: id, level: .one, theme: "animals", title: "A Dog",
                      paragraphs: ["I see a dog."], newWords: ["dog"], quiz: [])
    }

    func testSameStoryOnlyCountsOnceAndThreeWithCorrectAnswerMasterWord() async {
        let store = LearningStore(inMemory: true)
        store.save(story("one"))
        store.progress(storyID: "one", page: 0, elapsed: 10, completed: true)
        store.progress(storyID: "one", page: 0, elapsed: 1, completed: true)
        store.reportQuiz(storyID: "one", lemma: "dog", correct: true)
        XCTAssertEqual(store.wordRecord(for: "dog")?.storyIDs.count, 1)
        XCTAssertEqual(store.wordRecord(for: "dog")?.mastered, false)
        store.save(story("two"))
        store.save(story("three"))
        XCTAssertEqual(store.wordRecord(for: "dog")?.mastered, true)
    }

    func testDayRolloverResetsLimitAndPlanWithoutDiscardingCompletedStory() async {
        var date = Date(timeIntervalSince1970: 1_800_000_000)
        let store = LearningStore(inMemory: true, now: { date })
        store.updateSettings(nickname: "Pip", slow: false, dailyLimit: 15)
        store.save(story("one"))
        store.planLearningUnit(id: "lesson-1")
        store.planLearningUnit(id: "lesson-1")
        XCTAssertEqual(store.plannedLearningUnitIDs, ["lesson-1"])
        store.progress(storyID: "one", page: 0, elapsed: 900, completed: true)
        XCTAssertFalse(store.canStart)
        date = Calendar.current.date(byAdding: .day, value: 1, to: date)!
        XCTAssertTrue(store.canStart)
        XCTAssertTrue(store.plannedLearningUnitIDs.isEmpty)
        store.progress(storyID: "one", page: 0, elapsed: 60)
        XCTAssertEqual(store.todaySeconds, 60)
        XCTAssertNotNil(store.sessions.first?.completedAt)
    }

    func testReviewSlotsAreCappedAndLowerLevelWordsStayEligible() async throws {
        var date = Date(timeIntervalSince1970: 1_800_000_000)
        let store = LearningStore(inMemory: true, now: { date })
        let dogs = story("dogs")
        let cat = LearningStory(id: "cat", level: .one, theme: "animals", title: "A Cat",
                                paragraphs: ["I see a cat."], newWords: ["cat"], quiz: [])
        store.save(dogs)
        store.save(cat)
        XCTAssertFalse(store.dueWords(for: .two, limit: 2).contains { $0.level == .one })

        date = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: date))
        let selection = store.dueWords(for: .two, limit: 2)
        XCTAssertEqual(selection.count, 2)
        XCTAssertEqual(selection.first?.level, .one)
        XCTAssertEqual(selection.last?.level, .two)
        XCTAssertTrue(["dog", "cat"].contains(selection.first?.lemma ?? ""))
    }

    #if canImport(SwiftData)
    func testRelaunchRecoversLearningProgressFromSwiftData() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("EnglishLearning.store")
        let date = Date(timeIntervalSince1970: 1_800_000_000)

        do {
            let first = LearningStore(storageURL: database, now: { date })
            XCTAssertTrue(first.setLevel(.two))
            first.updateSettings(nickname: "Pip", slow: true, dailyLimit: 30)
            XCTAssertTrue(first.save(story("persisted")))
            first.progress(storyID: "persisted", page: 0, elapsed: 75, completed: true)
            first.planLearningUnit(id: "lesson-1")
            first.completeActivity(id: "lesson-1")
            XCTAssertNil(first.message)
        }

        let reopened = LearningStore(storageURL: database, now: { date })
        XCTAssertNil(reopened.message)
        XCTAssertEqual(reopened.level, .two)
        XCTAssertEqual(reopened.nickname, "Pip")
        XCTAssertEqual(reopened.remainingMinutes, 29)
        XCTAssertEqual(reopened.sessions.first?.completedAt, date)
        XCTAssertEqual(reopened.plannedLearningUnitIDs, ["lesson-1"])
        XCTAssertTrue(reopened.isActivityComplete(id: "lesson-1"))
        XCTAssertEqual(reopened.wordRecord(for: "dog")?.storyIDs, ["persisted"])
        let future = date.addingTimeInterval(14 * 24 * 60 * 60)
        let afterUpgrade = LearningStore(storageURL: database, now: { future })
        XCTAssertEqual(afterUpgrade.wordRecord(for: "dog")?.dueAt, reopened.wordRecord(for: "dog")?.dueAt)
        XCTAssertEqual(afterUpgrade.dueWords(for: .two, limit: 6).first?.lemma, "dog")
    }
    #endif

    func testStoryTargetsUseOnlyTodaysLearning() async throws {
        var date = Date(timeIntervalSince1970: 1_800_000_000)
        let store = LearningStore(inMemory: true, now: { date })
        store.planLearningUnit(id: "infant-hello")
        store.completeActivity(id: "infant-face")
        let story = LearningStory(id: "today", level: .one, theme: "animals", title: "A Dog",
                                  paragraphs: ["I see a dog."], newWords: ["dog"], quiz: [], createdAt: date)
        XCTAssertTrue(store.save(story))
        XCTAssertEqual(Set(store.storyLearningFocuses.map(\.id)), ["infant-hello", "infant-face", "word:dog"])
        date = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: date))
        XCTAssertTrue(store.storyLearningFocuses.isEmpty)
    }
}

import Foundation
import XCTest
@testable import LevelTales

final class ReadAlongTests: XCTestCase {
    func testMixedLanguageSentenceOffsetsUsePlaybackSeconds() {
        XCTAssertEqual(ReadAlongTimeline.sentences("小兔跑了。 Good night! 回家"), ["小兔跑了。", "Good night!", "回家"])
        XCTAssertEqual(ReadAlongTimeline.sentences("Really?! 是的！"), ["Really?!", "是的！"])
        XCTAssertEqual(ReadAlongTimeline.sentence(at: 1.25, starts: [0, 1.25, 2]), 1)
        XCTAssertEqual(ReadAlongTimeline.sentence(at: 9, starts: [0, 1.25, 2]), 2)
        XCTAssertNil(ReadAlongTimeline.sentence(at: .nan, starts: [0, 2]))
        XCTAssertNil(ReadAlongTimeline.sentence(at: 2, starts: [0, 2, 1]))
    }

    func testPlaybackQueueAdvancesInOrderAndStopsAtEnd() {
        let first = UUID()
        let second = UUID()
        var queue = ReadAlongQueue()
        queue.add(first)
        queue.add(first)
        queue.add(second)
        XCTAssertEqual(queue.next(), first)
        XCTAssertEqual(queue.next(), second)
        XCTAssertNil(queue.next())
    }

    func testAudioKeyInvalidatesOnContentOrVoiceChange() {
        let book = UUID()
        let version = UUID()
        let key = ReadAlongAudioKey(book: book, revision: version, voice: "device-v1")
        XCTAssertNotEqual(key, ReadAlongAudioKey(book: book, revision: version, voice: "device-v2"))
        XCTAssertNotEqual(key, ReadAlongAudioKey(book: book, revision: UUID(), voice: "device-v1"))
        XCTAssertNotEqual(key, ReadAlongAudioKey(book: UUID(), revision: version, voice: "device-v1"))
    }
    func testListeningLimitAccumulatesAndResetsOnTheNextLocalDay() throws {
        let name = "read-along-test-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        preferences.set(1, forKey: ReadAlongListeningBudget.limitKey)
        let budget = ReadAlongListeningBudget(preferences: preferences)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(budget.allowed(seconds: 59, at: date, calendar: calendar))
        XCTAssertFalse(budget.allowed(seconds: 1, at: date, calendar: calendar))
        XCTAssertFalse(budget.allowed(at: date, calendar: calendar))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: date))
        XCTAssertTrue(budget.allowed(at: tomorrow, calendar: calendar))
        XCTAssertTrue(budget.allowed(seconds: 59, at: tomorrow, calendar: calendar))
    }
}

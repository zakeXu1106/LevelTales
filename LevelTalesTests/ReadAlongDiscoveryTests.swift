import Foundation
import XCTest
@testable import LevelTales

final class ReadAlongDiscoveryTests: XCTestCase {
    func testGreetingUsesLocalBedtimeAcrossMidnight() {
        XCTAssertEqual(ReadAlongGreeting.at(minute: 10 * 60, bedtime: 20 * 60), .morning)
        XCTAssertEqual(ReadAlongGreeting.at(minute: 16 * 60, bedtime: 20 * 60), .afternoon)
        XCTAssertEqual(ReadAlongGreeting.at(minute: 17 * 60, bedtime: 20 * 60), .evening)
        XCTAssertEqual(ReadAlongGreeting.at(minute: 19 * 60, bedtime: 20 * 60), .bedtime)
        XCTAssertEqual(ReadAlongGreeting.at(minute: 23 * 60 + 45, bedtime: 30), .bedtime)
        XCTAssertEqual(ReadAlongGreeting.at(minute: 10, bedtime: 30), .bedtime)
    }

    func testDefaultNarrationRateHasThreeSupportedSteps() {
        XCTAssertEqual(ReadAlongPlaybackRate.allCases.map(\.rawValue), [0.8, 1.0, 1.2])
        XCTAssertEqual(ReadAlongPlaybackRate.allowed(1.25), 1.0)
        XCTAssertEqual(ReadAlongPlaybackRate.allowed(.nan), 1.0)
    }

    func testSwitchingNarratorUsesTheSameSentenceInTheNewTrack() {
        XCTAssertEqual(ReadAlongTimeline.restart(at: 1, starts: [0, 2.9, 5.1]), 2.9)
        XCTAssertEqual(ReadAlongTimeline.restart(at: 1, starts: []), 0)
        let text = "🌙 Good night. Good night."
        let sentences = ReadAlongTimeline.sentences(text)
        XCTAssertEqual(ReadAlongTimeline.utf16Offset(at: 1, sentences: sentences, text: text), "🌙 Good night. ".utf16.count)
    }

    func testLanguageAgeAndVoiceFilters() {
        XCTAssertEqual(ReadAlongLanguage(locale: "zh-Hant"), .chinese)
        XCTAssertEqual(ReadAlongTopic(category: "动物朋友的睡前故事"), .bedtime)
        XCTAssertTrue(ReadAlongAgeFilter.younger.matches(minimum: 24, maximum: 71))
        XCTAssertFalse(ReadAlongAgeFilter.older.matches(minimum: 0, maximum: 35))
        XCTAssertTrue(ReadAlongVoiceFilter.family("mother").matches(["mother", "father"], hasDeviceNarration: true))
        XCTAssertFalse(ReadAlongVoiceFilter.family("mother").matches(["grandmother"], hasDeviceNarration: false))
        XCTAssertTrue(ReadAlongVoiceFilter.device.matches([], hasDeviceNarration: true))
        XCTAssertFalse(ReadAlongVoiceFilter.device.matches(["mother"], hasDeviceNarration: false))
    }

    func testRecommendationAlternatesAndSkipsBooksListenedWithinSevenDays() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let first = Date(timeIntervalSince1970: 86_400 * 20)
        let next = first.addingTimeInterval(86_400)
        let older = first.addingTimeInterval(-86_400)
        let a = ReadAlongEditorial.Candidate(id: UUID(), revision: UUID(), language: .chinese, age: .older)
        let b = ReadAlongEditorial.Candidate(id: UUID(), revision: UUID(), language: .chinese, age: .older)
        let c = ReadAlongEditorial.Candidate(id: UUID(), revision: UUID(), language: .english, age: .older)
        let table = ReadAlongEditorial()
        XCTAssertEqual(table.choose(from: [a, b, c], age: .older, history: [a.id: older], at: first, calendar: calendar), b.revision)
        XCTAssertEqual(table.choose(from: [a, b, c], age: .older, history: [:], at: next, calendar: calendar), c.revision)
        XCTAssertNil(table.choose(from: [a, b, c], age: .younger, history: [:], at: next, calendar: calendar))
    }

    func testStarsComeFromUniqueAudioCoverageAcrossListeningSessions() {
        var activity = ReadAlongActivity()
        let book = UUID()
        let revision = UUID()
        for page in 0..<9 {
            XCTAssertFalse(activity.record(book: book, revision: revision, page: page, pageCount: 10, from: 0, to: 1))
        }
        XCTAssertFalse(activity.record(book: book, revision: revision, page: 9, pageCount: 10, from: 0.75, to: 1))
        XCTAssertTrue(activity.record(book: book, revision: revision, page: 9, pageCount: 10, from: 0, to: 0.4))
        XCTAssertFalse(activity.record(book: book, revision: UUID(), page: 0, pageCount: 1, from: 0, to: 1))
        XCTAssertEqual(activity.stars, [book])
    }

    func testListeningTodayKeepsPreviousDayAvailableForRecommendationExclusion() {
        let today = Date.now
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today)!
        let book = UUID()
        let revision = UUID()
        var activity = ReadAlongActivity()
        _ = activity.record(book: book, revision: revision, page: 0, pageCount: 8, from: 0, to: 1, now: yesterday)
        _ = activity.record(book: book, revision: revision, page: 1, pageCount: 8, from: 0, to: 1, now: today)
        XCTAssertEqual(activity.recentBefore(today)[book], Calendar.current.startOfDay(for: yesterday))
    }

    func testPromptCursorNeverAdvancesPageUnlessEnabledOrExplicitlyRequested() {
        var cursor = ReadAlongPromptCursor()
        cursor.moveSentence(1, counts: [1, 2], continueOnNextPage: false)
        XCTAssertEqual(cursor.page, 0)
        cursor.moveSentence(1, counts: [1, 2], continueOnNextPage: true)
        XCTAssertEqual(cursor.page, 1)
        XCTAssertEqual(cursor.sentence, 0)
        cursor.moveSentence(1, counts: [1, 2], continueOnNextPage: false)
        XCTAssertEqual(cursor.sentence, 1)
        cursor.movePage(1, pageCount: 2)
        XCTAssertEqual(cursor.page, 1)
    }

    func testParentReadingHistoryCountsUniqueBooksAndClearsWithProfile() {
        var log = ReadAlongCoReadingLog()
        let book = UUID()
        let date = Date(timeIntervalSince1970: 86_400)
        log.finish(book, at: date)
        log.finish(book, at: date)
        log.finish(UUID(), at: date)
        XCTAssertEqual(log.counts.map(\.books), [2])
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ReadAlongLocalPreferences(profile: UUID(), preferences: defaults)
        preferences.coReading = log
        XCTAssertEqual(preferences.coReading.counts.first?.books, 2)
        preferences.clear()
        XCTAssertTrue(preferences.coReading.days.isEmpty)
    }

    func testTonightPreferencesAreIsolatedAndClearable() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = ReadAlongLocalPreferences(profile: UUID(), preferences: defaults)
        let second = ReadAlongLocalPreferences(profile: UUID(), preferences: defaults)
        let books = [UUID(), UUID()]
        first.tonight = books
        XCTAssertEqual(first.tonight, books)
        XCTAssertTrue(second.tonight.isEmpty)
        first.clear()
        XCTAssertTrue(first.tonight.isEmpty)
    }
}

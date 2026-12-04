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

    func testLanguageAgeAndVoiceFilters() {
        XCTAssertEqual(ReadAlongLanguage(locale: "zh-Hant"), .chinese)
        XCTAssertEqual(ReadAlongTopic(category: "动物朋友的睡前故事"), .bedtime)
        XCTAssertTrue(ReadAlongAgeFilter.younger.matches(minimum: 24, maximum: 71))
        XCTAssertFalse(ReadAlongAgeFilter.older.matches(minimum: 0, maximum: 35))
        XCTAssertTrue(ReadAlongVoiceFilter.family("mother").matches(["mother", "father"]))
        XCTAssertFalse(ReadAlongVoiceFilter.family("mother").matches(["grandmother"]))
        XCTAssertTrue(ReadAlongVoiceFilter.device.matches([]))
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

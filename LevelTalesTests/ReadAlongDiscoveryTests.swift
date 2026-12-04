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

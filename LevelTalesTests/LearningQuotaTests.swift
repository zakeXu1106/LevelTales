import Foundation
import XCTest
@testable import LevelTales

final class LearningQuotaTests: XCTestCase {
    func testOnlyDeliveredModelStoriesConsumeFreeAllowance() throws {
        let suite = "LearningQuotaTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let calendar = Calendar(identifier: .iso8601)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: date))
        var quota = LearningGenerationQuota(defaults: defaults, calendar: calendar)

        let fallback = try XCTUnwrap(quota.reserve(at: date, unlocked: false))
        XCTAssertNil(quota.reserve(at: date, unlocked: false))
        quota.finish(fallback, deliveredGeneratedStory: false)
        let generated = try XCTUnwrap(quota.reserve(at: date, unlocked: false))
        quota.finish(fallback, deliveredGeneratedStory: true)
        XCTAssertTrue(quota.hasAllowance(at: date, unlocked: false))
        quota.finish(generated, deliveredGeneratedStory: true)

        var relaunched = LearningGenerationQuota(defaults: defaults, calendar: calendar)
        XCTAssertNil(relaunched.reserve(at: date, unlocked: false))
        XCTAssertTrue(relaunched.hasAllowance(at: tomorrow, unlocked: false))
        let owned = try XCTUnwrap(relaunched.reserve(at: tomorrow, unlocked: true))
        relaunched.finish(owned, deliveredGeneratedStory: true)
        XCTAssertTrue(relaunched.hasAllowance(at: tomorrow, unlocked: false))
    }
}

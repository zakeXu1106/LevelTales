import Foundation
import XCTest
@testable import LevelTales

final class LearningGrowthAnalyticsTests: XCTestCase {
    func testWeekKeepsReadingTracksAndObservedLearningMeasuresSeparate() throws {
        let calendar = try utcCalendar()
        let now = try date(2026, 12, 1, hour: 13, calendar: calendar)
        let events: [LearningGrowthEvent] = try [
            .init(date: date(2026, 11, 25, calendar: calendar), kind: .gradedStoryCompleted),
            .init(date: now, kind: .readingSeconds(90)),
            .init(date: now, kind: .readingSeconds(.infinity)),
            .init(date: now, kind: .sharedReadingSeconds(45)),
            .init(date: now, kind: .sharedBookCompleted),
            .init(date: now, kind: .activityCompleted(.course)),
            .init(date: now, kind: .activityCompleted(.scene)),
            .init(date: now, kind: .activityCompleted(.activity)),
            .init(date: now, kind: .quizAnswer(false)),
            .init(date: now, kind: .quizAnswer(true)),
            .init(date: now, kind: .vocabularyIntroduced),
            .init(date: date(2026, 11, 24, calendar: calendar), kind: .readingSeconds(120)),
            .init(date: date(2026, 11, 17, calendar: calendar), kind: .vocabularyIntroduced),
            .init(date: date(2026, 12, 1, hour: 15, calendar: calendar), kind: .sharedReadingSeconds(200)),
        ]

        let report = LearningGrowthReport(events: events, period: .week, now: now, calendar: calendar)

        XCTAssertEqual(report.days.count, 7)
        XCTAssertEqual(report.activeDays, 2)
        XCTAssertEqual(report.current.readingSeconds, 90)
        XCTAssertEqual(report.current.sharedReadingSeconds, 45)
        XCTAssertEqual(report.current.gradedStories, 1)
        XCTAssertEqual(report.current.sharedBooks, 1)
        XCTAssertEqual(report.current.courses, 1)
        XCTAssertEqual(report.current.scenes, 1)
        XCTAssertEqual(report.current.activities, 1)
        XCTAssertEqual(report.current.quizAnswers, 2)
        XCTAssertEqual(report.current.correctQuizAnswers, 1)
        XCTAssertEqual(report.current.newWords, 1)
        XCTAssertEqual(report.previousActiveDays, 1)
        XCTAssertEqual(report.previous.readingSeconds, 120)
        XCTAssertEqual(report.previous.newWords, 0)
        XCTAssertEqual(report.days.last?.metrics.sharedBooks, 1)
    }

    func testThirtyDaysUsesLocalCalendarAcrossDaylightSaving() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let now = try date(2026, 3, 11, hour: 10, calendar: calendar)
        let sourceDate = try date(2026, 3, 8, hour: 23, calendar: calendar)
        let report = LearningGrowthReport(
            events: [
                .init(date: sourceDate, kind: .readingSeconds(30)),
                .init(date: sourceDate, kind: .sharedReadingSeconds(-10)),
            ],
            period: .month, now: now, calendar: calendar
        )

        XCTAssertEqual(report.days.count, 30)
        XCTAssertEqual(report.activeDays, 1)
        XCTAssertEqual(report.days.last?.date, calendar.startOfDay(for: now))
        let readingDay = try XCTUnwrap(report.days.first { $0.metrics.readingSeconds > 0 })
        XCTAssertEqual(readingDay.date, calendar.startOfDay(for: sourceDate))
        XCTAssertEqual(readingDay.metrics.readingSeconds, 30)
        XCTAssertEqual(report.current.sharedReadingSeconds, 0)
        XCTAssertFalse(report.previous.hasActivity)
    }

    private func utcCalendar() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0, calendar: Calendar) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)))
    }
}

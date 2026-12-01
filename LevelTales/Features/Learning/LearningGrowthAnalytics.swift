import Foundation

struct LearningGrowthEvent {
    enum Kind {
        case readingSeconds(Double)
        case sharedReadingSeconds(Double)
        case gradedStoryCompleted
        case sharedBookCompleted
        case activityCompleted(LearningUnitKind)
        case quizAnswer(Bool)
        case vocabularyIntroduced
    }

    let date: Date
    let kind: Kind
}

enum LearningGrowthPeriod: Int, CaseIterable, Identifiable {
    case week = 7
    case month = 30

    var id: Self { self }
    var label: String { "近 \(rawValue) 天" }
}

struct LearningGrowthMetrics {
    private(set) var readingSeconds = 0.0
    private(set) var sharedReadingSeconds = 0.0
    private(set) var gradedStories = 0
    private(set) var sharedBooks = 0
    private(set) var courses = 0
    private(set) var scenes = 0
    private(set) var activities = 0
    private(set) var quizAnswers = 0
    private(set) var correctQuizAnswers = 0
    private(set) var newWords = 0

    var hasActivity: Bool {
        readingSeconds > 0 || sharedReadingSeconds > 0 || gradedStories > 0 || sharedBooks > 0
            || courses > 0 || scenes > 0 || activities > 0 || quizAnswers > 0 || newWords > 0
    }

    mutating func record(_ event: LearningGrowthEvent.Kind) {
        switch event {
        case let .readingSeconds(seconds):
            if seconds.isFinite && seconds > 0 { readingSeconds += seconds }
        case let .sharedReadingSeconds(seconds):
            if seconds.isFinite && seconds > 0 { sharedReadingSeconds += seconds }
        case .gradedStoryCompleted: gradedStories += 1
        case .sharedBookCompleted: sharedBooks += 1
        case .activityCompleted(.course): courses += 1
        case .activityCompleted(.scene): scenes += 1
        case .activityCompleted(.activity): activities += 1
        case let .quizAnswer(correct):
            quizAnswers += 1
            if correct { correctQuizAnswers += 1 }
        case .vocabularyIntroduced: newWords += 1
        }
    }
}

struct LearningGrowthReport {
    struct Day: Identifiable {
        let date: Date
        let metrics: LearningGrowthMetrics
        var id: Date { date }
    }

    private(set) var current = LearningGrowthMetrics()
    private(set) var previous = LearningGrowthMetrics()
    private(set) var days: [Day] = []
    private(set) var previousActiveDays = 0

    var activeDays: Int { days.filter { $0.metrics.hasActivity }.count }

    init(events: [LearningGrowthEvent], period: LearningGrowthPeriod, now: Date, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: 1 - period.rawValue, to: today),
              let previousStart = calendar.date(byAdding: .day, value: -period.rawValue, to: start) else { return }
        var byDay: [Date: LearningGrowthMetrics] = [:]
        for event in events where event.date >= previousStart && event.date <= now {
            let day = calendar.startOfDay(for: event.date)
            byDay[day, default: .init()].record(event.kind)
            if day < start { previous.record(event.kind) }
            else { current.record(event.kind) }
        }
        days = (0..<period.rawValue).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: start) else { return nil }
            return Day(date: date, metrics: byDay[date, default: .init()])
        }
        previousActiveDays = byDay.filter { $0.key < start && $0.value.hasActivity }.count
    }
}

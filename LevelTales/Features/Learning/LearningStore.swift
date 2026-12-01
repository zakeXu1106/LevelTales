import Combine
import Foundation
#if canImport(SwiftData)
import SwiftData

@Model
private final class StoredLearningProgress {
    var payload: Data

    init(payload: Data) {
        self.payload = payload
    }
}
#endif

struct LearningSession: Codable, Identifiable {
    var id: String { storyID }
    let storyID: String
    var page = 0
    var activeSeconds = 0.0
    var completedAt: Date?
    var updatedAt: Date
}

struct LearningWordRecord: Codable {
    var storyIDs = Set<String>()
    var correctAnswers = 0
    var firstSeenAt: Date?
    var dueAt: Date?
    var mastered: Bool { storyIDs.count >= 3 && correctAnswers > 0 }
}

struct LearningAnswer: Codable {
    let storyID: String
    let lemma: String?
    let correct: Bool
    let date: Date
}

private struct LearningActivityDay: Codable {
    var date: Date
    var planned = [String]()
    var completed = Set<String>()
}

struct LearningDailyMinutes {
    let date: Date
    let minutes: Double
    let newWords: Int
}

private struct LearningMinuteBucket: Codable {
    let date: Date
    var seconds: Double
}

private struct LearningWeeklySummary: Codable {
    let date: Date
    let text: String
}

private struct LearningState: Codable {
    var level: LearningLevel?
    var nickname = ""
    var slowSpeech = false
    var dailyLimit: Int?
    var stories = [LearningStory]()
    var sessions = [LearningSession]()
    var vocabulary = [String: LearningWordRecord]()
    var hiddenStoryIDs = Set<String>()
    var answers = [LearningAnswer]()
    var dailyReading = [LearningMinuteBucket]()
    var weeklySummary: LearningWeeklySummary?
    var activityDays = [LearningActivityDay]()
}

@MainActor
final class LearningStore: ObservableObject {
    @Published private var state = LearningState()
    @Published private(set) var message: String?
    #if canImport(SwiftData)
    private var container: ModelContainer?
    #endif
    private let inMemory: Bool
    private let catalog: LearningCatalog
    private let clock: () -> Date
    private var readable = true
    private(set) var dataRevision = UUID()

    var weekCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }

    init(
        inMemory: Bool = false,
        storageURL: URL? = nil,
        catalog: LearningCatalog = .shared,
        now: @escaping () -> Date = Date.init
    ) {
        self.catalog = catalog
        clock = now
        self.inMemory = inMemory
        guard !inMemory else { return }
        #if canImport(SwiftData)
        do {
            let schema = Schema([StoredLearningProgress.self])
            let configuration: ModelConfiguration
            if let storageURL {
                configuration = ModelConfiguration("EnglishLearning", schema: schema, url: storageURL,
                                                   cloudKitDatabase: .none)
            } else {
                configuration = ModelConfiguration("EnglishLearning", schema: schema, cloudKitDatabase: .none)
            }
            let container = try ModelContainer(for: schema, configurations: [configuration])
            if let saved = try container.mainContext.fetch(FetchDescriptor<StoredLearningProgress>()).first {
                state = try JSONDecoder().decode(LearningState.self, from: saved.payload)
            }
            self.container = container
        } catch {
            readable = false
            message = "无法读取学习记录，原有数据已保留。"
        }
        #else
        readable = false
        #endif
    }

    var level: LearningLevel? { state.level }
    var nickname: String { state.nickname }
    var slowSpeech: Bool { state.slowSpeech }
    var ttsRate: Float { slowSpeech ? 0.42 : 0.5 }
    var dailyLimit: Int? { state.dailyLimit }
    var stories: [LearningStory] { state.stories }
    var sessions: [LearningSession] { state.sessions }
    var hiddenStoryIDs: Set<String> { state.hiddenStoryIDs }
    var answers: [LearningAnswer] { state.answers }
    var canStart: Bool { readable && (remainingMinutes.map { $0 > 0 } ?? true) }
    var remainingMinutes: Int? {
        state.dailyLimit.map { max(0, $0 - Int(todaySeconds / 60)) }
    }
    var todaySeconds: Double { state.dailyReading.first(where: { sameDay($0.date) })?.seconds ?? 0 }
    var plannedLearningUnitIDs: [String] { state.activityDays.first(where: { sameDay($0.date) })?.planned ?? [] }
    var masteredCount: Int { wordsForLevel.filter { wordRecord(for: $0.lemma)?.mastered == true }.count }
    var wordsForLevel: [LearningWord] { level.map { catalog.words(for: $0) } ?? [] }
    var growthActivityEvents: [LearningGrowthEvent] {
        var events = state.dailyReading.map {
            LearningGrowthEvent(date: $0.date, kind: .readingSeconds($0.seconds))
        }
        events += state.sessions.compactMap { session in
            session.completedAt.map { LearningGrowthEvent(date: $0, kind: .gradedStoryCompleted) }
        }
        events += state.answers.map { LearningGrowthEvent(date: $0.date, kind: .quizAnswer($0.correct)) }
        events += state.vocabulary.values.compactMap { record in
            record.firstSeenAt.map { LearningGrowthEvent(date: $0, kind: .vocabularyIntroduced) }
        }
        let kinds = Dictionary(uniqueKeysWithValues: LearningCurriculum.units.map { ($0.id, $0.kind) })
        events += state.activityDays.flatMap { day in
            day.completed.compactMap { id in
                kinds[id].map { LearningGrowthEvent(date: day.date, kind: .activityCompleted($0)) }
            }
        }
        return events
    }

    var storyLearningFocuses: [StoryLearningFocus] {
        let units = LearningCurriculum.units.filter { plannedLearningUnitIDs.contains($0.id) || isActivityComplete(id: $0.id) }
        let activities = units.compactMap { unit -> StoryLearningFocus? in
            guard let phrase = unit.phrases.first else { return nil }
            return StoryLearningFocus(id: unit.id, title: unit.title + " · " + phrase.english,
                                      guidance: unit.goal, english: phrase.english)
        }
        let readIDs = Set(sessions.filter { sameDay($0.updatedAt) }.map(\.storyID))
        let words = stories.filter { sameDay($0.createdAt) || readIDs.contains($0.id) }.flatMap(\.newWords)
        var seen = Set<String>()
        let vocabulary = words.compactMap { word -> StoryLearningFocus? in
            guard let entry = catalog.word(for: word), seen.insert(entry.lemma).inserted else { return nil }
            return StoryLearningFocus(id: "word:" + entry.lemma, title: "今日词汇 · " + entry.lemma,
                                      guidance: "在生活场景里练习这个英语词。", english: entry.lemma)
        }
        return activities + Array(vocabulary.prefix(12))
    }

    var weeklySeconds: Double {
        let week = weekCalendar.dateInterval(of: .weekOfYear, for: clock())
        return state.dailyReading.filter { week?.contains($0.date) == true }.reduce(0) { $0 + $1.seconds }
    }
    var weeklyWords: Int {
        guard let week = weekCalendar.dateInterval(of: .weekOfYear, for: clock()) else { return 0 }
        return state.vocabulary.values.filter { $0.firstSeenAt.map(week.contains) == true }.count
    }

    var seenWords: [LearningWord] { catalog.words.filter { wordRecord(for: $0.lemma) != nil } }
    var seenCountForLevel: Int { wordsForLevel.filter { wordRecord(for: $0.lemma) != nil }.count }
    var weeklySummary: String? { state.weeklySummary?.text }
    var hasCurrentWeeklySummary: Bool {
        guard let summary = state.weeklySummary else { return false }
        return weekCalendar.isDate(summary.date, equalTo: clock(), toGranularity: .weekOfYear)
    }
    func saveWeeklySummary(_ text: String) {
        write { $0.weeklySummary = LearningWeeklySummary(date: clock(), text: text) }
    }

    var weeklyMinutesByDay: [LearningDailyMinutes] {
        let calendar = weekCalendar
        guard let week = calendar.dateInterval(of: .weekOfYear, for: clock()) else { return [] }
        return (0..<7).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: week.start) else { return nil }
            let seconds = state.dailyReading.first { calendar.isDate($0.date, inSameDayAs: date) }?.seconds ?? 0
            let newWords = state.vocabulary.values.filter {
                $0.firstSeenAt.map { calendar.isDate(date, inSameDayAs: $0) } ?? false
            }.count
            return LearningDailyMinutes(date: date, minutes: seconds / 60, newWords: newWords)
        }
    }

    @discardableResult
    func setLevel(_ level: LearningLevel) -> Bool { write { $0.level = level } }
    func updateSettings(nickname: String, slow: Bool, dailyLimit: Int?) {
        write {
            $0.nickname = String(nickname.trimmingCharacters(in: .whitespacesAndNewlines).prefix(12))
            $0.slowSpeech = slow
            $0.dailyLimit = dailyLimit.flatMap { [15, 30, 45].contains($0) ? $0 : nil }
        }
    }
    func hide(_ storyID: String) {
        let template = stories.first(where: { $0.id == storyID })?.templateID
        write {
            $0.hiddenStoryIDs.insert(storyID)
            if let template { $0.hiddenStoryIDs.insert(template) }
        }
    }
    func clearLearning() -> Bool {
        guard write(retainInMemory: false, { $0 = LearningState() }) else { return false }
        dataRevision = UUID()
        if !inMemory, let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let artwork = root.appendingPathComponent("LevelTales/LearningIllustrations", isDirectory: true)
            do {
                if FileManager.default.fileExists(atPath: artwork.path) {
                    try FileManager.default.removeItem(at: artwork)
                }
            } catch {
                message = "学习记录已清除。部分本机插图未能删除，请重试。"
                return false
            }
        }
        return true
    }
    func wordRecord(for lemma: String) -> LearningWordRecord? { state.vocabulary[normalLemma(lemma)] }

    func dueWords(for level: LearningLevel, limit: Int) -> [LearningWord] {
        guard limit > 0 else { return [] }
        let date = clock()
        let words = catalog.words(for: level)
        let due = catalog.words.filter { $0.level <= level }.compactMap { word -> (LearningWord, Date)? in
            guard let record = wordRecord(for: word.lemma), !record.mastered,
                  let deadline = record.dueAt, deadline <= date else { return nil }
            return (word, deadline)
        }.sorted { $0.1 == $1.1 ? $0.0.frequencyRank < $1.0.frequencyRank : $0.1 < $1.1 }
        let reviews = due.prefix(max(1, limit / 2)).map(\.0)
        let new = words.filter { wordRecord(for: $0.lemma) == nil }.sorted { $0.frequencyRank < $1.frequencyRank }
        return reviews + Array(new.prefix(max(0, limit - reviews.count)))
    }

    @discardableResult
    func save(_ story: LearningStory) -> Bool {
        guard !state.stories.contains(where: { $0.id == story.id }) else { return true }
        return write(retainInMemory: true) { next in
            let date = clock()
            next.stories.insert(story, at: 0)
            for word in story.newWords {
                let lemma = normalLemma(word)
                var record = next.vocabulary[lemma] ?? LearningWordRecord()
                guard record.storyIDs.insert(story.templateID ?? story.id).inserted else { continue }
                record.firstSeenAt = record.firstSeenAt ?? date
                let days = [1, 3, 7][min(2, record.storyIDs.count - 1)]
                record.dueAt = Calendar.current.date(byAdding: .day, value: days, to: date)
                next.vocabulary[lemma] = record
            }
        }
    }

    func progress(storyID: String, page: Int, elapsed: Double, completed: Bool = false) {
        guard let story = stories.first(where: { $0.id == storyID }), !story.paragraphs.isEmpty else { return }
        let date = clock()
        write(retainInMemory: true) { next in
            let previous = next.sessions.first { $0.storyID == storyID }
            var session = previous ?? LearningSession(storyID: storyID, updatedAt: date)
            let duration = elapsed.isFinite ? max(elapsed, 0) : 0
            let lastPage = LearningReadingText.pages(in: story.paragraphs).count - 1
            session.page = max(0, min(page, lastPage))
            session.activeSeconds += duration
            if duration > 0 {
                if let index = next.dailyReading.firstIndex(where: { sameDay($0.date) }) {
                    next.dailyReading[index].seconds += duration
                } else {
                    next.dailyReading.append(.init(date: date, seconds: duration))
                }
            }
            session.updatedAt = date
            if completed, session.completedAt == nil {
                session.completedAt = date
            }
            next.sessions.removeAll { $0.storyID == storyID }
            next.sessions.insert(session, at: 0)
        }
    }

    func reportQuiz(storyID: String, lemma: String?, correct: Bool) {
        guard let story = state.stories.first(where: { $0.id == storyID }) else { return }
        let normalized = lemma.map(normalLemma)
        write(retainInMemory: true) { next in
            next.answers.append(LearningAnswer(storyID: storyID, lemma: normalized, correct: correct, date: clock()))
            if correct, let normalized, story.newWords.map(normalLemma).contains(normalized),
               var record = next.vocabulary[normalized], record.correctAnswers == 0 {
                record.correctAnswers = 1
                next.vocabulary[normalized] = record
            }
        }
    }

    func planLearningUnit(id: String) {
        editToday { if !$0.planned.contains(id) { $0.planned.append(id) } }
    }
    func removeLearningUnitFromPlan(id: String) {
        editToday { $0.planned.removeAll { $0 == id } }
    }
    func completeActivity(id: String) {
        editToday { $0.completed.insert(id) }
    }
    func isActivityComplete(id: String) -> Bool {
        state.activityDays.first(where: { sameDay($0.date) })?.completed.contains(id) == true
    }

    private func normalLemma(_ word: String) -> String { catalog.word(for: word)?.lemma ?? word.lowercased() }
    private func sameDay(_ date: Date) -> Bool { Calendar.current.isDate(date, inSameDayAs: clock()) }

    private func editToday(_ apply: (inout LearningActivityDay) -> Void) {
        write { next in
            if let index = next.activityDays.firstIndex(where: { sameDay($0.date) }) {
                apply(&next.activityDays[index])
            } else {
                var day = LearningActivityDay(date: clock())
                apply(&day)
                next.activityDays.append(day)
            }
        }
    }

    @discardableResult
    private func write(retainInMemory: Bool = false, _ apply: (inout LearningState) -> Void) -> Bool {
        guard readable else { return false }
        var next = state
        apply(&next)
        do {
            try persist(next)
            state = next
            message = nil
            return true
        } catch {
            if retainInMemory {
                state = next
                message = "已保留本次进度，暂未写入设备。后续操作会重试保存。"
                return true
            }
            message = "未能保存，请检查设备存储后重试。"
            return false
        }
    }

    private func persist(_ snapshot: LearningState) throws {
        guard !inMemory else { return }
        #if canImport(SwiftData)
        guard let context = container?.mainContext else { throw CocoaError(.fileWriteUnknown) }
        do {
            let payload = try JSONEncoder().encode(snapshot)
            if let saved = try context.fetch(FetchDescriptor<StoredLearningProgress>()).first {
                saved.payload = payload
            } else {
                context.insert(StoredLearningProgress(payload: payload))
            }
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        #endif
    }
}

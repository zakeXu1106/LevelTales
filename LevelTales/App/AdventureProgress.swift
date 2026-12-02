import Foundation

enum AdventureExperience: String, Codable, CaseIterable, Identifiable {
    case beginner, words, sentences, unsure
    var id: Self { self }
    var label: String {
        switch self {
        case .beginner: "刚接触英语"
        case .words: "认识一些词"
        case .sentences: "能读短句"
        case .unsure: "暂不确定"
        }
    }
}

struct AdventureAvatar: Codable, Equatable {
    enum Hair: String, Codable, CaseIterable, Identifiable {
        case curls, fringe, bun
        var id: Self { self }
        var label: String {
            switch self {
            case .curls: "卷发"
            case .fringe: "刘海"
            case .bun: "发髻"
            }
        }
    }

    enum Outfit: String, Codable, CaseIterable, Identifiable {
        case mint, sky, coral
        var id: Self { self }
        var label: String {
            switch self {
            case .mint: "薄荷绿"
            case .sky: "天空蓝"
            case .coral: "珊瑚橘"
            }
        }
    }

    var hair: Hair = .curls
    var outfit: Outfit = .mint
}

// Keep the first four raw values stable for saved V1.4 milestones and progress.
enum BreakfastLevel: Int, Codable, CaseIterable, Identifiable {
    case cup = 0, request = 1, story = 2, share = 3
    case parkBall = 4, parkRequest = 5, parkStory = 6, parkShare = 7
    case rainBoots = 8, rainRequest = 9, rainStory = 10, rainShare = 11

    var id: Int { rawValue }
    var chapter: AdventureChapter {
        switch self {
        case .cup, .request, .story, .share: .breakfast
        case .parkBall, .parkRequest, .parkStory, .parkShare: .park
        case .rainBoots, .rainRequest, .rainStory, .rainShare: .rain
        }
    }
    var title: String { lesson.title }
    var icon: String { lesson.icon }
    var togetherPrompt: String { lesson.togetherPrompt }
    var modelLine: String { lesson.modelLine }
    var target: AdventureTerm { lesson.target }
    var storyPages: [String] { lesson.storyPages }
    var storyIcons: [String] { lesson.storyIcons }
    var isStory: Bool { !storyPages.isEmpty }
}

struct AdventureMilestone: Codable, Equatable, Identifiable {
    let level: BreakfastLevel
    let date: Date
    let seconds: Double
    var id: Int { level.id }
}

struct AdventureSkill: Codable, Equatable {
    private(set) var correctCount = 0
    private(set) var missedCount = 0
    private(set) var pendingReview = false
    private(set) var lastAttempt: Date?
    private(set) var lastMiss: Date?

    mutating func record(correct: Bool, isReview: Bool, date: Date) {
        if correct {
            if correctCount < Int.max { correctCount += 1 }
            if isReview { pendingReview = false }
        } else {
            if missedCount < Int.max { missedCount += 1 }
            pendingReview = true
            lastMiss = date
        }
        lastAttempt = date
    }
}

struct AdventureProgress: Codable, Equatable {
    var experience: AdventureExperience
    var avatar = AdventureAvatar()
    private(set) var completedCount = 0
    private(set) var milestones: [AdventureMilestone]?
    private var vocabulary: [AdventureTerm: AdventureSkill]?

    init(experience: AdventureExperience, avatar: AdventureAvatar = AdventureAvatar()) {
        self.experience = experience
        self.avatar = avatar
    }

    var next: BreakfastLevel? { BreakfastLevel(rawValue: completedCount) }
    func isComplete(_ level: BreakfastLevel) -> Bool { level.rawValue < completedCount }
    func canOpen(_ level: BreakfastLevel) -> Bool { isComplete(level) || next == level }
    func hasFinished(_ chapter: AdventureChapter) -> Bool { chapter.levels.allSatisfy(isComplete) }

    func skill(for term: AdventureTerm) -> AdventureSkill { vocabulary?[term] ?? AdventureSkill() }

    var needsReview: [AdventureTerm] {
        AdventureTerm.allCases.filter { skill(for: $0).pendingReview }.sorted { first, second in
            let firstMiss = skill(for: first).lastMiss ?? .distantPast
            let secondMiss = skill(for: second).lastMiss ?? .distantPast
            return firstMiss == secondMiss ? first.rawValue < second.rawValue : firstMiss < secondMiss
        }
    }

    mutating func recordAttempt(question: AdventureQuestion, correct: Bool, on date: Date = .now) {
        var updated = vocabulary ?? [:]
        updated[question.target, default: AdventureSkill()].record(correct: correct, isReview: question.isReview, date: date)
        vocabulary = updated
    }

    func tier(readingLevel: Int?) -> AdventureTier {
        let base: AdventureTier
        switch readingLevel ?? 0 {
        case 1...2: base = .guided
        case 3...4: base = .practice
        case 5...6: base = .challenge
        default:
            switch experience {
            case .beginner, .unsure: base = .guided
            case .words: base = .practice
            case .sentences: base = .challenge
            }
        }
        if needsReview.count >= 2 {
            return base == .challenge ? .practice : .guided
        }
        return base
    }

    func plan(for level: BreakfastLevel, readingLevel: Int?) -> AdventureLessonPlan {
        let lesson = level.lesson
        let tier = skill(for: lesson.target).pendingReview ? .guided : tier(readingLevel: readingLevel)
        let priorTerms = Set(BreakfastLevel.allCases.filter {
            $0.rawValue < level.rawValue && isComplete($0)
        }.map(\.target))
        let reviewTerm = needsReview.first { priorTerms.contains($0) && $0 != lesson.target }
        let review = reviewTerm.map { AdventureQuestion.review($0, at: level) }
        var pages = lesson.storyPages
        var icons = lesson.storyIcons
        if let reviewTerm, level.isStory {
            pages.append(reviewTerm.recapLine)
            icons.append(reviewTerm.icon)
        }
        return AdventureLessonPlan(tier: tier, quiz: lesson.question(for: tier), review: review,
                                   storyPages: pages, storyIcons: icons)
    }

    @discardableResult
    mutating func complete(_ level: BreakfastLevel, on date: Date = .now, duration: Double = 0) -> Bool {
        guard next == level else { return false }
        completedCount += 1
        var recorded = milestones ?? []
        recorded.append(AdventureMilestone(level: level, date: date, seconds: duration.isFinite ? max(0, duration) : 0))
        milestones = recorded
        return true
    }
}

struct AdventureProgressRepository {
    let preferences: UserDefaults

    private func key(_ profile: UUID) -> String { "learning.adventure.v1." + profile.uuidString }

    private func backupKey(_ profile: UUID) -> String { "learning.adventure.v1.backup." + profile.uuidString }

    func load(profile: UUID) -> AdventureProgress? {
        try? loadForUpgrade(profile: profile)
    }

    func loadForUpgrade(profile: UUID) throws -> AdventureProgress? {
        let storedKey = key(profile)
        guard let data = preferences.object(forKey: storedKey) else { return nil }
        guard let bytes = data as? Data else { throw UpgradeError.invalidSnapshot }
        let result = try decode(bytes)
        // V1.4 data is readable as-is. Keep the exact original before a future gameplay save.
        if preferences.object(forKey: backupKey(profile)) == nil {
            preferences.set(bytes, forKey: backupKey(profile))
        }
        return result
    }

    func restoreBackup(profile: UUID) throws -> AdventureProgress {
        guard let data = preferences.data(forKey: backupKey(profile)) else {
            throw UpgradeError.invalidSnapshot
        }
        let progress = try decode(data)
        preferences.set(data, forKey: key(profile))
        return progress
    }

    func save(_ progress: AdventureProgress, profile: UUID) throws {
        if preferences.object(forKey: key(profile)) != nil { _ = try loadForUpgrade(profile: profile) }
        preferences.set(try JSONEncoder().encode(progress), forKey: key(profile))
    }

    func remove(profile: UUID) {
        preferences.removeObject(forKey: key(profile))
        preferences.removeObject(forKey: backupKey(profile))
    }

    private func decode(_ data: Data) throws -> AdventureProgress {
        let progress = try JSONDecoder().decode(AdventureProgress.self, from: data)
        guard (0...BreakfastLevel.allCases.count).contains(progress.completedCount) else {
            throw UpgradeError.invalidSnapshot
        }
        return progress
    }

    enum UpgradeError: Error {
        case invalidSnapshot
    }
}

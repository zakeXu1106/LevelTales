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

enum BreakfastLevel: Int, Codable, CaseIterable, Identifiable {
    case cup, request, story, share
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .cup: "找到杯子"
        case .request: "请给我一点水"
        case .story: "读早餐绘本"
        case .share: "帮朋友准备早餐"
        }
    }

    var icon: String {
        switch self {
        case .cup: "cup.and.saucer.fill"
        case .request: "drop.fill"
        case .story: "book.fill"
        case .share: "heart.fill"
        }
    }

    var togetherPrompt: String {
        switch self {
        case .cup: "家长拿起一个空杯子，说 Cup. 请孩子看一看或指一指。"
        case .request: "家长用手势表示想喝水，再说 Water, please. 给孩子一点时间，用动作或声音回应。"
        case .story: "家长读完三页，再和孩子一起指一指故事里的杯子。"
        case .share: "用玩具当朋友。家长递出空杯说 Here you are. 和孩子轮流做这个动作。"
        }
    }

    var modelLine: String {
        switch self {
        case .cup: "Cup."
        case .request: "Water, please."
        case .story: "Here is a cup."
        case .share: "Here you are."
        }
    }
}

struct AdventureMilestone: Codable, Equatable, Identifiable {
    let level: BreakfastLevel
    let date: Date
    let seconds: Double
    var id: Int { level.id }
}

struct AdventureProgress: Codable, Equatable {
    var experience: AdventureExperience
    var avatar = AdventureAvatar()
    private(set) var completedCount = 0
    private(set) var milestones: [AdventureMilestone]?

    var next: BreakfastLevel? { BreakfastLevel(rawValue: completedCount) }
    func isComplete(_ level: BreakfastLevel) -> Bool { level.rawValue < completedCount }
    func canOpen(_ level: BreakfastLevel) -> Bool { isComplete(level) || next == level }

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

    func load(profile: UUID) -> AdventureProgress? {
        guard let data = preferences.data(forKey: key(profile)),
              let result = try? JSONDecoder().decode(AdventureProgress.self, from: data),
              (0...BreakfastLevel.allCases.count).contains(result.completedCount) else { return nil }
        return result
    }

    func save(_ progress: AdventureProgress, profile: UUID) throws {
        preferences.set(try JSONEncoder().encode(progress), forKey: key(profile))
    }
}

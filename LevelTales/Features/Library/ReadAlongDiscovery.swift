import Foundation

enum ReadAlongLanguage: String, CaseIterable, Identifiable, Codable {
    case chinese = "zh-CN", english = "en-US"
    var id: Self { self }
    var title: String { self == .chinese ? "中文故事" : "English Stories" }
    var badge: String { self == .chinese ? "中" : "EN" }

    init(locale: String) { self = locale.hasPrefix("zh") ? .chinese : .english }
}

enum ReadAlongTopic: String, CaseIterable, Identifiable, Codable {
    case bedtime, animals, habits, adventure
    var id: Self { self }
    var title: String {
        switch self {
        case .bedtime: "睡前故事"
        case .animals: "动物朋友"
        case .habits: "生活习惯"
        case .adventure: "想象冒险"
        }
    }
    var icon: String {
        switch self {
        case .bedtime: "moon.stars.fill"
        case .animals: "pawprint.fill"
        case .habits: "leaf.fill"
        case .adventure: "paperplane.fill"
        }
    }

    init(category: String) {
        switch category.lowercased() {
        case "bedtime", "睡前", "哄睡安抚", "安抚": self = .bedtime
        case "animals", "动物": self = .animals
        case "habits", "习惯", "日常习惯": self = .habits
        default: self = .adventure
        }
    }
}

enum ReadAlongGreeting: String, Decodable {
    case morning, afternoon, evening, bedtime
    var message: String {
        switch self {
        case .morning: "早上好，今天想听哪个故事？"
        case .afternoon: "下午好，来听个故事休息一下。"
        case .evening: "今晚想听什么？我陪你选。"
        case .bedtime: "困不困呀，听完这本就睡觉。"
        }
    }

    static func at(minute: Int, bedtime: Int) -> Self {
        let hourBefore = (bedtime + 24 * 60 - 60) % (24 * 60)
        let minutesAfterStart = (minute - hourBefore + 24 * 60) % (24 * 60)
        if minutesAfterStart < 60 || minute >= 17 * 60 && minutesAfterStart < 5 * 60 { return .bedtime }
        if minute >= 17 * 60 { return .evening }
        return minute >= 12 * 60 ? .afternoon : .morning
    }
}

struct ReadAlongLocalPreferences {
    static let bedtimeKey = "readAlong.bedtime"
    static let defaultBedtime = 20 * 60
    let profile: UUID
    var preferences: UserDefaults = .standard
    private var playlistKey: String { "readAlong.tonight." + profile.uuidString }

    var tonight: [UUID] {
        get { (preferences.stringArray(forKey: playlistKey) ?? []).compactMap(UUID.init(uuidString:)) }
        nonmutating set { preferences.set(newValue.map(\.uuidString), forKey: playlistKey) }
    }

    func clear() { preferences.removeObject(forKey: playlistKey) }
}

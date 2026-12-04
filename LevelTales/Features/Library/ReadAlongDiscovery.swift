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
        let value = category.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch value {
        case "bedtime", "睡前", "哄睡安抚", "安抚": self = .bedtime
        case "animals", "动物": self = .animals
        case "habits", "习惯", "日常习惯": self = .habits
        default:
            if ["睡前", "晚安", "哄睡"].contains(where: value.contains) { self = .bedtime }
            else if ["动物", "小猫", "小狗"].contains(where: value.contains) { self = .animals }
            else if ["习惯", "刷牙", "洗手"].contains(where: value.contains) { self = .habits }
            else { self = .adventure }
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

    private var narrationKey: String { "readAlong.defaultNarration." + profile.uuidString }

    func narration(for book: UUID) -> String? {
        (preferences.dictionary(forKey: narrationKey) as? [String: String])?[book.uuidString]
    }

    func setNarration(_ edition: String, for book: UUID) {
        var selection = preferences.dictionary(forKey: narrationKey) as? [String: String] ?? [:]
        selection[book.uuidString] = edition
        preferences.set(selection, forKey: narrationKey)
    }

    func clear() {
        for key in [playlistKey, narrationKey] { preferences.removeObject(forKey: key) }
    }
}

enum ReadAlongAgeFilter: String, CaseIterable, Identifiable {
    case all, younger, older
    var id: Self { self }
    var title: String {
        switch self { case .all: "全部年龄"; case .younger: "0–3 岁"; case .older: "3–6 岁" }
    }

    init(months: Int?) {
        self = months.map { $0 < 36 ? .younger : .older } ?? .all
    }

    func matches(minimum: Int, maximum: Int) -> Bool {
        switch self {
        case .all: true
        case .younger: minimum < 36 && maximum >= 0
        case .older: minimum < 72 && maximum >= 36
        }
    }
}

enum ReadAlongVoiceFilter: Equatable {
    case all, device, family(String)

    func matches(_ voiceIDs: [String]) -> Bool {
        switch self {
        case .all, .device: true
        case let .family(id): voiceIDs.contains(id)
        }
    }
}

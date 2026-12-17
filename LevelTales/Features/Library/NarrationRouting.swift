import Foundation

enum NarratorRole: String, Codable, CaseIterable {
    case bedtime, storyDay = "story_day", dad, english = "english_native"
    case child = "child_character", family = "family_clone"

    var title: String {
        switch self {
        case .bedtime: "睡前姐姐"
        case .storyDay: "故事姐姐"
        case .dad: "故事爸爸"
        case .english: "英文原声"
        case .child: "小伙伴"
        case .family: "家人的声音"
        }
    }
}

enum StoryScene: String, Codable, CaseIterable {
    case bedtime, daytime, anytime
    var title: String {
        switch self {
        case .bedtime: "睡前"
        case .daytime: "白天"
        case .anytime: "随时"
        }
    }
}

struct NarrationContext {
    enum Language: String { case zh, en, mixed = "zh_en_mixed" }
    enum Segment: String { case narration, dialogue = "character_dialogue", question = "interaction_question" }

    struct Metadata: Decodable {
        let scene: StoryScene
        let emotion: String
        let tags: [String]
    }

    static let catalog: [String: Metadata] = {
        guard let url = ReadAlongBook.media("voice-scenes.json"), let bytes = try? Data(contentsOf: url),
              let result = try? JSONDecoder().decode([String: Metadata].self, from: bytes) else { return [:] }
        return result
    }()

    let language: Language
    let scene: StoryScene
    let emotion: String
    let tags: [String]
    var key: String { language.rawValue + "/" + scene.rawValue }

    init(language: Language, scene: StoryScene = .anytime, emotion: String = "habit", tags: [String] = []) {
        self.language = language
        self.scene = scene
        self.emotion = emotion
        self.tags = tags
    }

    init(version: UUID, locale: String) {
        let meta = Self.catalog[version.uuidString.lowercased()]
        self.init(language: locale == "zh_en_mixed" ? .mixed : locale.hasPrefix("en") ? .en : .zh,
                  scene: meta?.scene ?? .anytime, emotion: meta?.emotion ?? "habit", tags: meta?.tags ?? [])
    }
}

struct NarratorSettings: Codable, Equatable {
    enum Accent: String, Codable { case us, gb }
    // Optional for settings saved before per-book voice selection.
    private(set) var tracks: [UUID: String]?

    mutating func pickTrack(_ voice: String?, version: UUID) {
        if tracks == nil { tracks = [:] }
        tracks?[version] = voice
    }

    var preferFamily = true
    var englishFamily = true
    var includeDad = false
    var accent = Accent.us
    var start = 19 * 60
    var end = 7 * 60
    var choices: [String: NarratorRole] = [:]

    static func key(owner: String?) -> String {
        ProductScope.current.preferenceKey("readAlong.narrator.v1." + (owner ?? "guest"))
    }

    static func load(owner: String?, defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key(owner: owner)),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }

    func save(owner: String?, defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key(owner: owner))
    }

    func isNight(_ minute: Int) -> Bool {
        start <= end ? (start..<end).contains(minute) : minute >= start || minute < end
    }

    static func localMinute(_ date: Date = .now) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    func options(_ book: NarrationContext, months: Int?, hasFamily: Bool) -> [NarratorRole] {
        var list: [NarratorRole] = hasFamily ? [.family, .bedtime] : [.bedtime]
        if let months, months < 12 { return list }
        list += [.storyDay, .dad]
        if book.language == .en { list.append(.english) }
        return list
    }

    // Resolve once on opening a book. Page transitions must not re-evaluate the clock.
    func select(_ book: NarrationContext, months: Int?, hasFamily: Bool, minute: Int,
                manual: NarratorRole? = nil, segment: NarrationContext.Segment = .narration) -> NarratorRole {
        if segment != .narration, (months ?? 0) >= 24 { return .child }
        if let choice = manual ?? choices[book.key],
           options(book, months: months, hasFamily: hasFamily).contains(choice) { return choice }
        if hasFamily && preferFamily && (book.language != .en || englishFamily) { return .family }
        if let months, months < 12 { return .bedtime }
        if book.language == .en { return .english }
        if book.scene == .bedtime || ["soothing", "family"].contains(book.emotion) || isNight(minute) { return .bedtime }
        if includeDad && (book.emotion == "knowledge" || !Set(book.tags).isDisjoint(with: ["爸爸", "勇气", "探索"])) {
            return .dad
        }
        return ["lively", "adventure", "funny"].contains(book.emotion) ? .storyDay : .bedtime
    }
}

struct NarrationVariant: Equatable {
    let role: NarratorRole
    let accent: NarratorSettings.Accent
    var backup = false

    var key: String {
        role.rawValue + (role == .english ? "-" + accent.rawValue : "") + (backup ? "-fallback" : "")
    }
    var title: String {
        role == .english ? (accent == .us ? "英文原声 · 美式" : "英文原声 · 英式") : role.title
    }
    var candidates: [Self] {
        var other = self
        other.backup = true
        let sleep = Self(role: .bedtime, accent: accent)
        return role == .bedtime ? [self, other] : [self, other] + sleep.candidates
    }
}

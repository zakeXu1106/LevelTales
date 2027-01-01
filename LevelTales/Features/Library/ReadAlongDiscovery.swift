import Foundation

enum ReadAlongLanguage: String, CaseIterable, Identifiable, Codable {
    case chinese = "zh-CN", english = "en-US"
    var id: Self { self }
    var title: String { self == .chinese ? "中文故事" : "English Stories" }
    var badge: String { self == .chinese ? "中" : "EN" }

    init(locale: String) { self = locale.hasPrefix("zh") ? .chinese : .english }
}

enum StoryHomeAction {
    case create, family

    var title: String { self == .create ? "宝贝当主角" : "爸妈的声音" }
    var badge: String { self == .create ? "AI 创作" : "AI 复刻" }

    func badgeText(preview: Bool) -> String {
        preview ? (self == .create ? "专属定制" : "模拟试听") : badge
    }

    func subtitle(preview: Bool) -> String {
        self == .create ? "为宝贝定制一本绘本" : "不在身边，也能说晚安"
    }

    func spokenLabel(preview: Bool) -> String {
        [title, badgeText(preview: preview), subtitle(preview: preview)].joined(separator: "，")
    }
}

enum ReadAlongCatalogAccess {
    static let previewMessage = "试听 3 本 · 登录后解锁全部 \(ReadAlongBook.shelf.count) 本"
    static let previewRevisions: Set<UUID> = Set([
        "8a42dc0e-23af-57af-ad78-8a7570b3fab2",
        "919efede-0699-58c4-a1c8-404226aedb23",
        "30264c1b-c076-5d2f-8b05-bb5347270129",
    ].compactMap(UUID.init(uuidString:)))

    static func permits(_ version: UUID, bundled: Bool, signedIn: Bool) -> Bool {
        !bundled || signedIn || previewRevisions.contains(ReadAlongBook.shelfVersion(for: version))
    }
}

/// A book can match several shelves. Promote it once, only within the visible set.
struct ReadAlongShelfPlan {
    enum Badge { case resume, daily }
    let order: [UUID]
    let badges: [UUID: Badge]

    init(visible: [UUID], unfinished: [UUID], daily: UUID?) {
        var remaining = Set(visible)
        var result = [UUID]()
        var labels = [UUID: Badge]()
        for version in unfinished where remaining.remove(version) != nil {
            result.append(version)
            labels[version] = .resume
        }
        if let daily, remaining.remove(daily) != nil {
            result.append(daily)
            labels[daily] = .daily
        }
        result.append(contentsOf: visible.filter { remaining.remove($0) != nil })
        order = result
        badges = labels
    }
}

enum ReadAlongLanguageRange: String, CaseIterable, Identifiable {
    case all, chinese, english
    static let dailyKey = ProductScope.current.preferenceKey("readAlong.dailyLanguageRange")
    static func initialValue(preferences: UserDefaults = .standard) -> Self {
        if let value = preferences.string(forKey: dailyKey).flatMap(Self.init(rawValue:)) { return value }
        return preferences.string(forKey: "readAlong.randomLanguageRange").flatMap(Self.init(rawValue:)) ?? .all
    }
    var id: Self { self }
    var title: String {
        switch self {
        case .all: "所有"
        case .chinese: "中文"
        case .english: "英文"
        }
    }

    var language: ReadAlongLanguage? {
        switch self {
        case .all: nil
        case .chinese: .chinese
        case .english: .english
        }
    }

    func includes(_ candidate: ReadAlongLanguage) -> Bool {
        language.map { $0 == candidate } ?? true
    }

    func pool<Item>(_ books: [Item], languageOf: (Item) -> ReadAlongLanguage) -> [Item] {
        books.filter { includes(languageOf($0)) }
    }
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
        if minutesAfterStart < 60 ||
            (minute >= 17 * 60 || minute < 5 * 60) && minutesAfterStart < 5 * 60 { return .bedtime }
        if minute >= 17 * 60 { return .evening }
        return minute >= 12 * 60 ? .afternoon : .morning
    }
}

enum ReadAlongHomePresentation {
    static func ageBand(months: Int?) -> String {
        switch months ?? 36 {
        case ..<24: "0-23"
        case 24..<48: "24-47"
        case 48..<72: "48-71"
        default: "72+"
        }
    }

    static func canAccess(owner: String?, current: String?) -> Bool {
        owner == nil || (owner?.isEmpty == false && owner == current)
    }

    static let watercolorVersion = UUID(uuidString: "8a42dc0e-23af-57af-ad78-8a7570b3fab2")

    static func usesBedtime(minute: Int, bedtime: Int) -> Bool {
        let morning = 5 * 60
        return bedtime < morning ? (bedtime..<morning).contains(minute) : minute >= bedtime || minute < morning
    }

    static func following(playlist: Bool, tonight: [UUID]) -> [UUID] {
        playlist ? Array(tonight.dropFirst()) : []
    }

    // Zero means no time limit. The home shortcut always passes an empty queue.
    static func bedtimeMinutes(evening: Bool) -> Int? { evening ? 0 : nil }

    static func qualifies(seconds: Double, completedPage: Bool, finishedAudio: Bool) -> Bool {
        completedPage || finishedAudio || (seconds.isFinite && seconds >= 10)
    }

    // Only an empty listening history falls back to recommendations.
    static func bannerOrder(visible: [UUID], recent: [UUID], tonight: [UUID],
                            daily: UUID?, evening: Bool) -> [UUID] {
        var remaining = Set(visible)
        var titles = Set<UUID>()
        var result = [UUID]()
        for version in recent where remaining.contains(version) {
            if titles.insert(ReadAlongBook.shelfVersion(for: version)).inserted {
                result.append(version)
                if result.count == 5 { break }
            }
        }
        if !result.isEmpty { return result }
        let suggestions = (evening ? tonight : []) + [daily].compactMap { $0 } + visible
        for version in suggestions {
            if result.count >= 3 { break }
            if remaining.remove(version) != nil { result.append(version) }
        }
        return result
    }

    static func featured(visible: [UUID], unfinished: UUID?, tonight: [UUID], daily: UUID?,
                         evening: Bool) -> UUID? {
        bannerOrder(visible: visible, recent: [unfinished].compactMap { $0 },
                    tonight: tonight, daily: daily, evening: evening).first
    }
}

struct ReadAlongLocalPreferences {
    static let bedtimeKey = ProductScope.current.preferenceKey("readAlong.bedtime")
    static let defaultBedtime = 20 * 60 + 30
    let profile: UUID
    var preferences: UserDefaults = .standard
    private var playlistKey: String { "readAlong.tonight." + profile.uuidString }

    var tonight: [UUID] {
        get { (preferences.stringArray(forKey: playlistKey) ?? []).compactMap(UUID.init(uuidString:)) }
        nonmutating set { preferences.set(newValue.map(\.uuidString), forKey: playlistKey) }
    }

    var activityKey: String { "readAlong.activity." + profile.uuidString }

    var storyInterests: [String] {
        get {
            let stored = preferences.stringArray(forKey: activityKey + ".tags")
                ?? preferences.stringArray(forKey: "preview.interests." + profile.uuidString) ?? []
            return Self.validInterests(stored)
        }
        nonmutating set { preferences.set(Self.validInterests(newValue), forKey: activityKey + ".tags") }
    }

    private static func validInterests(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return Array(values.filter { FamilyLength.tags.contains($0) && seen.insert($0).inserted }.prefix(3))
    }

    var activity: ReadAlongActivity {
        get {
            guard let data = preferences.data(forKey: activityKey) else { return .init() }
            return (try? JSONDecoder().decode(ReadAlongActivity.self, from: data)) ?? .init()
        }
        nonmutating set {
            if let data = try? JSONEncoder().encode(newValue) { preferences.set(data, forKey: activityKey) }
        }
    }

    private var coReadingKey: String { "readAlong.coReading." + profile.uuidString }

    var coReading: ReadAlongCoReadingLog {
        get {
            guard let data = preferences.data(forKey: coReadingKey) else { return .init() }
            return (try? JSONDecoder().decode(ReadAlongCoReadingLog.self, from: data)) ?? .init()
        }
        nonmutating set {
            if let data = try? JSONEncoder().encode(newValue) { preferences.set(data, forKey: coReadingKey) }
        }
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
        preferences.removeObject(forKey: activityKey + ".editions")
        preferences.removeObject(forKey: activityKey + ".familyBookmarks")
        for book in CottageSample.collection {
            preferences.removeObject(forKey: activityKey + ".personal." + book.id)
        }
        preferences.removeObject(forKey: activityKey + ".moonLetter")
        try? FileManager.default.removeItem(at: goodnightFile)
        try? FileManager.default.removeItem(at: narrationRoot)
        preferences.removeObject(forKey: activityKey + ".pace")
        preferences.removeObject(forKey: activityKey + ".spokenName")
        preferences.removeObject(forKey: "preview.interests." + profile.uuidString)
        preferences.removeObject(forKey: activityKey + ".tags")
        preferences.removeObject(forKey: activityKey + ".cartoon")
        preferences.removeObject(forKey: activityKey + ".personalName")
        preferences.removeObject(forKey: activityKey + ".heroName")
        preferences.removeObject(forKey: activityKey + ".breeze")
        preferences.removeObject(forKey: activityKey + ".ending")
        preferences.removeObject(forKey: activityKey + ".closingScope")
        for key in [playlistKey, narrationKey, activityKey, activityKey + ".look", activityKey + ".look5", activityKey + ".books.v3", activityKey + ".confirmed.v3", activityKey + ".storyGuides.v1", coReadingKey] { preferences.removeObject(forKey: key) }
    }
}

enum ReadAlongAgeFilter: String, CaseIterable, Identifiable, Codable {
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

    func matches(_ voiceIDs: [String], hasDeviceNarration: Bool) -> Bool {
        switch self {
        case .all: true
        case .device: hasDeviceNarration
        case let .family(id): voiceIDs.contains(id)
        }
    }
}

struct ReadAlongEditorial: Decodable {
    struct Entry: Decodable {
        let day: String
        let age: ReadAlongAgeFilter
        let language: ReadAlongLanguage
        let versionId: UUID
    }

    var greetings: [String: String] = [:]
    var recommendations: [Entry] = []

    struct Candidate {
        let id: UUID
        let revision: UUID
        let language: ReadAlongLanguage
        let age: ReadAlongAgeFilter
    }

    private static func isoDay(_ date: Date, timeZone: TimeZone) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    func choose(from books: [Candidate], age: ReadAlongAgeFilter, history: [UUID: Date],
                at now: Date = .now, calendar: Calendar = .current,
                range: ReadAlongLanguageRange = .all) -> UUID? {
        let today = calendar.startOfDay(for: now)
        let limit = calendar.date(byAdding: .day, value: -7, to: today) ?? today
        let day = Self.isoDay(now, timeZone: calendar.timeZone)
        let epoch = Date(timeIntervalSince1970: 0)
        let offset = calendar.dateComponents([.day], from: calendar.startOfDay(for: epoch), to: today).day ?? 0
        let rotation: ReadAlongLanguage = offset.isMultiple(of: 2) ? .chinese : .english
        let language = range.language ?? rotation
        let available = books.filter { book in
            range.includes(book.language) &&
                !(history[book.id].map { $0 >= limit && $0 < today } ?? false)
        }
        let configured = recommendations.first { $0.day == day && $0.age == age && $0.language == language }
            ?? recommendations.first { $0.day == day && $0.age == .all && $0.language == language }
        if let configured, available.contains(where: { $0.revision == configured.versionId && $0.language == language && (age == .all || $0.age == age || $0.age == .all) }) {
            return configured.versionId
        }
        let ageMatches = available.filter { age == .all || $0.age == age || $0.age == .all }
        let preferred = ageMatches.filter { $0.language == language }
        let eligible = (preferred.isEmpty ? ageMatches : preferred).sorted { $0.revision.uuidString < $1.revision.uuidString }
        guard !eligible.isEmpty else { return nil }
        let dayIndex = range == .all ? offset / 2 : offset
        let index = ((dayIndex % eligible.count) + eligible.count) % eligible.count
        return eligible[index].revision
    }
}

struct ReadAlongCoverage: Codable {
    private var pages: [Int: [ClosedRange<Double>]] = [:]

    mutating func add(page: Int, from start: Double, to end: Double) {
        guard page >= 0, start.isFinite, end.isFinite else { return }
        let low = max(0, start)
        let high = min(1, end)
        guard low < high else { return }
        let ranges = (pages[page, default: []] + [low...high]).sorted { $0.lowerBound < $1.lowerBound }
        var combined = [ClosedRange<Double>]()
        for interval in ranges {
            if let previous = combined.last, interval.lowerBound <= previous.upperBound + 0.002 {
                combined[combined.count - 1] = previous.lowerBound...max(previous.upperBound, interval.upperBound)
            } else { combined.append(interval) }
        }
        pages[page] = combined
    }

    func fraction(pageCount: Int) -> Double {
        guard pageCount > 0 else { return 0 }
        let covered = pages.filter { $0.key < pageCount }.values.flatMap { $0 }
            .reduce(0.0) { $0 + $1.upperBound - $1.lowerBound }
        return min(1, covered / Double(pageCount))
    }
}

struct ReadAlongActivity: Codable {
    var coverage: [UUID: ReadAlongCoverage] = [:]
    var recentDays: [UUID: [Date]] = [:]
    var stars: [UUID] = []
    // Optional fields preserve the original on-device activity format.
    var earned: Int?
    var completions: [UUID: [Date]]?
    var souvenirs: [UUID: String]?
    var perDay: [Date: Int]?
    var lastSurprise: Date?
    var starCount: Int { earned ?? stars.count }
    var hasMastery: Bool { completions?.values.contains { $0.count >= 5 } ?? false }

    func keepsake(_ id: UUID, title: String?) -> String? {
        if let saved = souvenirs?[id] { return CottageItem.currentReward(saved) }
        return title.map { CottageItem.reward(id, title: $0) }
    }

    func unlocked(_ item: CottageItem, books: [UUID: String]) -> Bool {
        if item.isCollection { return starCount >= item.target }
        guard item.selectable else { return false }
        if item.target > 0 && item.target <= starCount { return true }
        return stars.contains { id in
            keepsake(id, title: books[id]) == item.id
        }
    }

    mutating func record(book: UUID, revision: UUID, page: Int, pageCount: Int, from: Double, to: Double,
                         now: Date = .now, title: String? = nil, quiet: Bool = false, minimumCoverage: Double = 0.95) -> Bool {
        guard (0..<max(0, pageCount)).contains(page), from.isFinite, to.isFinite, from < to else { return false }
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: now)
        let expiry = calendar.date(byAdding: .day, value: -7, to: day) ?? day
        recentDays = recentDays.compactMapValues { entries in
            let retained = entries.filter { $0 >= expiry }
            return retained.isEmpty ? nil : retained
        }
        if recentDays[book]?.contains(day) != true { recentDays[book, default: []].append(day) }
        guard completions?[book]?.contains(day) != true else { return false }
        coverage[revision, default: ReadAlongCoverage()].add(page: page, from: from, to: to)
        guard coverage[revision, default: ReadAlongCoverage()].fraction(pageCount: pageCount) >= minimumCoverage else { return false }
        let oldCount = starCount
        if completions == nil { completions = [:] }
        completions?[book, default: []].append(day)
        if !stars.contains(book) {
            stars.append(book)
            if let title {
                if souvenirs == nil { souvenirs = [:] }
                souvenirs?[book] = CottageItem.reward(book, title: title)
            }
        }
        coverage.removeValue(forKey: revision)
        earned = oldCount
        if perDay == nil { perDay = [:] }
        guard (perDay?[day] ?? 0) < 3 else { return false }
        perDay?[day, default: 0] += 1
        earned = oldCount + 1
        if quiet { lastSurprise = day }
        return true
    }

    func recentBefore(_ date: Date, calendar: Calendar = .current) -> [UUID: Date] {
        let start = calendar.startOfDay(for: date)
        return recentDays.compactMapValues { entries in entries.filter { $0 < start }.max() }
    }

    func progress(book: UUID, revision: UUID, pageCount: Int) -> Double {
        if stars.contains(book) { return 1 }
        return coverage[revision]?.fraction(pageCount: pageCount) ?? 0
    }
}

struct ReadAlongPromptCursor: Equatable {
    private(set) var page: Int
    private(set) var sentence = 0

    init(page: Int = 0) { self.page = max(0, page) }

    mutating func movePage(_ offset: Int, pageCount: Int) {
        guard (0..<max(0, pageCount)).contains(page + offset) else { return }
        page += offset
        sentence = 0
    }

    mutating func moveSentence(_ offset: Int, counts: [Int], continueOnNextPage: Bool) {
        guard counts.indices.contains(page) else { return }
        let next = sentence + offset
        if (0..<max(0, counts[page])).contains(next) { sentence = next }
        else if offset == 1 && continueOnNextPage { movePage(1, pageCount: counts.count) }
        else if offset == -1 && continueOnNextPage && page > 0 {
            page -= 1
            sentence = max(0, counts[page] - 1)
        }
    }
}

struct ReadAlongCoReadingLog: Codable {
    private(set) var days: [String: Set<UUID>] = [:]

    mutating func finish(_ book: UUID, at date: Date = .now, calendar: Calendar = .current) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let key = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        days[key, default: []].insert(book)
    }

    var counts: [(day: String, books: Int)] {
        days.map { ($0.key, $0.value.count) }.sorted { $0.day > $1.day }
    }
}

struct CottageItem: Identifiable {
    let id: String
    let name: String
    let slot: String
    let target: Int
    init(_ id: String, _ name: String, _ slot: String, _ target: Int) {
        self.id = id; self.name = name; self.slot = slot; self.target = target
    }

    // Slot IDs and asset numbers are stable across releases. Three starter sets
    // are available to all children. A single milestone releases all three pieces.
    static let defaults = [0, 4, 7]
    static let slots = ["衣服", "帽子", "鞋子"]
    static let prefixes = ["body", "hat", "feet"]
    static let sets: [Self] = [
        .init("set0", "森林探险家", "套装", 0),
        .init("set1", "小小航海家", "套装", 1),
        .init("set2", "醒狮少年", "套装", 8),
        .init("set3", "草莓甜心", "套装", 3),
        .init("set4", "桃花小仙子", "套装", 0),
        .init("set5", "蜂蜜小熊", "套装", 12),
        .init("set6", "云朵小羊", "套装", 5),
        .init("set7", "星月魔法师", "套装", 0),
        .init("set8", "月兔晚安", "套装", 16)
    ]
    static let collection: [Self] = {
        let labels = [
            ["橡果背带裤","水手服","醒狮唐装","草莓围裙","桃花襦裙","蜂蜜开衫","云朵毛衣","星月斗篷","月兔睡衣"],
            ["萌芽帽","水手帽","醒狮帽","草莓帽","桃花发饰","小熊发带","小羊帽","星月巫师帽","垂耳兔帽"],
            ["探险皮靴","航海帆布鞋","祥云布鞋","草莓红皮鞋","莲花绣鞋","焦糖短靴","羊绒靴","星月扣靴","月兔拖鞋"]
        ]
        var items = sets
        for slot in slots.indices {
            for i in sets.indices {
                items.append(Self(prefixes[slot] + String(i), labels[slot][i], slots[slot], sets[i].target))
            }
        }
        return items
    }()
    var isCollection: Bool { Self.collection.contains { $0.id == id } }
    static let all: [Self] = collection + [
        .init("pajamas","星星睡衣","衣服",1), .init("slippers","兔子拖鞋","鞋子",3),
        .init("dino","恐龙帽","帽子",5), .init("turtle","小乌龟","伙伴",8),
        .init("cape","月亮斗篷","衣服",10), .init("night","星空卧室","房间",15),
        .init("spacesuit","宇航服","衣服",20), .init("forest","魔法森林","房间",30),
        .init("crown","故事王冠","帽子",50), .init("bunny","兔耳帽","帽子",0),
        .init("tiger","小老虎帽","帽子",0), .init("pilot","飞行帽","帽子",0),
        .init("bird","小黄鸟","伙伴",0), .init("bear","勇气小熊","伙伴",0),
        .init("bunnyPal","月光兔","伙伴",0), .init("raincoat","阳光雨衣","衣服",0),
        .init("boots","雨靴","鞋子",0), .init("skates","流星鞋","鞋子",0),
        .init("shoes","冠军鞋","鞋子",-1)
    ]

    // Legacy apparel stays in all only for decoding frozen book snapshots.
    var selectable: Bool { isCollection || slot == "伙伴" || slot == "房间" }
    static let wardrobe = all.filter { $0.selectable }

    static func currentReward(_ key: String) -> String {
        switch key {
        case "bunny": return "bunnyPal"
        case "boots", "skates", "raincoat": return "bird"
        case "tiger", "pilot": return "bear"
        default: return key
        }
    }

    private static let rewards: [String: String] = [
        "c1593f4c-0308-5743-aef2-207d2eb8cbc2": "bunnyPal", // 龟兔赛跑
        "ee565e44-f47c-55bb-aca3-3cd276612695": "turtle", // The Tortoise and the Hare
        "c4c6dba6-5c7d-50f0-8353-3118997231f9": "bunnyPal", // 猴子捞月
        "1d5cc609-4d26-50c6-961c-589d7c7834fe": "bear", // 三只小猪
        "b2f6e0f6-4925-5c20-b9ed-7a4697b7b35a": "bear", // The Three Little Pigs
        "8aea5c98-2d7b-5bc7-9d9f-77c50fb58f9d": "bird", // The Little Red Hen
        "36f38117-0294-5d33-a77e-2c974bd26b78": "bear", // The Lion and the Mouse
        "264e29dc-665a-5d6a-a141-325e728ce48a": "bird", // The Ugly Duckling
        "01cbaa69-34ca-5a56-9a14-23c8737abd14": "bird", // The North Wind and the Sun
        "b72b00f2-8171-43bc-988e-ebabcf107134": "turtle", // 龟兔赛跑 · 完整版
    ]

    static func reward(_ book: UUID, title: String) -> String {
        rewards[book.uuidString.lowercased()] ?? souvenir(title)
    }

    static func souvenir(_ title: String) -> String {
        if title.contains("龟兔") || title.contains("Tortoise") { return "bunnyPal" }
        if title.contains("虎") || title.contains("Lion") { return "bear" }
        if title.contains("乌鸦") || title.contains("Crow") { return "bird" }
        if title.contains("月") { return "bunnyPal" }
        if title.contains("猪") || title.contains("Pigs") { return "bear" }
        if title.contains("Duckling") || title.contains("Hen") { return "bird" }
        if title.contains("Sun") { return "bird" }
        if title.contains("龙") { return "bird" }
        return "bear"
    }
}

struct CottageWardrobe: Codable {
    var portrait = 0
    var worn: [String: String] = [:]
    static let names = ["芽芽", "桃桃", "月宝"]

    func heroName(english: Bool) -> String {
        let names = english ? ["Yaya", "Taotao", "Yuebao"] : Self.names
        return names[names.indices.contains(portrait) ? portrait : 0]
    }

    var vintage: Bool?
    var modern: Bool {
        if vintage == true { return false }
        return CottageItem.slots.allSatisfy { slot in
            guard let key = worn[slot] else { return true }
            return CottageItem.collection.contains { $0.id == key && $0.slot == slot }
        }
    }
    var starter: Int { CottageItem.defaults.indices.contains(portrait) ? CottageItem.defaults[portrait] : 0 }
    var fingerprint: String { ([modern ? "v5" : "v4", String(portrait)] + layers).joined(separator: "/") }
    func chosen(_ slot: String) -> String? {
        guard modern else { return worn[slot] }
        if slot == "套装" {
            return CottageItem.sets.first { set in
                let suffix = String(set.id.suffix(1))
                return zip(CottageItem.slots, CottageItem.prefixes).allSatisfy { key, prefix in
                    (worn[key] ?? prefix + String(starter)) == prefix + suffix
                }
            }?.id
        }
        guard let index = CottageItem.slots.firstIndex(of: slot) else { return worn[slot] }
        return worn[slot] ?? CottageItem.prefixes[index] + String(starter)
    }

    mutating func resetClothing() {
        for slot in CottageItem.slots { worn[slot] = nil }
        vintage = nil
    }

    var companionName: String? {
        guard let key = worn["伙伴"] else { return nil }
        return CottageItem.all.first { $0.id == key }?.name
    }

    var storyCastDescription: String {
        let hero = Self.names[Self.names.indices.contains(portrait) ? portrait : 0]
        if let companionName {
            return hero + " · " + companionName
        }
        return hero
    }

    var description: String {
        ([Self.names[portrait]] + layers.compactMap { key in
            CottageItem.all.first { $0.id == key }?.name
        }).joined(separator: " · ")
    }

    func forStory(_ theme: String, automatic: Bool) -> Self {
        var copy = self
        copy.worn["房间"] = nil
        if automatic {
            let night = ["trip","sleep"].contains(theme)
            if modern {
                copy.resetClothing()
                copy = copy.previewing(CottageItem.sets[night ? 7 : 0])
            } else {
                copy.worn["衣服"] = night ? "pajamas" : "cape"
            }
        }
        return copy
    }

    static func snapshot(portrait: Int, layers: [String]) -> Self? {
        guard names.indices.contains(portrait) else { return nil }
        var copy = Self(portrait: portrait)
        for key in layers {
            guard let item = CottageItem.all.first(where: { $0.id == key }),
                  item.slot != "房间", item.slot != "套装", copy.worn[item.slot] == nil else { return nil }
            copy.worn[item.slot] = key
        }
        if layers.contains(where: { key in CottageItem.collection.contains { $0.id == key } }) {
            guard copy.modern, CottageItem.slots.allSatisfy({ copy.worn[$0] != nil }) else { return nil }
        } else { copy.vintage = true }
        return copy
    }

    // The original poses hold props. Switch to the standing rig only for clothing.
    var sprites: [String] {
        let id = String(portrait)
        if modern, let body = chosen("衣服"), let hat = chosen("帽子"), let feet = chosen("鞋子") {
            return ["v5/" + body, "v5/" + feet, "v5/head" + id + "-" + String(hat.suffix(1))]
                + [worn["伙伴"]].compactMap { $0 }
        }
        let clothes = worn["衣服"]
        let shoes = worn["鞋子"]
        let hat = worn["帽子"]
        let friend = worn["伙伴"]
        if clothes == nil && shoes == nil && hat == nil {
            return ["kid" + id] + [friend].compactMap { $0 }
        }
        let body = (shoes == nil ? "" : "short-") + (clothes ?? ("stand" + id))
        return [body, clothes == nil ? nil : "head" + id, hat, shoes, friend].compactMap { $0 }
    }
    var layers: [String] {
        ["衣服","帽子","鞋子","伙伴"].compactMap { chosen($0) }
    }
    func previewing(_ item: CottageItem?) -> Self {
        guard let item else { return self }
        var copy = self
        if item.slot == "套装" {
            copy.resetClothing()
            for (slot, prefix) in zip(CottageItem.slots, CottageItem.prefixes) {
                copy.worn[slot] = prefix + String(item.id.suffix(1))
            }
        } else {
            if CottageItem.slots.contains(item.slot) && modern != item.isCollection { copy.resetClothing() }
            copy.worn[item.slot] = item.id
        }
        return copy
    }

    mutating func toggle(_ item: CottageItem) {
        if chosen(item.slot) != item.id { self = previewing(item) }
        else if item.slot == "套装" { resetClothing() }
        else { worn[item.slot] = nil }
    }
}

extension ReadAlongLocalPreferences {
    func confirmed(_ look: CottageWardrobe) -> Bool {
        preferences.stringArray(forKey: activityKey + ".confirmed.v3")?.contains(look.fingerprint) == true
    }

    func confirm(_ look: CottageWardrobe) {
        let key = activityKey + ".confirmed.v3"
        var saved = preferences.stringArray(forKey: key) ?? []
        if !saved.contains(look.fingerprint) { saved.append(look.fingerprint); preferences.set(saved, forKey: key) }
    }

    func storyOutfit(_ version: UUID) -> CottageWardrobe? {
        let saved = preferences.dictionary(forKey: activityKey + ".books.v3")
        guard let data = saved?[version.uuidString] as? Data,
              let look = try? JSONDecoder().decode(CottageWardrobe.self, from: data) else { return nil }
        let recorded = look.worn.values.filter { $0 != look.worn["房间"] }
        return CottageWardrobe.snapshot(portrait: look.portrait, layers: Array(recorded))
    }

    func remember(_ look: CottageWardrobe, version: UUID) {
        let key = activityKey + ".books.v3"
        var saved = preferences.dictionary(forKey: key) ?? [:]
        guard saved[version.uuidString] == nil else { return }
        guard let frozen = CottageWardrobe.snapshot(portrait: look.portrait, layers: look.layers) else { return }
        saved[version.uuidString] = try? JSONEncoder().encode(frozen)
        preferences.set(saved, forKey: key)
    }

    var outfit: CottageWardrobe {
        get {
            let current = preferences.data(forKey: activityKey + ".look5")
            guard let data = current ?? preferences.data(forKey: activityKey + ".look"),
                  var value = try? JSONDecoder().decode(CottageWardrobe.self, from: data),
                  CottageWardrobe.names.indices.contains(value.portrait) else { return .init() }
            if current == nil || !value.modern { value.resetClothing() }
            return value
        }
        nonmutating set {
            var value = newValue
            if !value.modern { value.resetClothing() }
            preferences.set(try? JSONEncoder().encode(value), forKey: activityKey + ".look5")
        }
    }
}

extension ReadAlongActivity {
    func monthSummary(at date: Date = .now, calendar: Calendar = .current) -> (days: Int, books: Int, repeats: Int) {
        let byBook = (completions ?? [:]).values.map { days in
            Set(days.filter { $0 <= date && calendar.isDate($0, equalTo: date, toGranularity: .month) })
        }.filter { !$0.isEmpty }
        return (Set(byBook.flatMap { $0 }).count, byBook.count, byBook.reduce(0) { $0 + $1.count - 1 })
    }
}

extension ReadAlongLocalPreferences {
    var goodnightFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LevelTales/Goodnight/" + profile.uuidString + ".m4a")
    }
    var ambience: Bool {
        get { preferences.bool(forKey: activityKey + ".breeze") }
        nonmutating set { preferences.set(newValue, forKey: activityKey + ".breeze") }
    }
    var closingScope: String {
        get { preferences.string(forKey: activityKey + ".closingScope") ?? "all" }
        nonmutating set { preferences.set(newValue, forKey: activityKey + ".closingScope") }
    }

    func permitsLocalEnding(for sample: String?, at date: Date = .now) -> Bool {
        guard closingVoice == "local" else { return false }
        switch closingScope {
        case "all": return true
        case "moon-letter": return sample == "moon-letter"
        case let scope where scope.hasPrefix("personal-"): return sample == scope
        default:
            guard let end = TimeInterval(closingScope) else { return false }
            return date.timeIntervalSince1970 < end
        }
    }

    var closingVoice: String {
        get { preferences.string(forKey: activityKey + ".ending") ?? "off" }
        nonmutating set { preferences.set(newValue, forKey: activityKey + ".ending") }
    }
}

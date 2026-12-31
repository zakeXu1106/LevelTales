import CryptoKit
import Foundation

struct ReadAlongBook: Decodable {
    struct Page: Decodable {
        let sentences: [String]
        let starts: [Double]
        let duration: Double?
        let audio: String
        let sha256: String?
        let art: String
        func text(language: String) -> String { sentences.joined(separator: language == "zh-CN" ? "" : " ") }
    }

    let id: UUID
    let versionID: UUID
    let title: String
    let language: String
    let ageBand: String
    let category: String
    let source: String
    let reader: String?
    let storyCode: String?
    let seriesId: UUID?
    let episodeNo: Int?
    let voiceId: String
    let pages: [Page]
    let cover: String?
    let onShelf: Bool?
    let quickVersionID: UUID?

    var coverURL: URL? {
        if let cover, let url = Self.media(cover) { return url }
        guard let first = pages.first else { return nil }
        return Self.media(first.art)
    }

    static let trialVersion = UUID(uuidString: "8a42dc0e-23af-57af-ad78-8a7570b3fab2")
    static var bundled: [Self] { catalog }
    private static let catalog: [Self] = {
        guard let url = Bundle.main.url(forResource: "read_along", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }()

    static func media(_ filename: String) -> URL? {
        media(filename, in: .main)
    }

    static func media(_ filename: String, in bundle: Bundle) -> URL? {
        guard !filename.isEmpty, let root = bundle.resourceURL else { return nil }
        let path = root.appending(path: "ReadAlongMedia", directoryHint: .isDirectory).appending(path: filename)
        return FileManager.default.fileExists(atPath: path.path) ? path : nil
    }

    private static func collection(_ name: String) -> [Self] {
        guard let url = media(name + "/stories.json"), let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }

    static let classics = collection("Classics")
    static let extended = collection("Extended")
    static let fullRaceVersion = extended.first { $0.quickVersionID == trialVersion }?.versionID

    // Group only for browsing. Progress, licenses and tracks stay keyed by the exact revision.
    static func shelfVersion(for version: UUID) -> UUID {
        if version == fullRaceVersion, let trialVersion { return trialVersion }
        return version
    }

    static let recordings = collection("Storybooks")
    // Keep all old revisions addressable for favorites, prior listens and existing family audio.
    static let inventory = bundled + classics + recordings + extended
    static let shelf = classics.filter { $0.onShelf != false }
    static let shelfVersions = Set(shelf.map(\.versionID))
    static func title(_ version: UUID) -> Self? { inventory.first { $0.versionID == version } }
}

enum ReadAlongTimeline {
    // Allow two display intervals for the illustration, capped at 33 ms on slow displays.
    static func pageLead(framesPerSecond: Int) -> Duration {
        .seconds(2.0 / Double(min(120, max(60, framesPerSecond))))
    }

    static func remaining(durations: [Double], page: Int, position: Double, speed: Double) -> Int? {
        guard durations.indices.contains(page), speed.isFinite, speed > 0, position.isFinite,
              durations.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        let seconds = (durations.dropFirst(page).reduce(0, +) - min(max(0, position), durations[page])) / speed
        guard seconds < Double(Int.max) else { return nil }
        return Int(ceil(seconds))
    }

    static func sentence(at position: Double, starts: [Double]) -> Int? {
        guard position.isFinite, position >= 0, starts.first == 0,
              zip(starts, starts.dropFirst()).allSatisfy({ $0 < $1 && $1.isFinite }) else { return nil }
        return starts.lastIndex(where: { $0 <= position })
    }

    static func sentenceRange(_ index: Int, starts: [Double], duration: Double) -> Range<Double>? {
        guard starts.indices.contains(index), duration.isFinite, let last = starts.last, last < duration,
              sentence(at: 0, starts: starts) == 0 else { return nil }
        let end = index + 1 < starts.count ? starts[index + 1] : duration
        return starts[index]..<end
    }

    static func restart(at sentence: Int, starts: [Double]) -> Double {
        guard starts.indices.contains(sentence), starts[sentence].isFinite, starts[sentence] >= 0 else { return 0 }
        return starts[sentence]
    }

    static func utf16Offset(at sentence: Int, sentences: [String], text: String) -> Int {
        guard sentences.indices.contains(sentence) else { return 0 }
        let source = text as NSString
        var end = 0
        for phrase in sentences.prefix(sentence + 1) {
            let search = NSRange(location: end, length: source.length - end)
            let match = source.range(of: phrase, options: .literal, range: search)
            guard match.location != NSNotFound else { return 0 }
            end = NSMaxRange(match)
            if phrase.isEmpty { return 0 }
        }
        return end - sentences[sentence].utf16.count
    }

    static func sentences(_ page: String) -> [String] {
        var parts = [String]()
        var current = ""
        let endings = ".!?。！？"
        var ended = false
        for character in page {
            let punctuation = endings.contains(character)
            if ended && !punctuation {
                parts.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                current = ""
            }
            current.append(character)
            ended = punctuation
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { parts.append(tail) }
        return parts
    }
}

struct ReadAlongQueue {
    private(set) var editions: [UUID] = []
    mutating func add(_ version: UUID) {
        if !editions.contains(version) { editions.append(version) }
    }

    mutating func next() -> UUID? {
        editions.isEmpty ? nil : editions.removeFirst()
    }
}

struct ReadAlongAudioKey: Hashable {
    let book: UUID
    let revision: UUID
    let voice: String
}

struct FamilyScenario: Decodable, Identifiable {
    let id, title, icon, zh, en: String
    let chinese, english: [String]
    let extraChinese, extraEnglish: [String]

    static let alternativeIdeas: [Self] = {
        guard let url = ReadAlongBook.media("Family/ideas.json"), let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }()

    var ideas: [Self] { [self] + Self.alternativeIdeas.filter { $0.id == id } }

    static let all: [Self] = {
        guard let file = ReadAlongBook.media("Family/stories.json"),
              let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }()
}

enum FamilyLength {
    static func suggested(months: Int?) -> Int {
        switch months ?? 42 {
        case ..<36: 8
        case 60...: 16
        default: 12
        }
    }

    static func units(_ pages: Int) -> Int { pages == 16 ? 2 : 1 }
    static let tags = ["恐龙", "太空", "火车", "动物", "海洋", "魔法", "森林", "彩虹"]
}

struct CottageSample: Identifiable {
    private(set) var id: String
    private(set) var title: String
    let hook: String
    let lines: [String]
    let questions: [Int: String]
    private let directory: String
    private(set) var storyFriend: String? = nil

    private init(_ id: String, _ folder: String, _ title: String, _ hook: String, _ questions: [Int: String]) {
        self.id = id
        self.title = title
        self.hook = hook
        self.questions = questions
        directory = "Family/\(folder)"
        lines = ReadAlongBook.media("\(directory)/pages.json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }

    // Keep the recorded edition and its image paths intact. The new story has
    // its own three casts, frozen with the book while the reader is open.
    private var featuredPortrait = 1
    var tenMinuteCast: Int {
        let cast = personalHero?.portrait ?? featuredPortrait
        return CottageWardrobe.names.indices.contains(cast) ? cast : 1
    }
    var hasTenMinutes: Bool { originalID == "baby" && hasPlayfulScript }
    var preferredMode: SampleReadingMode {
        hasTenMinutes && personalHero?.bailianVoice == nil && !id.contains("~") ? .playful : .listen
    }
    var featuredVoice: String { preferredMode == .playful ? "本机朗读" : narrationLabel }
    var featuredTime: String { preferredMode == .playful ? "约 4 分钟" : listeningTime }

    func featuring(_ portrait: Int) -> Self {
        guard id == "baby", CottageWardrobe.names.indices.contains(portrait) else { return self }
        var copy = self
        copy.featuredPortrait = portrait
        return copy
    }

    private var tenMinuteFolder: String { "Family/Baby/TenMinutes/cast\(tenMinuteCast)" }
    func image(_ page: Int, mode: SampleReadingMode) -> String {
        guard hasTenMinutes, mode != .listen else { return image(page) }
        return "\(tenMinuteFolder)/\(page + 1).jpg"
    }

    func question(_ index: Int, mode: SampleReadingMode) -> String? {
        guard hasTenMinutes, mode != .listen else { return question(index) }
        switch index {
        case 3: return "已经知道结尾了，为什么还要等妈妈呢？"
        case 10: return "有什么办法让沙子也等一等？"
        default: return nil
        }
    }

    private(set) var personalHero: MoonLetter?
    var originalID: String {
        let base = String(id.prefix { $0 != "~" })
        return base == "moon-letter" ? "trip" : String(base.dropFirst(base.hasPrefix("personal-") ? 9 : 0))
    }

    fileprivate func archived(_ key: UUID, number: Int) -> Self {
        var copy = self
        copy.id += "~" + key.uuidString
        copy.title = "旧版 " + String(number) + " · " + title
        return copy
    }
    var goodnightPrompt: String {
        switch originalID {
        case "brush": return "小司机，今天辛苦啦。明晚我还陪你开泡泡火车。"
        case "school": return "明天出门前，我再给你三个大大的抱抱。"
        case "sleep": return "小夜灯休息啦，我就在隔壁。需要我的时候，喊一声就好。"
        case "shot": return "害怕也没关系。谢谢你今天告诉我，你想要一个抱抱。"
        case "share": return "谢谢你给我留了一个座位。明天我们还一起开飞船吧。"
        case "pacifier": return "小奶嘴睡了，想它的时候，可以来抱抱我。"
        case "baby": return "我最喜欢我们单独读书的十分钟。明天还想听哪一页？"
        default: return "看不见月亮的时候，我也在想你。晚安，我的小宝贝。"
        }
    }
    var personalID: String { originalID == "trip" ? "moon-letter" : "personal-" + originalID }
    var topic: String { FamilyScenario.all.first { $0.id == originalID }?.title ?? "" }
    var cover: String {
        if preferredMode == .playful { return tenMinuteFolder + "/cover.jpg" }
        guard personalHero != nil else { return "\(directory)/cover.jpg" }
        switch originalID {
        case "trip": return image(3)
        case "brush": return image(5)
        case "share": return image(10)
        case "sleep": return image(11)
        default: return image(0)
        }
    }
    func image(_ page: Int) -> String { "\(directory)/\(page + 1).jpg" }
    func audioPath(for pageIndex: Int) -> String {
        "\(directory)/audio/\(String(format: "%02d", pageIndex + 1)).m4a"
    }
    func audioURL(for pageIndex: Int, in bundle: Bundle = .main) -> URL? {
        guard personalHero == nil, lines.indices.contains(pageIndex) else { return nil }
        let path = audioPath(for: pageIndex)
        if let url = ReadAlongBook.media(path, in: bundle) { return url }
        #if canImport(Darwin)
        guard bundle == .main else { return nil }
        for candidate in Bundle.allBundles where candidate != .main {
            if let url = ReadAlongBook.media(path, in: candidate) { return url }
        }
        #endif
        return nil
    }
    private static let recordedIDs = Set(collection.filter { book in
        !book.lines.isEmpty && book.lines.indices.allSatisfy { book.audioURL(for: $0) != nil }
    }.map(\.id))
    var hasRecordedAudio: Bool { Self.recordedIDs.contains(id) }
    var narrationLabel: String {
        if personalHero?.bailianVoice != nil { return "百炼童声" }
        return hasRecordedAudio ? "AI 朗读" : "本机朗读"
    }
    func question(_ page: Int) -> String? { questions[page] }

    // Question keys use the reader's zero-based page index.
    static let collection = [
        Self("brush", "Train", "泡泡火车最后一站", "嘴巴贴了“今日休业”条，牙刷小恐龙怎么敲门都不开！", [
            5: "如果你是司机，想往哪边开？", 12: "你和爸爸妈妈想约定什么暂停手势？"]),
        Self("school", "School", "口袋里的三个抱抱", "口袋里藏了三个抱抱，想妈妈的时候就偷偷摸一个。", [
            3: "要是能带一个抱抱出门，你想把它藏在哪儿？", 9: "芽芽可以怎么邀请小朋友一起搭积木？"]),
        Self("sleep", "Sleep", "小夜灯的最后一班岗", "关灯后小夜灯站最后一班岗，帮宝贝守住一整夜好梦。", [
            5: "猜猜看，墙上那对长耳朵是谁的？", 11: "你想用小手变出什么影子？"]),
        Self("shot", "Shot", "勇敢也可以掉眼泪", "勇敢也可以掉眼泪，数到三，小针头就像小蚊子轻轻亲一下。", [
            6: "小熊有点怕，你会怎么陪它？", 10: "要是你也有点紧张，想让大人怎么帮你？"]),
        Self("trip", "Trip", "爸爸把晚安藏在月亮里", "爸爸拉上行李箱去远方，却把今晚的晚安藏进了月亮里。", [
            5: "你想在月亮口袋里藏一句什么话？", 10: "看不见月亮时，还能怎么给爸爸送晚安？"]),
        Self("share", "Share", "两个人才能开的飞船", "两个人才能开的飞船，抢方向盘反而飞不起来了！", [
            7: "两个人都想开飞船，有什么好办法？", 12: "如果你是芽芽，现在想对桃桃说什么？"]),
        Self("pacifier", "Rest", "奶嘴也需要睡觉", "奶嘴忙了一整天也打哈欠啦，今晚给它盖好被子睡一觉。", [
            3: "小奶嘴的床会是什么样的？", 10: "难过的时候，什么能让你舒服一点？"]),
        Self("baby", "Baby", "只属于我们的十分钟", "有了小宝宝以后，沙漏一翻，这十分钟还是只属于我们俩。", [
            7: "只属于咱俩的十分钟，你想怎么过？", 11: "怎样才能记住小兔子跳到了哪儿？"])
    ]

    // Keep page transitions gentle. Adapt in small steps to the installed voice.
    static func nextRate(_ current: Float, elapsed: Double, spoken: Int, total: Int) -> Float {
        guard total > 0, spoken > 0, elapsed.isFinite, elapsed > 0 else { return current }
        let expected = 230 * Double(spoken) / Double(total)
        let delta = Float((elapsed / expected - 1) * 0.07)
        return min(0.48, max(0.35, current + min(0.012, max(-0.012, delta))))
    }
}

enum SampleAmbienceMode: String, CaseIterable, Identifiable, Sendable {
    case off
    case breeze
    case rain
    case lullaby

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "无氛围音"
        case .breeze: "晚安微风"
        case .rain: "温柔小雨"
        case .lullaby: "摇篮风铃"
        }
    }

    var shortTitle: String {
        switch self {
        case .off: "关闭"
        case .breeze: "微风"
        case .rain: "小雨"
        case .lullaby: "风铃"
        }
    }

    var symbolName: String {
        switch self {
        case .off: "speaker.slash"
        case .breeze: "wind"
        case .rain: "cloud.drizzle"
        case .lullaby: "sparkles"
        }
    }

    /// Subtle bedtime bed gain kept in 0.06–0.10 so narration remains effortless to hear.
    var baseGain: Float {
        switch self {
        case .off: 0
        case .breeze: 0.08
        case .rain: 0.07
        case .lullaby: 0.065
        }
    }

    var isActive: Bool { self != .off }
}

enum SampleReadingMode: String, CaseIterable, Identifiable, Sendable {
    case listen
    case playful
    case parentRead

    var id: String { rawValue }

    var title: String {
        switch self {
        case .listen: "原版"
        case .playful: "趣听"
        case .parentRead: "爸妈亲读"
        }
    }

    var symbolName: String {
        switch self {
        case .listen: "headphones"
        case .playful: "sparkles"
        case .parentRead: "person.2.fill"
        }
    }
}

enum SampleReaderDefaults {
    /// Evening window 20:30–06:00 defaults to eye-care night reading.
    static func isDefaultNightReading(minuteOfDay: Int) -> Bool {
        let normalized = ((minuteOfDay % 1440) + 1440) % 1440
        return normalized >= 20 * 60 + 30 || normalized < 6 * 60
    }

    static func isDefaultNightReading(date: Date = .now, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return isDefaultNightReading(minuteOfDay: (parts.hour ?? 0) * 60 + (parts.minute ?? 0))
    }
}

enum SampleCompletionRecorder {
    /// Stable deterministic UUID per CottageSample.id so stars and companionship history persist reliably.
    static func bookID(for sampleID: String) -> UUID {
        let input = Array(("leveltales.familySample." + sampleID).utf8)
        var bytes = [UInt8](repeating: 0, count: 16)
        var h1: UInt64 = 0xcbf29ce484222325
        var h2: UInt64 = 0x100000001b3
        for byte in input {
            h1 ^= UInt64(byte)
            h1 = h1 &* 0x100000001b3
            h2 = (h2 &* 31) &+ UInt64(byte) &+ 0x9e3779b97f4a7c15
        }
        for i in 0..<8 {
            bytes[i] = UInt8((h1 >> (i * 8)) & 0xff)
            bytes[8 + i] = UInt8((h2 >> (i * 8)) & 0xff)
        }
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    @discardableResult
    static func recordCompletion(
        sampleID: String,
        title: String,
        profile: UUID,
        quiet: Bool = false,
        now: Date = .now,
        preferences: UserDefaults = .standard
    ) -> Bool {
        let id = bookID(for: sampleID)
        let local = ReadAlongLocalPreferences(profile: profile, preferences: preferences)
        guard let mark = local.familyBookmarks[sampleID],
              let sample = (CottageSample.collection + local.personalBooks).first(where: { $0.id == sampleID }),
              mark.qualifies(count: sample.lines.count) else { return false }
        var activity = local.activity
        let last = sample.lines.count - 1
        for index in mark.read where index != last {
            activity.coverage[id, default: ReadAlongCoverage()].add(page: index, from: 0, to: 1)
        }
        let awarded = activity.record(
            book: id, revision: id, page: last, pageCount: sample.lines.count,
            from: 0, to: 1, now: now, title: title, quiet: quiet, minimumCoverage: 0.90
        )
        activity.coverage.removeValue(forKey: id)
        local.activity = activity
        var coReading = local.coReading
        coReading.finish(id, at: now)
        local.coReading = coReading
        return awarded
    }
}

struct FamilyBookmark: Codable, Equatable {
    var page = 0
    var read = Set<Int>()
    var updated = Date.distantPast
    var complete = false
    var lastMode: String?

    mutating func visit(_ index: Int, count: Int, qualified: Bool, now: Date = .now) {
        guard (0..<count).contains(index) else { return }
        if complete && index != page { read.removeAll(); complete = false }
        updated = now
        page = index
        if qualified { read.insert(index) }
        complete = qualifies(count: count)
    }

    func qualifies(count: Int) -> Bool {
        count > 0 && read.contains(count - 1) && read.filter { (0..<count).contains($0) }.count * 10 >= count * 9
    }
}

extension ReadAlongLocalPreferences {
    var familyBookmarks: [String: FamilyBookmark] {
        get {
            guard let data = preferences.data(forKey: activityKey + ".familyBookmarks") else { return [:] }
            return (try? JSONDecoder().decode([String: FamilyBookmark].self, from: data)) ?? [:]
        }
        nonmutating set {
            preferences.set(try? JSONEncoder().encode(newValue), forKey: activityKey + ".familyBookmarks")
        }
    }
}

/// A parent-confirmed snapshot. Changing the wardrobe never rewrites a saved book.
struct MoonLetter: Codable, Equatable {
    let portrait: Int
    let name: String
    let companion: String?
    let interest: String?
    let hat: String?
    let shortPrompts: Bool?
    var pronunciation: String?
    var bailianVoice: String?

    init(look: CottageWardrobe, nickname: String, interests: [String], ageMonths: Int? = nil) {
        shortPrompts = ageMonths.map { $0 < 48 }
        portrait = (0...2).contains(look.portrait) ? look.portrait : 0
        let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        name = trimmed.isEmpty ? look.heroName(english: false) : String(trimmed.prefix(12))
        companion = look.worn["伙伴"]
        hat = look.chosen("帽子")
        interest = interests.first
    }

    // Spoken aliases only. Display text and picture captions retain the original name.
    var readingChoices: [String] {
        switch name {
        case "乐乐": ["乐乐", "月月"]
        case "茜茜": ["倩倩", "西西"]
        case "重重": ["虫虫", "仲仲"]
        case "行行": ["形形", "航航"]
        case "朝朝": ["昭昭", "潮潮"]
        case "长长": ["常常", "掌掌"]
        default: []
        }
    }

    var beats: [Int: String] {
        switch companion {
        case "turtle":
            return [3: "小乌龟缩进壳里，又探出头来。原来，一句话也能藏起来呀！",
                    10: "小乌龟说：“咱们慢慢听，像我走路那么慢。”",
                    14: "小乌龟慢慢数到三，晚安飞过了屋顶。"]
        case "bear":
            return [3: "小熊把爸爸的晚安抱了个满怀。",
                    10: "小熊也想爸爸了。两个好朋友抱了好一会儿，想起了那句悄悄话。",
                    14: "小熊把两只胳膊张得大大的，送去一个会飞的拥抱。"]
        case "bird":
            return [3: "小黄鸟歪着头，想学一句特别的晚安。",
                    10: "小黄鸟哼了两个音。啊，爸爸的晚安也是这样，先高，再低。",
                    14: "小黄鸟把晚安唱给风听，请风捎到远方。"]
        case "bunnyPal":
            return [3: "月光兔摸摸怀里的小月亮：“我也有一个口袋！”",
                    10: "月光兔提醒说：“看不见的月亮，也可以画出来呀。”",
                    14: "月光兔把两只耳朵弯成一颗心，送给远方的爸爸。"]
        default: return [:]
        }
    }

    var book: CottageSample? {
        guard let original = CottageSample.collection.first(where: { $0.id == "trip" }),
              original.lines.count == 16, (0...2).contains(portrait) else { return nil }
        return CottageSample(letter: self, original: original)
    }
}

extension CottageSample {
    fileprivate init(letter: MoonLetter, original: Self, spoken: Bool = false) {
        let narratorName = spoken ? (letter.pronunciation ?? letter.name) : letter.name
        id = original.personalID
        hook = original.hook
        personalHero = letter
        if original.id != "trip" {
            title = letter.name + " · " + original.title
            let hero: String
            let prompts: [String]
            switch original.id {
            case "brush":
                hero = "桃桃"
                prompts = ["也想搭上泡泡火车，赶快排好队。", "小声问：“要不要先停一站，歇一歇？”", "挥挥手：“明晚还坐这班车！”"]
            case "school":
                hero = "芽芽"
                prompts = ["对向日葵点点头：“早上好！”", "指着积木之间的空当：“这里正好缺一块！”", "笑了：“明天还可以带上新的抱抱。”"]
            case "sleep":
                hero = "月宝"
                prompts = ["竖起耳朵听了听。", "也跟着数，数着数着，打了个哈欠。", "悄悄把声音藏进了被窝。"]
            case "shot":
                hero = "桃桃"
                prompts = ["轻轻喊：“下一位，我来陪你。”", "提醒道：“紧张的时候，可以握住爸爸的手。”", "也学着说：“我想要一个抱抱。”"]
            case "share":
                hero = "芽芽"
                prompts = ["好奇地问：“飞船需要几个朋友才能开起来？”", "望着窗外，给两位驾驶员报方向。", "欢呼起来：“两个人一起开，真的飞起来啦！”"]
            case "pacifier":
                hero = "月宝"
                prompts = ["认真地说：“咱们帮它找一张小床吧。”", "一声不响地陪在旁边。", "也跟着轻轻哼了起来。"]
            default:
                hero = "桃桃"
                prompts = ["轻轻说：“我也想有一小会儿，只属于我们。”", "把书页按住：“先帮小兔子记住这里。”", "也跟着跳过了那条大河。"]
            }
            let sourcePortrait = hero == "芽芽" ? 0 : (hero == "桃桃" ? 1 : 2)
            directory = original.directory + (letter.portrait == sourcePortrait ? "" : "/cast\(letter.portrait)")
            func rewrite(_ line: String) -> String {
                var text = line
                if original.id == "share" {
                    let copilot = letter.portrait == 1 ? "芽芽" : "桃桃"
                    let friend = letter.name == copilot ? "小伙伴" : copilot
                    // Split first so swapping the two names never renames both children.
                    if letter.portrait == 1 {
                        text = text.replacingOccurrences(of: "他们", with: "两个人")
                            .replacingOccurrences(of: "他", with: "她")
                            .replacingOccurrences(of: "她绕着", with: "他绕着")
                    }
                    return text.components(separatedBy: hero).map {
                        $0.replacingOccurrences(of: "桃桃", with: friend)
                    }.joined(separator: narratorName)
                }
                if hero == "桃桃", letter.portrait != 1 {
                    text = text.replacingOccurrences(of: "她", with: "他")
                } else if letter.portrait == 1 && ["school", "pacifier"].contains(original.id) {
                    text = text.replacingOccurrences(of: "他", with: "她")
                }
                if original.id == "school", letter.portrait != 0 {
                    text = text.replacingOccurrences(of: "小帽子上的两片叶子",
                        with: letter.portrait == 1 ? "头上的发带" : "帽尖上的星星")
                        .replacingOccurrences(of: "小皮鞋", with: "小鞋子")
                }
                return text.replacingOccurrences(of: hero, with: narratorName)
            }
            var quiz = original.questions.mapValues(rewrite)
            if let interest = letter.interest {
                quiz[14] = "如果把你喜欢的" + interest + "画进《" + original.title + "》，你想画在哪一页？"
            }
            if letter.shortPrompts == true {
                quiz[14] = letter.interest.map { "你想把" + $0 + "画在哪里？指一指吧。" } ?? "你最喜欢谁？指给我看看。"
            }
            questions = quiz
            let friend = CottageItem.all.first { $0.id == letter.companion && $0.slot == "伙伴" }
            storyFriend = friend?.id
            let moments = [3: 0, 10: 1, 14: 2]
            lines = original.lines.enumerated().map { index, line in
                let text = rewrite(line)
                guard let friend, let moment = moments[index] else { return text }
                let gesture: String
                switch friend.id {
                case "bird": gesture = "小黄鸟扑扑翅膀，"
                case "turtle": gesture = "小乌龟从壳里探出头，"
                case "bunnyPal": gesture = "月光兔晃晃长耳朵，"
                default: gesture = "勇气小熊伸出软软的爪子，"
                }
                return text + (moment == 0 ? gesture : friend.name) + prompts[moment]
            }
            return
        }
        title = letter.name + "的月亮口袋"
        directory = original.directory + (letter.portrait == 0 ? "" : "/cast\(letter.portrait)")
        var moonQuestions = original.questions
        if letter.shortPrompts == true { moonQuestions[5] = "月亮在哪里？指一指吧。" }
        questions = moonQuestions
        let beats = letter.beats
        storyFriend = beats.isEmpty ? nil : letter.companion
        lines = original.lines.enumerated().map { index, line in
            // Pages 5 and 14 refer to Dad, not the protagonist.
            let childLine = letter.portrait == 1 && [8, 10, 11, 15].contains(index + 1)
                ? line.replacingOccurrences(of: "他", with: "她") : line
            var text = childLine.replacingOccurrences(of: "小嫩芽", with: "小月亮")
                .replacingOccurrences(of: "他们", with: "两个人")
                .replacingOccurrences(of: "芽芽", with: narratorName)
            if index == 11, let interest = letter.interest {
                text += "明天，还要在月亮旁边画上最喜欢的" + interest + "。"
            }
            return text + (beats[index] ?? "")
        }
    }
}

extension ReadAlongLocalPreferences {
    var moonLetter: MoonLetter? {
        get {
            guard let data = preferences.data(forKey: activityKey + ".moonLetter") else { return nil }
            return try? JSONDecoder().decode(MoonLetter.self, from: data)
        }
        nonmutating set {
            if newValue != moonLetter {
                familyBookmarks.removeValue(forKey: "moon-letter")
            }
            if let newValue {
                preferences.set(try? JSONEncoder().encode(newValue), forKey: activityKey + ".moonLetter")
            } else {
                preferences.removeObject(forKey: activityKey + ".moonLetter")
            }
        }
    }
}


extension ReadAlongLocalPreferences {
    func personalization(for topic: String) -> MoonLetter? {
        if topic == "trip" { return moonLetter }
        guard let data = preferences.data(forKey: activityKey + ".personal." + topic) else { return nil }
        return try? JSONDecoder().decode(MoonLetter.self, from: data)
    }

    func savePersonalization(_ letter: MoonLetter?, for original: CottageSample) {
        guard original.personalHero == nil else { return }
        if letter == nil {
            try? FileManager.default.removeItem(at: storyFolder(original.personalID))
        }
        if original.id == "trip" { moonLetter = letter; return }
        guard personalization(for: original.id) != letter else { return }
        familyBookmarks.removeValue(forKey: original.personalID)
        let key = activityKey + ".personal." + original.id
        if let letter { preferences.set(try? JSONEncoder().encode(letter), forKey: key) }
        else { preferences.removeObject(forKey: key) }
    }

    private struct Edition: Codable {
        let key: UUID
        let topic: String
        let hero: MoonLetter
    }
    private var editions: [Edition] {
        get {
            guard let data = preferences.data(forKey: activityKey + ".editions") else { return [] }
            return (try? JSONDecoder().decode([Edition].self, from: data)) ?? []
        }
        nonmutating set { preferences.set(try? JSONEncoder().encode(newValue), forKey: activityKey + ".editions") }
    }
    func archiveCurrent(_ original: CottageSample) throws {
        guard let hero = personalization(for: original.id) else { return }
        let edition = Edition(key: UUID(), topic: original.id, hero: hero)
        let id = original.personalID
        let target = id + "~" + edition.key.uuidString
        let manager = FileManager.default
        if manager.fileExists(atPath: storyFolder(id).path) {
            do { try manager.copyItem(at: storyFolder(id), to: storyFolder(target)) }
            catch {
                try? manager.removeItem(at: storyFolder(target))
                throw error
            }
        }
        familyBookmarks[target] = familyBookmarks[id]
        editions.append(edition)
    }

    func deleteArchive(_ book: CottageSample) {
        guard let edition = editions.first(where: { book.id == book.personalID + "~" + $0.key.uuidString }) else { return }
        try? FileManager.default.removeItem(at: storyFolder(book.id))
        familyBookmarks.removeValue(forKey: book.id)
        editions.removeAll { $0.key == edition.key }
    }

    var personalBooks: [CottageSample] {
        let archived = editions.enumerated().compactMap { index, edition -> CottageSample? in
            guard let original = CottageSample.collection.first(where: { $0.id == edition.topic }) else { return nil }
            return original.personalized(edition.hero).archived(edition.key, number: index + 1)
        }
        return CottageSample.collection.compactMap { original in
            guard original.lines.count == 16, let letter = personalization(for: original.id),
                  (0...2).contains(letter.portrait) else { return nil }
            return original.personalized(letter)
        } + archived.reversed()
    }
}

extension CottageSample {
    func personalized(_ letter: MoonLetter) -> Self { Self(letter: letter, original: self) }
}

extension ReadAlongLocalPreferences {
    var narrationRoot: URL {
        goodnightFile.deletingLastPathComponent().appendingPathComponent(profile.uuidString)
    }
    func storyFolder(_ id: String) -> URL { narrationRoot.appendingPathComponent(id) }
    func greeting(_ id: String, opening: Bool) -> URL {
        storyFolder(id).appendingPathComponent(opening ? "opening.m4a" : "ending.m4a")
    }
    var preferredPace: String {
        get { preferences.string(forKey: activityKey + ".pace") ?? "自然" }
        nonmutating set { preferences.set(newValue, forKey: activityKey + ".pace") }
    }
}

struct StoryVoicePlan {
    static let huhu = "cosyvoice-v3-flash-longhuhu_v3-070"
    static let jelly = "cosyvoice-v3-flash-longjielidou_v3-070"
    let version: String?
    let lines: [String]
    let original: CottageSample
    let folder: URL

    init(_ book: CottageSample, profile: UUID) {
        let source = CottageSample.collection.first { $0.id == book.originalID } ?? book
        version = book.personalHero?.bailianVoice
        original = source
        if let hero = book.personalHero {
            lines = CottageSample(letter: hero, original: source, spoken: true).lines
        } else { lines = book.lines }
        folder = ReadAlongLocalPreferences(profile: profile).storyFolder(book.id).appendingPathComponent("pages")
    }

    func cache(_ index: Int) -> URL {
        cache(index, voice: version ?? "device")
    }
    private func cache(_ index: Int, voice: String) -> URL {
        let hash = SHA256.hash(data: Data((voice + "|" + lines[index]).utf8))
        return folder.appendingPathComponent(hash.map { String(format: "%02x", $0) }.joined() + ".m4a")
    }
    func audio(_ index: Int) -> URL? {
        guard lines.indices.contains(index) else { return nil }
        if version == nil, original.lines[index] == lines[index], let file = original.audioURL(for: index) { return file }
        let file = cache(index)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }
    var missing: [Int] { lines.indices.filter { audio($0) == nil } }
    func prune() {
        let keep = Set([Self.huhu, Self.jelly].flatMap { voice in
            lines.indices.map { cache($0, voice: voice).lastPathComponent }
        })
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where !keep.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

extension CottageSample {
    static func suggestion(night: Bool, recent: String?, completed: String?, favorite: String?,
                           available: [String]) -> String? {
        let related = ["brush": "pacifier", "school": "share", "sleep": "trip", "shot": "school",
                       "trip": "baby", "share": "school", "pacifier": "sleep", "baby": "trip"]
        let first = favorite.flatMap { related[$0] }.map { [$0] } ?? []
        let order = (night ? ["sleep", "trip"] : []) + first + ["brush", "share"] + available
        return order.first { $0 != recent && $0 != completed && available.contains($0) }
            ?? available.first { $0 != recent } ?? available.first
    }

    struct Guide {
        let situation, summary, invitation, action: String
        init(_ situation: String, _ summary: String, _ invitation: String, _ action: String) {
            self.situation = situation
            self.summary = summary
            self.invitation = invitation
            self.action = action
        }
    }

    var guide: Guide {
        switch originalID {
        case "brush": return Guide("不想刷牙", "牙刷变成一列泡泡火车。小司机来选第一站，开到最里面的大牙去。", "今晚想先把牙刷小火车开到哪一站？", "当泡泡火车司机")
        case "school": return Guide("第一次去幼儿园", "把三个抱抱装进口袋，想家时，就拿一个出来。", "明天出门前，要不要在口袋里装个抱抱？", "带着抱抱去上学")
        case "sleep": return Guide("害怕自己睡", "陪小夜灯站最后一班岗，看看黑暗里那些熟悉又陌生的影子。", "一起找找房间里有哪些可爱的影子？", "陪小夜灯站岗")
        case "shot": return Guide("害怕打针", "打针前，孩子说出了心里的害怕。原来掉眼泪的时候，也可以很勇敢。", "下次紧张时，你想让我怎么陪你？", "做勇敢的小主角")
        case "share": return Guide("玩具想自己玩", "两个朋友都想驾驶飞船。他们能找到一个两个人都喜欢的玩法吗？", "下次一起玩，怎么决定谁先开飞船？", "驾驶小飞船")
        case "pacifier": return Guide("舍不得奶嘴", "到了睡觉时间，奶嘴也困了。小小的晚安仪式，让告别慢一点。", "要不要帮奶嘴准备一张小床？", "哄奶嘴睡觉")
        case "baby": return Guide("家里添宝宝了", "小兔子在河边蹲了整整两天。明明知道它能跳过去，为什么还在等妈妈数到三？", "这十分钟听你的，想和我一起做什么？", "拥有专属十分钟")
        default: return Guide("想爸爸了", "爸爸出差了，月亮替他们保管一句晚安。云遮住月亮时，想念还能送到吗？", "今晚要不要给爸爸留一句晚安？", "把晚安送给爸爸")
        }
    }

    private static let durations = Dictionary(uniqueKeysWithValues: collection.map { book in
        struct Track: Decodable {
            struct Page: Decodable { let durationSeconds: Double }
            let pages: [Page]
        }
        let track = ReadAlongBook.media(book.directory + "/audio/manifest.json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(Track.self, from: $0) }
        let seconds = Int((track?.pages.reduce(0.0) { $0 + $1.durationSeconds } ?? 0).rounded())
        return (book.id, seconds)
    })

    var listeningTime: String {
        guard personalHero == nil, let seconds = Self.durations[id], seconds > 0 else { return "约 3–4 分钟" }
        return String(format: "%d 分 %02d 秒", seconds / 60, seconds % 60)
    }
}

// A separate script keeps recorded tracks, archived editions and speech caches aligned.
extension CottageSample {
    private static let scripts: [String: [String]] = {
        guard let file = ReadAlongBook.media("Family/playful.json"),
              let data = try? Data(contentsOf: file),
              let scripts = try? JSONDecoder().decode([String: [String]].self, from: data)
        else { return [:] }
        return scripts
    }()

    var hasPlayfulScript: Bool { Self.scripts[originalID]?.count == lines.count && !lines.isEmpty }

    func playfulLine(_ index: Int, spoken: Bool = false) -> String {
        guard lines.indices.contains(index) else { return "" }
        guard hasPlayfulScript, let script = Self.scripts[originalID] else { return lines[index] }
        let defaultLead: String = switch originalID {
        case "brush", "shot": "桃桃"
        case "baby": CottageWardrobe.names[tenMinuteCast]
        case "sleep", "pacifier": "月宝"
        default: "芽芽"
        }
        let name = personalHero?.name ?? defaultLead
        let lead = spoken ? (personalHero?.pronunciation ?? name) : name
        let other = personalHero?.portrait == 1 ? "芽芽" : "桃桃"
        let friend = name == other || personalHero?.pronunciation == other ? "小伙伴" : other
        let text = originalID == "baby" && tenMinuteCast != 1
            ? script[index].replacingOccurrences(of: "她", with: "他") : script[index]
        return text.replacingOccurrences(of: "{friend}", with: friend)
            .replacingOccurrences(of: "{child}", with: lead)
    }
}

/// The clock advances through device sleep. Drawing ticks never change the elapsed time.
struct FamilyTimeSession {
    static let duration = Duration.seconds(600)
    private var balance = duration
    private var start: ContinuousClock.Instant?

    init(now: ContinuousClock.Instant = .now) { start = now }

    var paused: Bool { start == nil }

    func remaining(at now: ContinuousClock.Instant) -> Duration {
        guard let start else { return balance }
        return max(.zero, balance - max(.zero, start.duration(to: now)))
    }

    func seconds(at now: ContinuousClock.Instant) -> Int {
        let value = remaining(at: now).components
        return Int(value.seconds) + (value.attoseconds > 0 ? 1 : 0)
    }

    mutating func toggle(at now: ContinuousClock.Instant) {
        let left = remaining(at: now)
        guard left > .zero else { return }
        balance = left
        start = paused ? now : nil
    }
}

struct ReadingReward: Identifiable {
    let id = UUID()
    let profile: UUID
    let count: Int
    var unlocked: CottageItem? { CottageItem.sets.first { $0.target > 0 && $0.target == count } }
    var next: CottageItem? { CottageItem.sets.filter { $0.target > count }.min { $0.target < $1.target } }
    var hint: String {
        if let unlocked { return "新套装 · " + unlocked.name + "，可以穿啦！" }
        if let next { return "再攒 " + String(next.target - count) + " 颗星，解锁" + next.name }
        return "所有套装都能穿啦，试试新搭配吧！"
    }
}

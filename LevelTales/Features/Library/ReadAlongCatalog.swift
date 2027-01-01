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
    static let options = [6, 8, 10, 12]

    static func suggested(months: Int?) -> Int {
        switch months ?? 42 {
        case ..<36: 8
        case 60...: 12
        default: 10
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
    let partnerPages: [Int]
    private let directory: String
    private(set) var storyFriend: String? = nil
    private(set) var featuredPortrait: Int? = nil

    private init(_ id: String, _ folder: String, _ title: String, _ hook: String, _ questions: [Int: String], _ partnerPages: [Int]) {
        self.id = id
        self.title = title
        self.hook = hook
        self.questions = questions
        self.partnerPages = partnerPages
        directory = "Family/\(folder)"
        lines = ReadAlongBook.media("\(directory)/pages.json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }

    var isShortStory: Bool { lines.count <= 9 }
    var paceLabel: String { isShortStory ? "轻快短篇" : "温情中篇" }

    var defaultPortrait: Int {
        switch originalID {
        case "brush", "shot", "baby": return 1
        case "sleep", "pacifier": return 2
        default: return 0
        }
    }

    var activePortrait: Int { personalHero?.portrait ?? featuredPortrait ?? defaultPortrait }

    var featuredHeroName: String {
        if let hero = personalHero { return hero.name }
        switch activePortrait {
        case 1: return "桃桃"
        case 2: return "月宝"
        default: return "芽芽"
        }
    }

    var refrain: String {
        switch originalID {
        case "brush": return "嘟嘟嘟，刷刷刷！"
        case "school": return "一按口袋，噗——"
        case "sleep": return "小夜灯，站好岗！"
        case "shot": return "呼——飞走吧，胖云朵！"
        case "trip": return "摸摸耳朵，收晚安"
        case "share": return "三、二、一，发射！"
        case "pacifier": return "乖乖睡，明早见！"
        case "baby": return "一、二、三！跳！"
        default: return ""
        }
    }

    var tenMinuteCast: Int {
        let cast = personalHero?.portrait ?? featuredPortrait ?? 1
        return CottageWardrobe.names.indices.contains(cast) ? cast : 1
    }
    var hasTenMinutes: Bool { originalID == "baby" && !lines.isEmpty }
    var preferredMode: SampleReadingMode { .listen }
    var featuredVoice: String { narrationLabel }
    var featuredTime: String { listeningTime }

    func featuring(_ portrait: Int) -> Self {
        guard personalHero == nil, (0...2).contains(portrait) else { return self }
        var copy = self
        copy.featuredPortrait = portrait
        return copy
    }

    func image(_ page: Int, mode: SampleReadingMode) -> String { image(page) }

    func question(_ index: Int, mode: SampleReadingMode) -> String? { question(index) }

    private(set) var personalHero: MoonLetter?
    var originalID: String {
        let base = String(id.prefix { $0 != "~" })
        return base == "moon-letter" ? "trip" : String(base.dropFirst(base.hasPrefix("personal-") ? 9 : 0))
    }

    private var imageDirectory: String {
        if personalHero != nil { return directory }
        if let portrait = featuredPortrait, portrait != defaultPortrait {
            return "\(directory)/cast\(portrait)"
        }
        return directory
    }

    fileprivate func archived(_ key: UUID, number: Int) -> Self {
        var copy = self
        copy.id += "~" + key.uuidString
        copy.title = "旧版 " + String(number) + " · " + title
        return copy
    }
    var goodnightPrompt: String {
        switch originalID {
        case "brush": return "红绿灯总指挥，今天辛苦啦。明晚我还陪你开泡泡火车。"
        case "school": return "明天出门前，我再往你口袋里吹三个大大的暖抱抱。"
        case "sleep": return "小夜灯站好最后一班岗啦，我就在隔壁。需要我的时候，喊一声就好。"
        case "shot": return "害怕也没关系。谢谢你今天告诉我，掉眼泪也超勇敢。"
        case "share": return "谢谢你给我留了副船长座位。明天我们还一起三、二、一发射吧。"
        case "pacifier": return "小黄盒里打呼噜啦，想它的时候，可以来抱紧我。"
        case "baby": return "我最喜欢我们单独读书的十分钟。明天还想听哪一页？"
        default: return "看不见月亮的时候，摸摸耳朵，晚安都在这里。晚安，我的小宝贝。"
        }
    }
    var personalID: String { originalID == "trip" ? "moon-letter" : "personal-" + originalID }
    var topic: String { FamilyScenario.all.first { $0.id == originalID }?.title ?? "" }
    var cover: String {
        if personalHero == nil && (featuredPortrait == nil || featuredPortrait == defaultPortrait) {
            return "\(directory)/cover.jpg"
        }
        let castCover = "\(imageDirectory)/cover.jpg"
        if ReadAlongBook.media(castCover) != nil { return castCover }
        let coverPageIndex: Int
        switch originalID {
        case "brush": coverPageIndex = 3
        case "pacifier": coverPageIndex = 4
        case "share": coverPageIndex = 4
        case "shot": coverPageIndex = 2
        case "school": coverPageIndex = 1
        case "sleep": coverPageIndex = 6
        case "trip": coverPageIndex = 1
        case "baby": coverPageIndex = 11
        default: coverPageIndex = 0
        }
        return image(coverPageIndex)
    }
    func image(_ page: Int) -> String { "\(imageDirectory)/\(page + 1).jpg" }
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

    // Question keys and partnerPages use the reader's zero-based page index.
    static let collection = [
        Self("brush", "Train", "小嘴巴，今日关门！", "门牙落锁挂牌“今日关门”！牙刷小恐龙急得直摇红旗，谁来喊开这扇大门？", [
            1: "小副驾快帮忙！现在张大嘴巴一起大喊一声‘啊——’，帮牙刷小恐龙撞开门牙大门吧！",
            5: "现在你来当红绿灯总指挥！你一举小手喊‘红灯’，爸爸妈妈马上变木头人定住，试试看！"], [2, 4, 7]),
        Self("school", "School", "口袋里的三个抱抱", "左脚想去幼儿园，右脚死活要回家！口袋里只剩最后一个抱抱，午睡时按还是不按？", [
            1: "快伸出小手和芽芽一起数：一、二、三！你想把三个暖抱抱藏在身上的哪里？",
            7: "只剩最后一个抱抱啦！要是你躺在小床上，会按一半、留一半吗？"], [2, 5, 8]),
        Self("sleep", "Sleep", "墙上长出歪耳朵！", "灯一关，墙上冒出一对会点头的歪耳朵怪影！快拿小手电去破案……", [
            1: "小侦探快拿手电筒瞄准小凳子！猜猜看，墙上那对歪耳朵到底是谁？",
            7: "睡觉前你想让房门留多大一条缝呀？快用小手比给我看看！"], [1, 5, 8]),
        Self("shot", "Shot", "十斤重的小熊去打针", "一听要打预防针，怀里小熊突然重了十斤！窗外那朵胖云朵，怎么吹都吹不走……", [
            2: "把手轻轻按在自己胸口听一听，紧张的时候，里面是不是也有一只咚咚敲的小鼓手？",
            5: "快帮桃桃一起深吸一口气，对着窗外用力吹：‘呼——飞走吧，胖云朵！’猜猜翻页它飞走了吗？"], [2, 5, 7]),
        Self("trip", "Trip", "爸爸把晚安藏在月亮里", "扣下一只拖鞋爸爸就走不了啦！可第二晚，存满晚安的月亮突然被黑云吞掉了……", [
            2: "快摸摸你的小耳朵！你想在月亮口袋里，给爸爸或妈妈藏一句什么晚安？",
            6: "黑云吞掉月亮啦！快帮芽芽摸摸耳朵按下发送键，再一起朝窗外吹口气吧！"], [2, 6, 8]),
        Self("share", "Share", "纸箱飞船熄火啦！", "方向盘差点抢成两半！奇怪，一个人喊破嗓子，纸箱飞船怎么纹丝不动？", [
            4: "小裁判快举起三根手指一起闯关！左转、低头躲、叮——快吹哨大喊：‘满三颗，换船长啦！’",
            5: "换座位啦！现在你想当握方向盘的新船长，还是举望远镜看金色流星雨的副船长？做个动作吧！"], [1, 4, 6]),
        Self("pacifier", "Rest", "嘘！小黄盒里谁在打呼噜？", "嘴巴空落落睡不着！小奶嘴放进被窝会被压扁，快帮它找张秘密小床……", [
            1: "小奶嘴不能挤摇篮也不能压成小扁饼！快睁大眼睛指一指——地板角落里藏着什么宝贝？",
            4: "快伸出你的小手，陪月宝一起轻轻拍、拍、拍，小声对小黄盒说：‘乖乖睡，明早见！’"], [1, 4, 6]),
        Self("baby", "Baby", "不许跑，小沙漏！", "书里小兔蹲河边两天还没跳河，可宝宝一哭，妈妈刚翻开的沙漏却在哗哗偷跑……", [
            4: "快学学书里的小兔子，把长耳朵往后倒、小屁股往上翘，准备数一二三！",
            6: "金沙还在哗哗往下溜！快帮桃桃想个鬼点子，怎么才能让小沙漏急刹车？"], [2, 8, 11])
    ]

    // Keep page transitions gentle at a natural children's pace (~4 chars/sec) regardless of book length.
    static func nextRate(_ current: Float, elapsed: Double, spoken: Int, total: Int) -> Float {
        guard total > 0, spoken > 0, elapsed.isFinite, elapsed > 0 else { return current }
        let targetDuration = Double(total) * 0.25
        let expected = max(1.0, targetDuration * Double(spoken) / Double(total))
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

    static let selectableModes: [Self] = [.listen, .parentRead]
    var effective: Self { self == .parentRead ? .parentRead : .listen }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .listen, .playful: "听故事"
        case .parentRead: "爸妈亲读"
        }
    }

    var symbolName: String {
        switch self {
        case .listen, .playful: "headphones"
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
        guard let companion, ["bird", "bear", "bunnyPal", "turtle"].contains(companion) else { return [:] }
        let pages = [2, 6, 8]
        return Dictionary(uniqueKeysWithValues: pages.enumerated().map { moment, page in
            (page, CottageSample.companionLine(bookID: "trip", friendID: companion, moment: moment))
        })
    }

    var book: CottageSample? {
        guard let original = CottageSample.collection.first(where: { $0.id == "trip" }),
              !original.lines.isEmpty, (0...2).contains(portrait) else { return nil }
        return CottageSample(letter: self, original: original)
    }
}

extension CottageSample {
    fileprivate static func companionLine(bookID: String, friendID: String, moment: Int) -> String {
        switch (bookID, friendID) {
        case ("brush", "bird"):
            return [
                "小黄鸟扑棱棱抢着喊口号：“一、二、四——哎呀又漏三啦！不管啦，快冲进门牙大门！”",
                "小黄鸟急得直拍翅膀：“一、二、四！大牙山洞黑漆漆，我数到四怎么还没进站？”",
                "小黄鸟得意地拍翅膀庆功：“一、二、四，刷完啦！”又红着脸补了句：“三也满分！”"
            ][moment]
        case ("brush", "bear"):
            return [
                "勇气小熊拍拍胸脯嘴硬：“我才不怕泡泡痒！”说着却偷偷把胸前红领结拧歪了一半。",
                "勇气小熊一边把红领结扶正一边小声嘟囔：“其实最里面那颗牙……我也稍微有点怕痒。”",
                "勇气小熊笑哈哈扶正歪掉的红领结：“红绿灯总指挥太神气，明晚我还来蹭车！”"
            ][moment]
        case ("brush", "bunnyPal"):
            return [
                "月光兔一激动，两只长耳朵差点打成蝴蝶结：“哇，真的张开大门啦，我也排后面！”",
                "月光兔害羞得把长耳朵轻轻绕了个结，举起小月亮往山洞里照：“这下不怕黑啦！”",
                "月光兔解开打结的长耳朵蹭蹭脸颊：“亮晶晶的牙齿山，比小月亮还闪呢！”"
            ][moment]
        case ("brush", "turtle"):
            return [
                "小乌龟慢悠悠扶正背上的花朵壳，数完“一、二、三”才眨眼：“咦，大门已经撞开啦？”",
                "小乌龟淡定地拍拍壳：“别急，慢慢数一、二、三，红绿灯稳稳开进大牙山洞！”",
                "小乌龟慢半拍举起小爪子：“一、二、三，终点站到——我赶上庆功啦！”"
            ][moment]

        case ("school", "bird"):
            return [
                "小黄鸟扑扇翅膀替向日葵起拍：“一、二、四——哎呀跳过三啦！三个抱抱一个都没少！”",
                "小黄鸟蹦上积木堆抢拍喊：“一、二、四！小红桥要合龙啦，快把红积木递过去！”",
                "小黄鸟围着蓝门转圈唱：“一、二、四，妈妈来接啦！”落地又小声补了个：“三！”"
            ][moment]
        case ("school", "bear"):
            return [
                "勇气小熊昂起小下巴嘴硬：“我才不想家呢！”结果一紧张把红领结拧成了麻花。",
                "勇气小熊扶了扶歪掉的红领结，偷偷推了推红积木：“其实我也想找朋友搭桥嘛！”",
                "勇气小熊把红领结彻底扶正，神气地击掌：“口袋里还剩半个抱抱，咱们超厉害！”"
            ][moment]
        case ("school", "bunnyPal"):
            return [
                "月光兔害羞地把长耳朵打成蝴蝶结，悄悄躲在向日葵后头比了个加油的手势。",
                "月光兔晃晃打结的长耳朵，指着滚来的红积木小声笑：“快瞧，积木先替我们打招呼啦！”",
                "月光兔解开长耳朵上的蝴蝶结，蹦蹦跳跳跟着冲向向日葵：“明天再攒新抱抱！”"
            ][moment]
        case ("school", "turtle"):
            return [
                "小乌龟扶正花朵壳，慢悠悠数着“一、二、三”：“不着急，我陪你把抱抱装稳当。”",
                "小乌龟慢半拍举起一块红积木：“一、二、三——咦，你们已经搭好小红桥啦？”",
                "小乌龟稳稳迈着小短腿走出来，朝向日葵点点头：“慢慢玩，一眨眼就放学啦。”"
            ][moment]

        case ("sleep", "bird"):
            return [
                "小黄鸟炸起一头绒毛抢拍喊：“一、二、四！歪耳朵怪兽不许动——哎呀又漏三啦！”",
                "小黄鸟仰头数天花板上的星星：“一、二、四、五……咦，三是不是躲进云里啦？”",
                "小黄鸟蹲在枕头边小声嘟囔：“一、二、四，巡逻完毕！不对，补个三，晚安！”"
            ][moment]
        case ("sleep", "bear"):
            return [
                "勇气小熊挺起圆肚皮嘴硬：“我最不怕歪耳朵！”可两只爪子早就把红领结拧歪了。",
                "勇气小熊扶正红领结数起星星：“哇，星星馅儿真暖和，我刚才一点儿也没发抖哦！”",
                "勇气小熊把红领结乖乖放平，跟着钻进被窝：“嘘，其实我也等着听你哄我睡呢。”"
            ][moment]
        case ("sleep", "bunnyPal"):
            return [
                "月光兔一吓到，两只长耳朵啪地打成蝴蝶结：“咦？墙上那对耳朵怎么比我还歪！”",
                "月光兔解开打结的长耳朵，和满屋小星星一起亮晶晶：“原来影子这么好玩呀！”",
                "月光兔把长耳朵轻轻折成小被子盖住鼻子，笑眯眯眨眼：“今晚小夜灯和我都站岗。”"
            ][moment]
        case ("sleep", "turtle"):
            return [
                "小乌龟慢悠悠缩进壳又探出头，淡定数着：“一、二、三，先用手电筒照清楚再说。”",
                "小乌龟扶正花朵壳，慢半拍数到“三”：“满屋子小星星，慢慢数刚刚好。”",
                "小乌龟稳稳把脑袋靠在壳边，慢吞吞打了个哈欠：“一、二、三，我先闭眼啦。”"
            ][moment]

        case ("shot", "bird"):
            return [
                "小黄鸟落在听诊器上抢拍数：“一、二、四！小鼓手敲得太快，我又把三跳过啦！”",
                "小黄鸟鼓起小腮帮一起吹云：“一、二、四——呼！胖云朵你快给我飞走呀！”",
                "小黄鸟围着小花贴布转圈夸：“一、二、四，最勇敢！”又蹭蹭胳膊补了声：“三！”"
            ][moment]
        case ("shot", "bear"):
            return [
                "勇气小熊拍拍胸口嘴硬：“我才不紧张！”却把胸前红领结拧歪得像只小蝴蝶。",
                "勇气小熊一边扶正红领结一边使劲鼓腮帮：“呼——胖云朵快跑，我其实也有点抖！”",
                "勇气小熊得意地摆正红领结，举起爪子击掌：“掉眼泪也能贴勇敢星，太酷啦！”"
            ][moment]
        case ("shot", "bunnyPal"):
            return [
                "月光兔紧张得把两只长耳朵打成了蝴蝶结，贴着胸口小声笑：“咦，我心里也在打鼓！”",
                "月光兔晃着打结的长耳朵使劲吸气：“呼——我们一起把大胖云吹成兔耳朵吧！”",
                "月光兔解开长耳朵上的蝴蝶结，轻轻碰了碰小花贴布：“这颗勇敢星真亮呀！”"
            ][moment]
        case ("shot", "turtle"):
            return [
                "小乌龟扶正背上的花朵壳，淡定听着心跳：“咚、咚、咚，正好是我走路的节拍。”",
                "小乌龟慢悠悠深吸一口气，数完“一、二、三”才长长一吹：“呼——慢风最有劲！”",
                "小乌龟慢半拍竖起大拇指：“一、二、三，打完啦？你看，稳稳当当就过去啦。”"
            ][moment]

        case ("share", "bird"):
            return [
                "小黄鸟站在纸箱边急得直跺脚：“一、二、四——发射！咦，跳过三飞船就不走吗？”",
                "小黄鸟举着小哨子抢拍报数：“一、二、四！满三颗星啦——哎呀我又数漏三啦！”",
                "小黄鸟追着金色流星雨扑棱棱飞：“一、二、四，左转加速！三就藏在流星尾巴里！”"
            ][moment]
        case ("share", "bear"):
            return [
                "勇气小熊嘴硬叉腰：“我一个人也能推飞船！”推得红领结都歪到脖子后头啦。",
                "勇气小熊赶紧扶正歪掉的红领结，大声吹响哨子：“满三颗星，轮到换船长啦！”",
                "勇气小熊摆正红领结笑哈哈：“坐副驾驶举望远镜，原来比抢方向盘还过瘾！”"
            ][moment]
        case ("share", "bunnyPal"):
            return [
                "月光兔急得把长耳朵打成了蝴蝶结，探头望进纸箱：“飞船是不是在等领航员呀？”",
                "月光兔晃着打结的长耳朵数星星：“一颗、两颗、三颗——叮！小裁判快吹哨！”",
                "月光兔解开蝴蝶结耳朵，高高举起小月亮指路：“看，金色流星雨朝那边飞啦！”"
            ][moment]
        case ("share", "turtle"):
            return [
                "小乌龟扶正花朵壳，慢悠悠爬过纸箱边：“一、二、三，没领航员，飞船当然歇着啦。”",
                "小乌龟淡定地举起三根小爪子：“一、二、三，一颗不差，现在换船长最公平。”",
                "小乌龟慢半拍探出壳看流星雨：“哇，一、二、三，两个人一起开就是稳！”"
            ][moment]

        case ("pacifier", "bird"):
            return [
                "小黄鸟扑扑翅膀帮忙找小床：“一、二、四——哎呀跳过三啦，地板角落亮闪闪的是啥？”",
                "小黄鸟轻手轻脚学拍拍：“一、二、四，嘘——不对，补个三，别吵醒小奶嘴哟！”",
                "小黄鸟缩成一团小毛球轻哼：“一、二、四，飞去月亮啦……三也乖乖睡。”"
            ][moment]
        case ("pacifier", "bear"):
            return [
                "勇气小熊挠挠脑袋把红领结拧歪：“塞我怀里会压扁，快看看小黄盒行不行！”",
                "勇气小熊嘴硬小声说：“我才不会想它呢！”说着悄悄扶正红领结一起轻轻拍。",
                "勇气小熊把红领结放平靠在枕头边：“小黄盒打呼噜了，今晚换我陪你抱紧小羊！”"
            ][moment]
        case ("pacifier", "bunnyPal"):
            return [
                "月光兔把长耳朵害羞地打成蝴蝶结，探头往地板角落一指：“那儿藏着迷你小床！”",
                "月光兔轻轻解开长耳朵，像小被角一样盖好盒边：“嘘，乖乖睡，明早见！”",
                "月光兔晃晃长耳朵哼起摇篮曲，把暖暖月光洒在被窝上：“一起飞去月亮玩吧。”"
            ][moment]
        case ("pacifier", "turtle"):
            return [
                "小乌龟扶正花朵壳，慢吞吞比划：“我的壳太硬，还是地板角落那个小家伙最软和。”",
                "小乌龟慢悠悠拍了三下：“一、二、三，拍得越慢，小奶嘴睡得越香呢。”",
                "小乌龟淡定地缩进花朵壳打了个哈欠：“一、二、三，明早咱们准时掀盒盖！”"
            ][moment]

        case ("baby", "bird"):
            return [
                "小黄鸟蹲在沙漏顶上抢拍数：“一、二、四——哎呀又跳过三啦！金沙可别偷跑！”",
                "小黄鸟衔着红叶书签直扑腾：“一、二、四，快插进妈妈口袋，这回绝对忘不了三！”",
                "小黄鸟欢呼着蹦上河对岸：“一、二、四，跳过去啦！”又不好意思补了声：“三！”"
            ][moment]
        case ("baby", "bear"):
            return [
                "勇气小熊扶正歪掉的红领结嘴硬：“沙漏别想欺负人，我替你们盯着它！”",
                "勇气小熊偷偷把红领结又拧歪了点，点头赞叹：“把红叶夹妈妈口袋，这招绝了！”",
                "勇气小熊得意地摆正红领结张开双臂：“一、二、三！跳完我也要加一个大抱抱！”"
            ][moment]
        case ("baby", "bunnyPal"):
            return [
                "月光兔开心得把长耳朵打成蝴蝶结，蹲在绘本边一起守着这十分钟的小沙漏。",
                "月光兔晃着打结的长耳朵笑弯眼：“红叶书签进妈妈口袋，比夹书里聪明多啦！”",
                "月光兔解开长耳朵跟着纵身一跃：“一、二、三！跳！我还没和好朋友抱够呢！”"
            ][moment]
        case ("baby", "turtle"):
            return [
                "小乌龟扶正花朵壳，淡定盯着沙漏：“一、二、三，慢一点落，这十分钟才够长。”",
                "小乌龟慢半拍点点头：“书又不会走，把红叶留给妈妈，这个办法真稳妥。”",
                "小乌龟稳稳数完“一、二、三”才跟上：“哈哈，小兔子跳过去啦，我也刚好到！”"
            ][moment]

        default: // "trip"
            return {
                switch friendID {
                case "bird":
                    return [
                        "小黄鸟歪着脑袋抢拍学暗号：“一、二、四——哎呀又漏三啦！晚安先高再低，记住啦！”",
                        "小黄鸟扑扇翅膀帮按发送键：“一、二、四——嘀！加急晚安飞穿黑云啦！”",
                        "小黄鸟拍着翅膀把飞吻唱给晚风听：“一、二、四，送到啦！”又小声补了句：“三！”"
                    ][moment]
                case "bear":
                    return [
                        "勇气小熊拍拍胸脯嘴硬：“两晚而已我才不想爸爸！”结果偷偷把红领结拧歪啦。",
                        "勇气小熊赶紧扶正歪掉的红领结，举起黄蜡笔帮忙涂金边：“画只大月亮，信号准能到！”",
                        "勇气小熊摆正红领结张开毛茸茸双臂：“顺便把我的大熊抱也一起啵给爸爸！”"
                    ][moment]
                case "bunnyPal":
                    return [
                        "月光兔害羞得把长耳朵打成蝴蝶结，摸摸怀里小月亮：“我的口袋也能一起存晚安！”",
                        "月光兔晃着打结的长耳朵出主意：“黑云藏起真月亮，咱们画一只更亮的发过去！”",
                        "月光兔解开蝴蝶结把两只长耳朵弯成爱心，连同大飞吻一起送给远方的爸爸。"
                    ][moment]
                default: // "turtle"
                    return [
                        "小乌龟扶正背上的花朵壳，慢悠悠数完“一、二、三”：“原来一句话也能存进月亮里呀！”",
                        "小乌龟淡定地拍拍蜡笔盒：“别急，慢慢画、慢慢按发送键，一、二、三，嘀——！”",
                        "小乌龟慢半拍朝窗外吹了口气：“呼——一、二、三，晚安稳稳飞过屋顶啦。”"
                    ][moment]
                }
            }()
        }
    }

    fileprivate init(letter: MoonLetter, original: Self, spoken: Bool = false) {
        let narratorName = spoken ? (letter.pronunciation ?? letter.name) : letter.name
        id = original.personalID
        hook = original.hook
        partnerPages = original.partnerPages
        personalHero = letter
        if original.id != "trip" {
            title = letter.name + " · " + original.title
            let hero: String
            switch original.id {
            case "brush", "shot", "baby":
                hero = "桃桃"
            case "sleep", "pacifier":
                hero = "月宝"
            default:
                hero = "芽芽"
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
            let interestPage = max(0, original.lines.count - 2)
            if let interest = letter.interest {
                quiz[interestPage] = "如果把你喜欢的" + interest + "画进《" + original.title + "》，你想画在哪一页？"
            }
            if letter.shortPrompts == true {
                quiz[interestPage] = letter.interest.map { "你想把" + $0 + "画在哪里？指一指吧。" } ?? "你最喜欢谁？指给我看看。"
            }
            questions = quiz
            let friend = CottageItem.all.first { $0.id == letter.companion && $0.slot == "伙伴" }
            storyFriend = friend?.id
            let moments = Dictionary(uniqueKeysWithValues: original.partnerPages.enumerated().map { ($1, $0) })
            lines = original.lines.enumerated().map { index, line in
                let text = rewrite(line)
                guard let friend, let moment = moments[index], (0..<3).contains(moment) else { return text }
                return text + Self.companionLine(bookID: original.id, friendID: friend.id, moment: moment)
            }
            return
        }
        title = letter.name + "的月亮口袋"
        directory = original.directory + (letter.portrait == 0 ? "" : "/cast\(letter.portrait)")
        var moonQuestions = original.questions.mapValues { $0.replacingOccurrences(of: "芽芽", with: narratorName) }
        if letter.shortPrompts == true { moonQuestions[2] = "月亮在哪里？快指一指，再摸摸小耳朵吧！" }
        questions = moonQuestions
        let beats = letter.beats
        storyFriend = beats.isEmpty ? nil : letter.companion
        lines = original.lines.enumerated().map { index, line in
            // Pages 5, 7, and 9 refer to the child (他->她 for girl); Page 8 refers to Dad alone.
            let childLine = letter.portrait == 1 && [5, 7, 9].contains(index + 1)
                ? line.replacingOccurrences(of: "他", with: "她") : line
            var text = childLine.replacingOccurrences(of: "小嫩芽", with: "小月亮")
                .replacingOccurrences(of: "他们", with: "两个人")
                .replacingOccurrences(of: "芽芽", with: narratorName)
            if index == 6, let interest = letter.interest {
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
            guard let original = CottageSample.collection.first(where: { $0.id == edition.topic }),
                  !original.lines.isEmpty else { return nil }
            return original.personalized(edition.hero).archived(edition.key, number: index + 1)
        }
        return CottageSample.collection.compactMap { original in
            guard !original.lines.isEmpty, let letter = personalization(for: original.id),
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
        let shortOrder = ["brush", "share", "shot", "pacifier"]
        let nightOrder = ["sleep", "trip", "baby", "pacifier", "school"]
        let preferred = favorite.flatMap { related[$0] }
        let first: [String]
        if let preferred, !night || nightOrder.contains(preferred) {
            first = [preferred]
        } else {
            first = []
        }
        let order = night
            ? (["sleep", "trip"] + first + ["baby", "pacifier", "school"] + available)
            : (first + shortOrder + available)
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
        case "brush": return Guide("闭嘴不肯刷牙", "门牙咔哒落了锁，还挂上“今日关门”的大牌子！牙刷小恐龙在泡泡里急得直摇红旗，谁来喊开这扇大门、当一回红绿灯总指挥？", "今晚刷牙，你想先当喊开门的小副驾，还是举手喊‘红灯’的总指挥？", "当刷牙总指挥")
        case "school": return Guide("入园舍不得分", "左右两只脚在门口吵起架来！妈妈往橡果口袋里吹进三个暖抱抱，可午睡时只剩最后一个，按下去还是留一半？", "明天出门前，要不要也在口袋里吹三个暖抱抱？", "带着抱抱去上学")
        case "sleep": return Guide("关灯怕黑找妈", "灯刚一关，窗帘沙沙作响，墙上竟长出一对会点头的歪耳朵怪影！快举起小手电筒，一起把神秘来客抓个现行。", "今晚关灯前，要不要也拿手电筒找找房间里的歪耳朵影子？", "陪小夜灯破案")
        case "shot": return Guide("打针紧张发抖", "一听要去打预防针，怀里的小熊突然重了十斤！心里的小鼓手咚咚敲不停，窗外那朵大胖云朵，怎么吹都吹不走……", "下次心里的小鼓手咚咚敲时，想不想和我一起对着胖云朵呼气？", "吹飞窗外胖云朵")
        case "share": return Guide("抢玩具闹脾气", "方向盘差点抢成两半！奇怪，没人和自己抢了，一个人喊破嗓子，纸箱飞船怎么纹丝不动？缺的到底是谁？", "下次两个人抢着玩，要不要也约好‘满三颗星就换船长’？", "当飞船小船长")
        case "pacifier": return Guide("睡前想念奶嘴", "哈——欠，小奶嘴也困啦！挤摇篮会被蹬下床，进被窝会压成小扁饼……快去地板角落找找，是谁在小黄盒里呼噜噜？", "今晚睡前，要不要也轻轻拍拍小黄盒说声‘乖乖睡，明早见’？", "哄小奶嘴睡觉")
        case "baby": return Guide("有了二宝争宠", "书里小兔子蹲河边两天腿都麻了，偏偏宝宝一哭，妈妈刚翻开的十分钟沙漏却在哗哗偷跑！有什么鬼点子能让它急刹车？", "今晚属于我们的十分钟，你当队长，想先和我一起做什么？", "按住专属小沙漏")
        default: return Guide("爸爸出差想家", "扣下一只拖鞋，爸爸就走不了啦！两人约好用月亮口袋和摸耳朵存晚安，可第二晚黑云突然吞掉了月亮，信号怎么发过去？", "今晚摸摸小耳朵，想在月亮口袋里藏一句什么晚安？", "发一封月亮晚安")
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
        if personalHero == nil, let seconds = Self.durations[id], seconds > 0 {
            return seconds >= 60
                ? String(format: "%d 分 %02d 秒", seconds / 60, seconds % 60)
                : "\(seconds) 秒"
        }
        let chars = lines.joined().count
        let base = Self.durations[originalID] ?? 0
        let estimated = max(30, chars > 0 ? Int((Double(chars) * 0.25).rounded()) : base)
        let halfMinutes = max(2, Int((Double(estimated) / 30.0).rounded()))
        return halfMinutes.isMultiple(of: 2)
            ? "约 \(halfMinutes / 2) 分钟"
            : String(format: "约 %.1f 分钟", Double(halfMinutes) / 2.0)
    }
}

// Parameterized {child}/{friend} script templates stay aligned with each book's pages.json.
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
        case "brush", "shot", "baby": "桃桃"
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

/// Optional cloud/preview story interactive metadata stored locally per book version.
struct StoryReadingGuide: Codable, Equatable, Sendable {
    let refrain: String?
    let interactionCues: [String]?

    var trimmedRefrain: String? {
        guard let value = refrain?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }

    func cue(for page: Int) -> String? {
        guard let interactionCues, interactionCues.indices.contains(page) else { return nil }
        let value = interactionCues[page].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    var isEmpty: Bool {
        trimmedRefrain == nil && (interactionCues?.allSatisfy {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } ?? true)
    }
}

extension ReadAlongLocalPreferences {
    func storyReadingGuide(for version: UUID) -> StoryReadingGuide? {
        let saved = preferences.dictionary(forKey: activityKey + ".storyGuides.v1")
        guard let data = saved?[version.uuidString] as? Data else { return nil }
        return try? JSONDecoder().decode(StoryReadingGuide.self, from: data)
    }

    func remember(_ guide: StoryReadingGuide, version: UUID) {
        guard !guide.isEmpty else { return }
        let key = activityKey + ".storyGuides.v1"
        var saved = preferences.dictionary(forKey: key) ?? [:]
        saved[version.uuidString] = try? JSONEncoder().encode(guide)
        preferences.set(saved, forKey: key)
    }
}

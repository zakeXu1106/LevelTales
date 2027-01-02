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
    private(set) var lines: [String]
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
        case "brush": return "嘟嘟嘟，刷刷刷"
        case "school": return "你好呀"
        case "sleep": return "沙，沙沙"
        case "shot": return "咚咚咚咚咚"
        case "trip": return "啵！"
        case "share": return "三、二、一，发射！"
        case "pacifier": return "晚安，明早见。"
        case "baby": return "三！"
        default: return ""
        }
    }

    var tenMinuteCast: Int {
        let cast = personalHero?.portrait ?? featuredPortrait ?? 1
        return CottageWardrobe.names.indices.contains(cast) ? cast : 1
    }
    var hasTenMinutes: Bool { originalID == "baby" && !lines.isEmpty }
    var preferredMode: SampleReadingMode { .listen }
    private static let simpleScripts: [String: [String]] = {
        guard let url = ReadAlongBook.media("Family/simple.json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: [String]].self, from: data)) ?? [:]
    }()

    // Keep saved personal editions and their commissioned narration intact.
    var offersSimpleEdition: Bool {
        personalHero == nil && !lines.isEmpty && Self.simpleScripts[originalID]?.count == lines.count
    }

    // Keep original recording keys intact, including their punctuation.
    func readerLine(_ index: Int, simple: Bool) -> String {
        guard lines.indices.contains(index) else { return "" }
        if simple { return simpleLine(index) }
        return Self.readableCounts(lines[index])
    }

    static func readableCounts(_ text: String) -> String {
        text.replacingOccurrences(of: "一——", with: "一！")
            .replacingOccurrences(of: "二——", with: "二！")
    }

    func simpleLine(_ index: Int) -> String {
        guard lines.indices.contains(index) else { return "" }
        guard offersSimpleEdition, let script = Self.simpleScripts[originalID] else { return lines[index] }
        return Self.render(script[index], portrait: activePortrait, name: featuredHeroName)
    }

    var editionLabel: String { offersSimpleEdition ? "简短版 · 本机朗读" : narrationLabel }
    var editionTime: String {
        guard offersSimpleEdition else { return listeningTime }
        let chars = lines.indices.reduce(0) { $0 + simpleLine($1).count }
        let seconds = Int((Double(chars) / 4 + Double(lines.count) * 0.55) / 10 + 0.5) * 10
        return seconds == 60 ? "约 1 分钟" : "约 \(seconds) 秒"
    }

    var featuredVoice: String { narrationLabel }
    var featuredTime: String { listeningTime }

    func featuring(_ portrait: Int) -> Self {
        guard personalHero == nil, (0...2).contains(portrait) else { return self }
        guard var copy = Self.collection.first(where: { $0.id == id }) else { return self }
        copy.featuredPortrait = portrait
        if portrait != defaultPortrait {
            copy.lines = copy.lines.indices.map { copy.playfulLine($0) }
        }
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
        case "brush": return "今晚刷牙也由你来亮红灯。你举手，我就停下来。"
        case "school": return "明天出门前，我再往你口袋里吹三个大大的抱抱。"
        case "sleep": return "门缝留这么宽，我就在外面。晚安，小饺子。"
        case "shot": return "害怕的时候，可以跟我说。我会陪你等一等。"
        case "share": return "明天还想开飞船吗？我来帮你找那颗西瓜星。"
        case "pacifier": return "有一点想它也没关系。我陪你哼一首歌。"
        case "baby": return "我还没抱够呢。明天的十分钟，我们做什么？"
        default: return "摸摸耳朵，听见我的晚安了吗？"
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
        let file = String(format: "%02d.m4a", pageIndex + 1)
        let changed = activePortrait != defaultPortrait && lines.indices.contains(pageIndex)
            && Self.tracks[originalID]?[file]?.text != lines[pageIndex]
        let prefix = changed ? "cast\(activePortrait)/" : ""
        return "\(directory)/audio/\(prefix)\(file)"
    }

    private func track(_ page: Int) -> Track.Page? {
        let file = String(audioPath(for: page).dropFirst(directory.count + "/audio/".count))
        guard let clip = Self.tracks[originalID]?[file], clip.text == lines[page] else { return nil }
        return clip
    }
    func audioURL(for pageIndex: Int, in bundle: Bundle = .main) -> URL? {
        guard personalHero == nil, lines.indices.contains(pageIndex), track(pageIndex) != nil else { return nil }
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
    var hasRecordedAudio: Bool {
        personalHero == nil && !lines.isEmpty && lines.indices.allSatisfy { audioURL(for: $0) != nil }
    }
    var narrationLabel: String {
        if personalHero?.bailianVoice != nil { return "百炼童声" }
        return hasRecordedAudio ? "AI 朗读" : "本机朗读"
    }
    func question(_ page: Int) -> String? { questions[page] }

    // Question keys and partnerPages use the reader's zero-based page index.
    static let collection = [
        Self("brush", "Train", "谁把火车停住了？", "最里面那颗牙好痒。张着嘴巴，怎么喊停呢？", [
            3: "指一指，最里面的牙在哪儿？", 5: "试试举起手，看我能不能马上停住。"], [2, 4, 7]),
        Self("school", "School", "口袋里的三个抱抱", "两只脚在门口吵起了架。小口袋里装得下妈妈吗？", [
            1: "你想把抱抱装在哪儿？", 6: "用两根手指走过桥，来碰一碰我的手指吧。"], [2, 5, 8]),
        Self("sleep", "Sleep", "歪耳朵，今晚留下来好吗？", "小脑袋不动了，墙上的长耳朵影子怎么还在动？", [
            1: "哪一只耳朵歪了？", 7: "你想给脚步声留多宽的门缝？用手比一比。"], [1, 5, 8]),
        Self("shot", "Shot", "小熊怎么变重了？", "一听要打针，小熊就变重了。谁能抱动它？", [
            1: "你找到蓝围巾了吗？", 5: "要不要也握握我的手？"], [2, 5, 7]),
        Self("trip", "Trip", "爸爸把晚安藏在月亮里", "爸爸出差了。月亮不见了，晚安怎么送给他？", [
            2: "只用一个声音，你会怎么说晚安？", 6: "你想把月亮画在哪里？"], [2, 6, 8]),
        Self("share", "Share", "船长，往哪儿开？", "飞船有两位船长，却只有一个方向盘。", [
            3: "我们也来拍三下吧。", 5: "现在谁开飞船，谁用望远镜看路？"], [1, 4, 6]),
        Self("pacifier", "Rest", "奶嘴今晚睡哪儿？", "小羊的床很暖和，可摇篮已经被占得满满当当，小奶嘴今晚睡哪儿呢？", [
            1: "你看看小摇篮，还能挤下小奶嘴吗？", 4: "一起轻轻拍三下，听听盒子里谁打起了呼噜。"], [1, 4, 6]),
        Self("baby", "Baby", "妈妈，数到三再走", "数到三，小兔子就跳过河。妈妈怎么总数不到三？", [
            4: "找找看，谁也学着小兔子蹲起来了？", 6: "怎么让沙子也等一等呢？"], [2, 5, 8])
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
        let lines: [String]
        switch (bookID, friendID) {
        case ("brush", "bird"):
            lines = ["小黄鸟跟着叮了一声。", "小黄鸟啾了一声：“还有最里面那颗牙！”", "小黄鸟急忙收住翅膀，也跟着当起了小木头人。"]
        case ("brush", "bear"):
            lines = ["勇气小熊拿红领结当车票。", "勇气小熊咬着票，含含糊糊地说：“停！”", "勇气小熊的两只脚还停在半空呢。"]
        case ("brush", "bunnyPal"):
            lines = ["月光兔的长耳朵跟着刷刷摇。", "月光兔张开嘴，只吹出一个泡泡。", "月光兔连耳朵尖都不动了。"]
        case ("brush", "turtle"):
            lines = ["小乌龟背着花朵壳，上车啦。", "小乌龟把小爪子伸了出来。", "小乌龟停在原地，只有眼睛眨了一下。"]
        case ("school", "bird"):
            lines = ["小黄鸟也朝大黄脸点了点头。", "小黄鸟站在桥头，啾啾叫着给大家加油。", "小黄鸟扑棱棱，飞得还没有两只脚快。"]
        case ("school", "bear"):
            lines = ["勇气小熊把红领结系成一朵小花。", "勇气小熊蹲下来，扶住了桥脚。", "勇气小熊跑得红领结都飘起来了。"]
        case ("school", "bunnyPal"):
            lines = ["月光兔踮起脚，长耳朵刚好够到花瓣。", "月光兔把一只耳朵搭到了桥那头。", "月光兔的两只长耳朵也跟着一甩一甩往前跑。"]
        case ("school", "turtle"):
            lines = ["小乌龟背上的花朵壳，也有一张小黄脸。", "小乌龟钻到桥底下，试了试高矮。", "小乌龟还在门口，四只脚已经跑得飞快。"]
        case ("sleep", "bird"):
            lines = ["小黄鸟歪着头瞧：“咦，墙上那只歪耳朵怎么还在点头？”", "小黄鸟啾了一声：“耳朵藏哪儿啦？”", "小黄鸟把小嘴藏进翅膀里。"]
        case ("sleep", "bear"):
            lines = ["勇气小熊悄悄攥住红领结。", "勇气小熊翻了翻枕头。耳朵也没躲在下面。", "勇气小熊往被窝里缩了缩，只露出两只耳朵。"]
        case ("sleep", "bunnyPal"):
            lines = ["月光兔摸了摸自己的长耳朵。两只都在呀。", "月光兔想把耳朵借给墙壁一会儿。", "月光兔把耳朵轻轻搭在枕边。"]
        case ("sleep", "turtle"):
            lines = ["小乌龟只从花朵壳里露出一只眼。", "小乌龟背上，也有一颗星星。", "小乌龟把脑袋搁在被角上听。"]
        case ("shot", "bird"):
            lines = ["小黄鸟跟着心跳打拍子，啾啾啾！", "小黄鸟也鼓起了腮帮子。", "小黄鸟用翅膀轻轻碰了碰那颗星星。"]
        case ("shot", "bear"):
            lines = ["勇气小熊的红领结也跟着一跳一跳。", "勇气小熊悄悄吸了一大口气。", "勇气小熊整了整红领结，骄傲地凑近那颗黄星星。"]
        case ("shot", "bunnyPal"):
            lines = ["月光兔把长耳朵贴过来听。", "月光兔吹了一口气，吹动了自己的胡须。", "月光兔轻轻弯下长耳朵，挨着小花贴布点点头。"]
        case ("shot", "turtle"):
            lines = ["小乌龟把听诊器贴在花朵壳上。咚，咚。", "小乌龟伸长脖子，朝窗外吹气。", "小乌龟亮了亮背上的花朵壳，替这颗星星奖轻轻鼓掌。"]
        case ("trip", "bird"):
            lines = ["小黄鸟差点唱出声，赶快合上嘴。", "小黄鸟啾了一声，指了指黄蜡笔。", "小黄鸟扇了扇翅膀，送那一声晚安一程。"]
        case ("trip", "bear"):
            lines = ["勇气小熊把秘密藏进了红领结。", "勇气小熊用爪子压住纸角。", "勇气小熊双手一松，秘密也飞走了。"]
        case ("trip", "bunnyPal"):
            lines = ["月光兔把长耳朵合得严严实实。", "月光兔弯起耳朵，比了比月牙的弧度。", "月光兔把耳朵打开，让那一声晚安飞过去。"]
        case ("trip", "turtle"):
            lines = ["小乌龟把秘密藏进花朵壳。", "小乌龟趴在纸角，帮忙压一压。", "小乌龟伸出头，也朝月牙亲了一下。"]
        case ("share", "bird"):
            lines = ["小黄鸟坐在后排，等得打了个哈欠。", "小黄鸟跟着拍了三下翅膀。啾啾啾！", "小黄鸟张开翅膀，接住了金雨。"]
        case ("share", "bear"):
            lines = ["勇气小熊把红领结系成了安全带。", "勇气小熊的两只熊掌也拍在了一起。", "勇气小熊的红领结变成了金色。"]
        case ("share", "bunnyPal"):
            lines = ["月光兔把长耳朵伸出了天窗。", "月光兔的耳朵跟着拍了三下。", "月光兔的耳朵尖上挂满了小尾巴。"]
        case ("share", "turtle"):
            lines = ["小乌龟从花朵壳里探头看了看。", "小乌龟在壳上敲了第三下。", "小乌龟的壳上开出了一朵金花。"]
        case ("pacifier", "bird"):
            lines = ["小黄鸟收起翅膀：“啾，连我也挤不下啦！”", "小黄鸟也踮着脚尖，把翅膀收得静悄悄的。", "小黄鸟轻轻跟着哼。"]
        case ("pacifier", "bear"):
            lines = ["勇气小熊赶紧把红领结挪开。", "勇气小熊替小奶嘴掖好被角。", "勇气小熊也在歌声里打了个哈欠。"]
        case ("pacifier", "bunnyPal"):
            lines = ["月光兔赶快收好两只长耳朵。", "月光兔把耳朵贴在盒边听。", "月光兔朝天上的小羊挥挥手。"]
        case ("pacifier", "turtle"):
            lines = ["小乌龟往花朵壳里缩了缩，给小羊腾地方。", "小乌龟也轻轻打起了呼噜。", "小乌龟在被子底下摇起了小船。"]
        case ("baby", "bird"):
            lines = ["小黄鸟把翅膀也收好，等着听。", "小黄鸟轻轻啾了一声，陪着坐了下来。", "小黄鸟替红叶子扇了扇风。"]
        case ("baby", "bear"):
            lines = ["勇气小熊解下红领结，铺成小坐垫。", "勇气小熊也一屁股坐回了垫子上。", "勇气小熊摸了摸自己胸前的小口袋。"]
        case ("baby", "bunnyPal"):
            lines = ["月光兔竖起长耳朵，等着听。", "月光兔的耳朵也跟着垂了下来。", "月光兔伸出耳朵，轻轻碰了碰那片叶子。"]
        case ("baby", "turtle"):
            lines = ["小乌龟把花朵壳靠在沙漏旁。", "小乌龟伸出小爪子，按在书页上。", "小乌龟把书摊在背上，稳稳地托住。"]
        default: return ""
        }
        return lines.indices.contains(moment) ? lines[moment] : ""
    }

    fileprivate init(letter: MoonLetter, original: Self, spoken: Bool = false) {
        let narratorName = spoken ? (letter.pronunciation ?? letter.name) : letter.name
        id = original.personalID
        hook = original.hook
        partnerPages = original.partnerPages
        personalHero = letter
        if original.id != "trip" {
            title = letter.name + " · " + original.title
            directory = original.directory + (letter.portrait == original.defaultPortrait ? "" : "/cast\(letter.portrait)")
            var quiz = original.questions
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
            lines = original.lines.indices.map { index in
                let text = original.scriptLine(index, portrait: letter.portrait, name: narratorName,
                                               aliases: [letter.name, letter.pronunciation ?? ""])
                guard let friend, let moment = moments[index], (0..<3).contains(moment) else { return text }
                return text + Self.companionLine(bookID: original.id, friendID: friend.id, moment: moment)
            }
            return
        }
        title = letter.name + "的月亮口袋"
        directory = original.directory + (letter.portrait == 0 ? "" : "/cast\(letter.portrait)")
        var moonQuestions = original.questions
        if letter.shortPrompts == true { moonQuestions[2] = "月亮在哪里？快指一指，再摸摸小耳朵吧！" }
        questions = moonQuestions
        let beats = letter.beats
        storyFriend = beats.isEmpty ? nil : letter.companion
        lines = original.lines.indices.map { index in
            var text = original.scriptLine(index, portrait: letter.portrait, name: narratorName)
            text += beats[index] ?? ""
            if index == 6, let interest = letter.interest {
                text += "画完月亮，" + narratorName + "又悄悄想：明天还要在月亮旁边画上最喜欢的" + interest + "。"
            }
            return text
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
        original = source.featuring(book.activePortrait)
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
        if version == nil, original.lines.indices.contains(index), original.lines[index] == lines[index], let file = original.audioURL(for: index) { return file }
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
        case "brush": return Guide("刷牙怕痒", hook, "你想怎样告诉我停一下？", "当红绿灯")
        case "school": return Guide("入园舍不得分开", hook, "明天出门前，要装几个抱抱？", "带着抱抱去上学")
        case "sleep": return Guide("关灯有点怕", hook, "今晚想留多宽的门缝？", "找找歪耳朵")
        case "shot": return Guide("打针紧张", hook, "紧张的时候，想让我怎么陪你？", "给小熊看诊")
        case "share": return Guide("都想先玩", hook, "下次用什么信号换船长？", "当飞船小船长")
        case "pacifier": return Guide("睡前想念奶嘴", hook, "今晚哼哪首歌给奶嘴听？", "哄小奶嘴睡觉")
        case "baby": return Guide("想单独和妈妈玩", hook, "属于我们的十分钟，想先做什么？", "留住十分钟")
        default: return Guide("爸爸出差", hook, "我们也在月亮里存一句晚安，好吗？", "给爸爸送晚安")
        }
    }

    private struct Track: Decodable {
        struct Page: Decodable { let file, text: String; let durationSeconds: Double }
        let pages: [Page]
        let variants: [Page]?
    }

    private static let tracks = Dictionary(uniqueKeysWithValues: collection.map { book in
        let track = ReadAlongBook.media(book.directory + "/audio/manifest.json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(Track.self, from: $0) }
        let clips = (track?.pages ?? []) + (track?.variants ?? [])
        return (book.id, Dictionary(clips.map { ($0.file, $0) }, uniquingKeysWith: { first, _ in first }))
    })

    var listeningTime: String {
        let seconds = personalHero == nil
            ? Int(lines.indices.reduce(0.0) { $0 + (track($1)?.durationSeconds ?? 0) }.rounded()) : 0
        if seconds > 0 {
            return seconds >= 60
                ? String(format: "%d 分 %02d 秒", seconds / 60, seconds % 60)
                : "\(seconds) 秒"
        }
        let chars = lines.joined().count
        let estimated = max(30, Int((Double(chars) * 0.25).rounded()))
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

    private func scriptLine(_ index: Int, portrait: Int, name: String, aliases: [String] = []) -> String {
        guard hasPlayfulScript, let script = Self.scripts[originalID] else { return lines[index] }
        return Self.render(script[index], portrait: portrait, name: name, aliases: aliases)
    }

    static func render(_ line: String, portrait: Int, name: String, aliases: [String] = []) -> String {
        let other = portrait == 1 ? "芽芽" : "桃桃"
        let friend = name == other || aliases.contains(other) ? "小伙伴" : other
        let endearment: String
        switch name {
        case "芽芽": endearment = "小、嫩、芽"
        case "桃桃": endearment = "小、桃、花"
        case "月宝": endearment = "小、月、亮"
        default: endearment = "小、宝、贝"
        }
        return line.replacingOccurrences(of: "小、嫩、芽", with: endearment)
            .replacingOccurrences(of: "{friend}", with: friend)
            .replacingOccurrences(of: "{child}", with: name)
    }

    func playfulLine(_ index: Int, spoken: Bool = false) -> String {
        guard lines.indices.contains(index) else { return "" }
        let name = spoken ? personalHero?.pronunciation ?? featuredHeroName : featuredHeroName
        return scriptLine(index, portrait: activePortrait, name: name,
                          aliases: [featuredHeroName, personalHero?.pronunciation ?? ""])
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

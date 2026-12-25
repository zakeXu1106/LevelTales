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
    let id: String
    let title: String
    let lines: [String]
    let questions: [Int: String]
    private let directory: String

    private init(_ id: String, _ folder: String, _ title: String, _ questions: [Int: String]) {
        self.id = id
        self.title = title
        self.questions = questions
        directory = "Family/\(folder)"
        lines = ReadAlongBook.media("\(directory)/pages.json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }

    var topic: String { FamilyScenario.all.first { $0.id == id }?.title ?? "" }
    var cover: String { "\(directory)/cover.jpg" }
    func image(_ page: Int) -> String { "\(directory)/\(page + 1).jpg" }
    func audioPath(for pageIndex: Int) -> String {
        "\(directory)/audio/\(String(format: "%02d", pageIndex + 1)).m4a"
    }
    func audioURL(for pageIndex: Int, in bundle: Bundle = .main) -> URL? {
        guard pageIndex >= 0 else { return nil }
        let path = audioPath(for: pageIndex)
        if let url = ReadAlongBook.media(path, in: bundle) { return url }
        guard bundle == .main else { return nil }
        for candidate in Bundle.allBundles where candidate != .main {
            if let url = ReadAlongBook.media(path, in: candidate) { return url }
        }
        return nil
    }
    var hasRecordedAudio: Bool { audioURL(for: 0) != nil }
    var narrationLabel: String { hasRecordedAudio ? "AI 朗读" : "本机朗读" }
    func question(_ page: Int) -> String? { questions[page] }

    // Question keys use the reader's zero-based page index.
    static let collection = [
        Self("brush", "Train", "泡泡火车最后一站", [
            5: "如果你是司机，想往哪边开？", 12: "你和爸爸妈妈想约定什么暂停手势？"]),
        Self("school", "School", "口袋里的三个抱抱", [
            3: "要是能带一个抱抱出门，你想把它藏在哪儿？", 9: "芽芽可以怎么邀请小朋友一起搭积木？"]),
        Self("sleep", "Sleep", "小夜灯的最后一班岗", [
            5: "猜猜看，墙上那对长耳朵是谁的？", 11: "你想用小手变出什么影子？"]),
        Self("shot", "Shot", "勇敢也可以掉眼泪", [
            6: "小熊有点怕，你会怎么陪它？", 10: "要是你也有点紧张，想让大人怎么帮你？"]),
        Self("trip", "Trip", "爸爸把晚安藏在月亮里", [
            5: "你想在月亮口袋里藏一句什么话？", 10: "看不见月亮时，还能怎么给爸爸送晚安？"]),
        Self("share", "Share", "两个人才能开的飞船", [
            7: "两个人都想开飞船，有什么好办法？", 12: "如果你是芽芽，现在想对桃桃说什么？"]),
        Self("pacifier", "Rest", "奶嘴也需要睡觉", [
            3: "小奶嘴的床会是什么样的？", 10: "难过的时候，什么能让你舒服一点？"]),
        Self("baby", "Baby", "只属于我们的十分钟", [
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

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
        guard !filename.isEmpty, let bundle = Bundle.main.resourceURL else { return nil }
        let path = bundle.appending(path: "ReadAlongMedia", directoryHint: .isDirectory).appending(path: filename)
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
    let id: Int
    let title: String
    let lines: [String]
    static let train: Self = {
        let data = ReadAlongBook.media("Family/Train/pages.json").flatMap { try? Data(contentsOf: $0) }
        let pages = data.flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        return Self(id: 4, title: "泡泡火车最后一站", lines: pages)
    }()
    var cover: String { id == 4 ? "Family/Train/cover.jpg" : image(0) }
    func image(_ page: Int) -> String {
        id == 4 ? "Family/Train/\(page + 1).jpg" : "Cottage/sample\(id)-\(page).png"
    }
    // Keep page transitions gentle. Adapt in small steps to the installed voice.
    static func nextTrainRate(_ current: Float, elapsed: Double, spoken: Int, total: Int) -> Float {
        guard total > 0, spoken > 0, elapsed.isFinite, elapsed > 0 else { return current }
        let expected = 230 * Double(spoken) / Double(total)
        let delta = Float((elapsed / expected - 1) * 0.07)
        return min(0.48, max(0.35, current + min(0.012, max(-0.012, delta))))
    }

    func question(_ page: Int) -> String? {
        guard id == 4 else { return nil }
        switch page {
        case 5: return "如果你是司机，想往哪边开？"
        case 12: return "你和爸爸妈妈想约定什么暂停手势？"
        default: return nil
        }
    }
    static let examples = [
        Self(id: 0, title: "Zane 和牙齿里的小怪兽", lines: [
            "Zane 的牙刷旁，蹲着一只小恐龙。", "“救命，我的牙齿里藏了一只小怪兽！”",
            "Zane 凑近一看，原来是一粒小芝麻。", "“让我来！”牙刷举起毛茸茸的小手。",
            "左边转小圈，泡泡排成队。", "右边转小圈，芝麻坐上了泡泡船。",
            "爸爸帮忙刷刷最里面，噗，芝麻船开走啦！", "恐龙咧开嘴，笑得比牙刷还要白。"]),
        Self(id: 1, title: "爸爸把晚安藏在了月亮里", lines: [
            "爸爸要出门了，小禾抱着箱子不松手。","“我还想听你说晚安。”",
            "爸爸指了指月亮，“我们给它留两句话吧。”","“晚安，小禾。”爸爸把第一句话送上天。",
            "第二天，爸爸出差了。两只拖鞋安安静静靠在一起。","小禾抬头一看，月亮从云朵里探出脸。",
            "她想起了那句熟悉的晚安，心里暖了一点。","“晚安，爸爸。”第二句话也飞上了天。"]),
        Self(id: 2, title: "小桃子的幼儿园第一天", lines: [
            "小桃子的书包里，装着一颗纸星星。","到了幼儿园门口，脚丫却不想走。",
            "“想妈妈的时候，可以摸一摸星星。”","妈妈告诉她，午睡后外婆会来接她。",
            "小桃子挥挥手，跟老师进了门。","有个小朋友问，“我们可以一起画星星吗？”",
            "两个人画了一整片星空。","外婆来时，小桃子给她挑了一颗最大的星星。"]),
        Self(id: 3, title: "小宇航员的月球旅行", lines: [
            "睡衣口袋里，有一张去月球的车票。","舷窗亮了。三、二、一，出发！",
            "小宇航员看见一颗橘子色的星球。","“请问月亮住在哪儿？”",
            "星球转了个圈，露出一条银白色的小路。","月亮在路的尽头打了个哈欠。",
            "“原来你也困了。”小宇航员轻轻挥手。","火箭飞回了枕头边。晚安，月亮。"])
    ]
}

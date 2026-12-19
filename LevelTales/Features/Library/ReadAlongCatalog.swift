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

    static let all: [Self] = {
        guard let file = ReadAlongBook.media("Family/stories.json"),
              let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }()
}

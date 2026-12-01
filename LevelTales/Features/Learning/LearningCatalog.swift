import Foundation

/// Reading levels and their product targets. The alignment is an approximate guide for families.
enum LearningLevel: Int, Codable, CaseIterable, Identifiable, Comparable, Sendable {
    case one = 1, two, three, four, five, six

    var id: Int { rawValue }
    var label: String { "L\(rawValue)" }

    var alignment: String {
        switch self {
        case .one: "Pre-A1 · Starters 起步"
        case .two: "Pre-A1 · Starters"
        case .three: "A1 · Movers 起步"
        case .four: "A1 · Movers"
        case .five: "A1+ · Flyers 起步"
        case .six: "A2 · Flyers"
        }
    }

    var vocabularyRange: String {
        switch self {
        case .one: "约 150 词"
        case .two: "约 150–300 词"
        case .three: "约 300–500 词"
        case .four: "约 500–750 词"
        case .five: "约 750–1,000 词"
        case .six: "约 1,000–1,300 词"
        }
    }

    var storyWordRange: ClosedRange<Int> {
        switch self {
        case .one: 40...60
        case .two: 80...130
        case .three: 130...180
        case .four: 180...250
        case .five: 250...320
        case .six: 320...400
        }
    }

    var maxSentenceWords: Int {
        switch self {
        case .one: 5
        case .two: 8
        case .three: 10
        case .four: 12
        case .five: 14
        case .six: 16
        }
    }

    var newWordQuota: Int {
        switch self {
        case .one: 2
        case .two: 4
        case .three, .four: 5
        case .five, .six: 6
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct LearningWord: Codable, Hashable, Identifiable, Sendable {
    let lemma: String
    let wordForms: [String]
    let pos: String
    let phonetic: String
    let zh: String
    let level: LearningLevel
    let isSightWord: Bool
    let frequencyRank: Int

    var id: String { lemma }
}

enum LearningQuizType: String, Codable, CaseIterable, Sendable {
    case detail, wordMeaning, understanding
}

struct LearningQuizItem: Codable, Hashable, Sendable {
    let type: LearningQuizType
    let question: String
    let options: [String]
    let correctIndex: Int
    let evidenceSentence: String
    let word: String?

    init(type: LearningQuizType, question: String, options: [String], correctIndex: Int,
         evidenceSentence: String, word: String? = nil) {
        self.type = type
        self.question = question
        self.options = options
        self.correctIndex = correctIndex
        self.evidenceSentence = evidenceSentence
        self.word = word
    }
}

enum LearningStorySource: String, Codable, Sendable {
    case model, template
}

struct LearningStory: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let level: LearningLevel
    let theme: String
    let title: String
    let paragraphs: [String]
    let newWords: [String]
    let quiz: [LearningQuizItem]
    let source: LearningStorySource
    let templateID: String?
    let createdAt: Date

    init(id: String, level: LearningLevel, theme: String, title: String,
         paragraphs: [String], newWords: [String], quiz: [LearningQuizItem],
         source: LearningStorySource = .template, templateID: String? = nil, createdAt: Date = .now) {
        self.id = id
        self.level = level
        self.theme = theme
        self.title = title
        self.paragraphs = paragraphs
        self.newWords = newWords
        self.quiz = quiz
        self.source = source
        self.templateID = templateID ?? (source == .template ? id : nil)
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try fields.decode(String.self, forKey: .id),
            level: try fields.decode(LearningLevel.self, forKey: .level),
            theme: try fields.decode(String.self, forKey: .theme),
            title: try fields.decode(String.self, forKey: .title),
            paragraphs: try fields.decode([String].self, forKey: .paragraphs),
            newWords: try fields.decode([String].self, forKey: .newWords),
            quiz: try fields.decode([LearningQuizItem].self, forKey: .quiz),
            source: try fields.decodeIfPresent(LearningStorySource.self, forKey: .source) ?? .template,
            templateID: try fields.decodeIfPresent(String.self, forKey: .templateID),
            createdAt: try fields.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        )
    }
}

struct LearningTheme: Codable, Hashable, Identifiable, Sendable {
    let key: String
    let en: String
    let zh: String
    let icon: String

    var id: String { key }

    var symbol: String {
        switch key {
        case "animals": "pawprint.fill"
        case "dinosaurs": "fossil.shell.fill"
        case "space": "sparkles"
        case "ocean": "water.waves"
        case "trains": "train.side.front.car"
        case "food": "fork.knife"
        case "sports": "basketball.fill"
        case "seasons": "leaf.fill"
        case "family": "house.fill"
        case "friends": "heart.fill"
        case "farm": "carrot.fill"
        default: "square.on.circle.fill"
        }
    }
}

struct LearningPlacementQuestion: Codable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case wordToImage, audioToImage, sentenceComp
    }

    struct Option: Codable, Sendable {
        let image: String?
        let text: String?
        let accessibilityText: String?
        let isCorrect: Bool
    }

    let id: String
    let level: LearningLevel
    let type: Kind
    let promptText: String
    let promptAudio: Bool
    let options: [Option]

    var isValid: Bool {
        guard !promptText.isEmpty, (3...4).contains(options.count),
              options.filter(\.isCorrect).count == 1 else { return false }
        let labels = options.compactMap { option in
            switch type {
            case .wordToImage, .audioToImage:
                guard let image = option.image, !image.isEmpty,
                      let label = option.accessibilityText, !label.isEmpty else { return nil as String? }
                return image
            case .sentenceComp:
                return option.text ?? option.image
            }
        }
        return labels.count == options.count && Set(labels).count == options.count
    }
}

/// The bundle owns the seed version. Reading it into immutable indexes is idempotent.
struct LearningCatalog: Sendable {
    static let shared = LearningCatalog(bundle: .main)

    let words: [LearningWord]
    let stories: [LearningStory]
    let questions: [LearningPlacementQuestion]
    let themes: [LearningTheme]
    let synonyms: [String: String]
    let blacklist: Set<String>
    let contractions: [String: String]
    let properNouns: Set<String>

    private let entriesByForm: [String: LearningWord]
    private let entriesByLevel: [LearningLevel: [LearningWord]]
    private let patternBanks: [PatternBank]

    init(bundle: Bundle) {
        self.init { name in
            guard let url = bundle.url(forResource: name, withExtension: "json", subdirectory: "seed")
                ?? bundle.url(forResource: name, withExtension: "json") else { return nil }
            return try? Data(contentsOf: url)
        }
    }

    init(dataForResource: (String) -> Data?) {
        func read<Value: Decodable>(_ name: String, default fallback: Value) -> Value {
            guard let data = dataForResource(name) else { return fallback }
            return (try? JSONDecoder().decode(Value.self, from: data)) ?? fallback
        }

        let words: [LearningWord] = read("words", default: [])
        self.words = words.sorted { $0.frequencyRank < $1.frequencyRank }
        var entriesByForm: [String: LearningWord] = [:]
        for entry in self.words {
            for form in entry.wordForms where entriesByForm[form] == nil {
                entriesByForm[form] = entry
            }
        }
        for entry in self.words {
            entriesByForm[entry.lemma] = entry
        }
        self.entriesByForm = entriesByForm
        entriesByLevel = Dictionary(grouping: self.words, by: \.level)
        let questions: [LearningPlacementQuestion] = read("placement", default: [])
        self.questions = questions.filter(\.isValid)
        themes = read("themes", default: [])
        patternBanks = read("patterns", default: [])
        synonyms = read("synonyms", default: [:])
        blacklist = Set(read("blacklist", default: [String]()))
        contractions = read("contractions", default: [:])
        properNouns = Set(read("proper_nouns", default: [String]()).map { $0.lowercased() })
        let templates: [LearningStory] = read("template_stories", default: [])
        stories = templates.filter { story in
            let body = story.paragraphs.joined(separator: " ")
            return (3...6).contains(story.paragraphs.count)
                && !story.title.isEmpty && !story.newWords.isEmpty
                && story.newWords.allSatisfy { entriesByForm[$0]?.level == story.level }
                && story.quiz.count == LearningQuizType.allCases.count
                && Set(story.quiz.map(\.type)) == Set(LearningQuizType.allCases)
                && story.quiz.allSatisfy { item in
                    item.options.count == 4 && Set(item.options).count == 4
                        && item.options.indices.contains(item.correctIndex)
                        && (item.type == .wordMeaning || !item.evidenceSentence.isEmpty)
                        && (item.evidenceSentence.isEmpty || body.contains(item.evidenceSentence))
                        && (item.type != .wordMeaning || (item.word.map { word in
                            story.newWords.contains(word) && item.options[item.correctIndex] == entriesByForm[word]?.zh
                        } ?? false))
                }
        }
    }

    func words(for level: LearningLevel) -> [LearningWord] { entriesByLevel[level] ?? [] }

    func word(for text: String) -> LearningWord? {
        let lookup = text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        return entriesByForm[lookup]
    }

    func patterns(through level: LearningLevel) -> [String] {
        patternBanks.filter { $0.level <= level }.sorted { $0.level < $1.level }.flatMap(\.patterns)
    }

    private struct PatternBank: Decodable, Sendable {
        let level: LearningLevel
        let patterns: [String]
    }
}

struct LearningPlacementEngine {
    static let maxAnswers = 16

    private let questions: [LearningLevel: [LearningPlacementQuestion]]
    private var cursors: [LearningLevel: Int] = [:]
    private var level: LearningLevel
    private(set) var answers: [(level: LearningLevel, correct: Bool)] = []
    private(set) var result: LearningLevel?

    init(questions: [LearningPlacementQuestion] = LearningCatalog.shared.questions) {
        self.questions = Dictionary(grouping: questions.filter(\.isValid), by: \.level)
        level = .two
        if currentQuestion == nil { result = .one }
    }

    var currentQuestion: LearningPlacementQuestion? {
        guard result == nil, let bank = questions[level], !bank.isEmpty else { return nil }
        let cursor = cursors[level, default: 0]
        return bank.indices.contains(cursor) ? bank[cursor] : nil
    }

    mutating func answer(_ option: Int) {
        guard let question = currentQuestion, question.options.indices.contains(option) else { return }
        let correct = question.options[option].isCorrect
        answers.append((level, correct))
        cursors[level, default: 0] += 1
        let streak = answers.suffix(3)
        if answers.count >= Self.maxAnswers || (streak.count == 3 && streak.allSatisfy {
            $0.level == level && $0.correct == correct
        }) {
            finish()
            return
        }

        // Raise or lower the level with each answer. At either boundary, use another
        // question from that level so three consistent answers can confirm the result.
        let target = min(max(level.rawValue + (correct ? 1 : -1), LearningLevel.one.rawValue), LearningLevel.six.rawValue)
        if let next = LearningLevel(rawValue: target), hasQuestion(at: next) {
            level = next
        } else if !hasQuestion(at: level) {
            finish()
        }
    }

    private func hasQuestion(at level: LearningLevel) -> Bool {
        (questions[level]?.count ?? 0) > cursors[level, default: 0]
    }

    private mutating func finish() {
        result = LearningLevel.allCases.reversed().first { level in
            let levelAnswers = answers.filter { $0.level == level }
            let correct = levelAnswers.filter(\.correct).count
            return !levelAnswers.isEmpty && correct * 10 >= levelAnswers.count * 7
        } ?? .one
    }
}

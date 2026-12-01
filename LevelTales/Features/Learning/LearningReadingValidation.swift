import Foundation

enum LearningReadingText {
    private static let wordPattern = try! NSRegularExpression(pattern: #"[A-Za-z]+(?:['’][A-Za-z]+)*|[0-9]+"#)
    private static let sentencePattern = try! NSRegularExpression(pattern: #".+?[.!?]+["”’']*(?=\s|$)"#)

    static func wordRanges(in text: String) -> [Range<String.Index>] {
        wordPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text)
        }
    }

    static func words(in text: String) -> [String] {
        wordRanges(in: text).map { String(text[$0]) }
    }

    static func sentences(in paragraph: String) -> [String] {
        let text = paragraph.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let sentences = sentencePattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { text[$0].trimmingCharacters(in: .whitespaces) }
        }
        guard sentences.joined(separator: " ") == text else { return [] }
        return sentences
    }

    static func pages(in paragraphs: [String]) -> [[String]] {
        let sentences = paragraphs.flatMap { Self.sentences(in: $0) }
        var pages: [[String]] = []
        var start = 0
        while start < sentences.count {
            let remaining = sentences.count - start
            let size = remaining == 5 ? 3 : min(4, remaining)
            pages.append(Array(sentences[start..<start + size]))
            start += size
        }
        return pages
    }

    static func canonical(_ word: String) -> String {
        word.precomposedStringWithCompatibilityMapping.lowercased().replacingOccurrences(of: "’", with: "'")
    }
}

struct LearningReadingValidator {
    struct Verdict {
        let unsafe: Bool
        let violations: Set<String>
        let violationRate: Double
        let missingNewWords: Set<String>

        var passed: Bool { !unsafe && violationRate <= 0.02 && missingNewWords.isEmpty }
    }

    let catalog: LearningCatalog
    private let properNames: Set<String>
    private let blacklist: [String]

    init(catalog: LearningCatalog) {
        self.catalog = catalog
        properNames = Set(catalog.properNouns.map(LearningReadingText.canonical))
        blacklist = catalog.blacklist.map {
            Self.phrase(LearningReadingText.words(in: LearningReadingText.canonical($0)))
        }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    func lemma(for spelling: String) -> String {
        let key = LearningReadingText.canonical(spelling)
        if let word = catalog.word(for: key) { return word.lemma }
        if key.hasSuffix("'s"), catalog.contractions[key] == nil {
            let root = String(key.dropLast(2))
            return catalog.word(for: root)?.lemma ?? root
        }
        return key
    }

    func validate(_ text: String, level: LearningLevel, expectedWords: [String]) -> Verdict {
        let tokens = normalizedTokens(in: text)
        let expected = Set(expectedWords.map(lemma(for:)))
        let allowed = allowedWords(level: level, expectedWords: expected)
        let violations = tokens.filter { !allowed.contains($0) }
        let counts = Dictionary(tokens.map { ($0, 1) }, uniquingKeysWith: +)
        return Verdict(
            unsafe: !isSafe(text),
            violations: Set(violations),
            violationRate: tokens.isEmpty ? 1 : Double(violations.count) / Double(tokens.count),
            missingNewWords: Set(expected.filter { counts[$0, default: 0] < 2 })
        )
    }

    func isSafe(_ text: String) -> Bool {
        guard !blacklist.isEmpty else { return false }
        let raw = Self.phrase(LearningReadingText.words(in: LearningReadingText.canonical(text)))
        let normalized = Self.phrase(normalizedTokens(in: text))
        return !blacklist.contains { raw.contains($0) || normalized.contains($0) }
    }

    func validatedModelDraft(
        title: String,
        paragraphs: [String],
        statedWords: [String],
        level: LearningLevel,
        expectedWords: [String]
    ) -> (title: String, paragraphs: [String])? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let paragraphs = paragraphs.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let expected = Set(expectedWords.map(lemma(for:)))
        let allowed = allowedWords(level: level, expectedWords: expected)
        let patterns = catalog.patterns(through: level).flatMap(Self.sentencePatterns).compactMap {
            try? NSRegularExpression(pattern: $0, options: .caseInsensitive)
        }
        guard Set(statedWords.map(lemma(for:))) == expected,
              isSafe(title),
              title.range(of: #"^[A-Za-z0-9][A-Za-z0-9 '’\-]*$"#, options: .regularExpression) != nil,
              (1...5).contains(LearningReadingText.words(in: title).count),
              normalizedTokens(in: title).allSatisfy(allowed.contains),
              !patterns.isEmpty else { return nil }

        func shapeMatches(_ paragraphs: [String]) -> Bool {
            hasValidShape(paragraphs, level: level) && paragraphs.allSatisfy {
                LearningReadingText.sentences(in: $0).allSatisfy { sentence in
                    let range = NSRange(sentence.startIndex..., in: sentence)
                    return patterns.contains { $0.firstMatch(in: sentence, range: range) != nil }
                }
            }
        }

        let verdict = validate(paragraphs.joined(separator: " "), level: level, expectedWords: expectedWords)
        guard !verdict.unsafe else { return nil }
        if verdict.passed, shapeMatches(paragraphs) { return (title, paragraphs) }

        guard !verdict.violations.isEmpty,
              verdict.violations.allSatisfy({ word in
                  guard let replacement = catalog.synonyms[word] else { return false }
                  let words = normalizedTokens(in: replacement)
                  return !words.isEmpty && words.allSatisfy(allowed.contains)
              }) else { return nil }

        let fixed = paragraphs.map { replaceViolations(in: $0, violations: verdict.violations) }
        guard shapeMatches(fixed),
              validate(fixed.joined(separator: " "), level: level, expectedWords: expectedWords).passed else { return nil }
        return (title, fixed)
    }

    func validateTemplate(_ story: LearningStory) -> Bool {
        let titleAndQuiz = [story.title] + story.quiz.flatMap {
            [$0.question, $0.evidenceSentence] + $0.options
        }
        return hasValidShape(story.paragraphs, level: story.level)
            && story.newWords.allSatisfy { catalog.word(for: $0).map { $0.level <= story.level } == true }
            && validate(story.paragraphs.joined(separator: " "), level: story.level, expectedWords: story.newWords).passed
            && titleAndQuiz.allSatisfy(isSafe)
    }

    private func hasValidShape(_ paragraphs: [String], level: LearningLevel) -> Bool {
        guard (3...6).contains(paragraphs.count) else { return false }
        let sentences = paragraphs.map(LearningReadingText.sentences(in:))
        guard sentences.allSatisfy({ !$0.isEmpty }),
              paragraphs.allSatisfy({
                  $0.range(of: #"^[A-Za-z0-9 .,!?'’"“”:;\-]+$"#, options: .regularExpression) != nil
              }) else { return false }
        let counts = sentences.joined().map { LearningReadingText.words(in: $0).count }
        return level.storyWordRange.contains(counts.reduce(0, +)) &&
            counts.allSatisfy { (1...level.maxSentenceWords).contains($0) }
    }

    private func allowedWords(level: LearningLevel, expectedWords: Set<String>) -> Set<String> {
        Set(catalog.words.filter { $0.level <= level }.map(\.lemma))
            .union(expectedWords)
            .union(properNames)
            .union(Self.numbers)
    }

    private func normalizedTokens(in text: String) -> [String] {
        LearningReadingText.words(in: LearningReadingText.canonical(text)).flatMap { spelling in
            if let expansion = catalog.contractions[spelling] {
                return LearningReadingText.words(in: expansion).map(lemma(for:))
            }
            return [lemma(for: spelling)]
        }
    }

    private func replaceViolations(in text: String, violations: Set<String>) -> String {
        var result = ""
        var previousEnd = text.startIndex
        for range in LearningReadingText.wordRanges(in: text) {
            let spelling = String(text[range])
            let key = lemma(for: spelling)
            result += text[previousEnd..<range.lowerBound]
            if violations.contains(key), let replacement = catalog.synonyms[key] {
                if spelling == spelling.uppercased() {
                    result += replacement.uppercased()
                } else if spelling.first?.isUppercase == true {
                    result += replacement.prefix(1).uppercased() + replacement.dropFirst()
                } else {
                    result += replacement
                }
            } else {
                result += spelling
            }
            previousEnd = range.upperBound
        }
        return result + text[previousEnd...]
    }

    private static func phrase(_ tokens: [String]) -> String {
        " " + tokens.joined(separator: " ") + " "
    }

    private static func sentencePatterns(_ input: String) -> [String] {
        // Seed entries can illustrate two consecutive sentences or alternate pronouns.
        let clean = input.replacingOccurrences(of: "He/She", with: "__PRONOUN__")
            .replacingOccurrences(of: " .", with: ".")
            .replacingOccurrences(of: "’", with: "'")
        return LearningReadingText.sentences(in: clean).map { pattern in
            "^" + NSRegularExpression.escapedPattern(for: pattern)
                .replacingOccurrences(of: "__PRONOUN__", with: "(?:He|She)")
                .replacingOccurrences(of: "___", with: #"[A-Za-z0-9][A-Za-z0-9 '’\-]*"#)
                .replacingOccurrences(of: "'", with: "['’]")
                .replacingOccurrences(of: "\"", with: "[\"“”]")
                + "$"
        }
    }

    private static let numbers = Set((0...100).map(String.init)).union(
        """
        zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen
        fifteen sixteen seventeen eighteen nineteen twenty thirty forty fifty sixty seventy eighty ninety hundred
        """.split(whereSeparator: \.isWhitespace).map(String.init)
    )
}

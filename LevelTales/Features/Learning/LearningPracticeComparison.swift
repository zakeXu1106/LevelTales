import Foundation

enum LearningSpeechComparison: Equatable {
    struct Flag: Equatable {
        let wordIndex: Int
        let word: String
    }

    case encouragementOnly
    case flagged([Flag])

    static func compare(
        target: String,
        transcript: String,
        averageConfidence: Double?,
        contractions: [String: String]
    ) -> Self {
        guard let averageConfidence, averageConfidence.isFinite, averageConfidence >= 0.55 else {
            return .encouragementOnly
        }

        let displayWords = LearningReadingText.words(in: target)
        let spokenWords = LearningReadingText.words(in: transcript)
        let targetWords = displayWords.enumerated().flatMap { index, word in
            normalize(word, contractions: contractions).map { (index: index, word: $0) }
        }
        let recognizedWords = spokenWords.flatMap { normalize($0, contractions: contractions) }

        var lengths = Array(
            repeating: Array(repeating: 0, count: recognizedWords.count + 1),
            count: targetWords.count + 1
        )
        for i in targetWords.indices.reversed() {
            for j in recognizedWords.indices.reversed() {
                if targetWords[i].word == recognizedWords[j] {
                    lengths[i][j] = lengths[i + 1][j + 1] + 1
                } else {
                    lengths[i][j] = max(lengths[i + 1][j], lengths[i][j + 1])
                }
            }
        }

        var aligned = Set<Int>()
        var i = 0
        var j = 0
        while i < targetWords.count && j < recognizedWords.count {
            if targetWords[i].word == recognizedWords[j] {
                aligned.insert(i)
                i += 1
                j += 1
            } else if lengths[i][j + 1] >= lengths[i + 1][j] {
                j += 1
            } else {
                i += 1
            }
        }

        var flaggedIndices = Set<Int>()
        var flags: [Flag] = []
        for (index, targetWord) in targetWords.enumerated() where !aligned.contains(index) {
            if flaggedIndices.insert(targetWord.index).inserted {
                flags.append(Flag(wordIndex: targetWord.index, word: displayWords[targetWord.index]))
            }
            if flags.count == 3 { break }
        }
        return .flagged(flags)
    }

    private static func normalize(_ word: String, contractions: [String: String]) -> [String] {
        let form = LearningReadingText.canonical(word)
        return (contractions[form] ?? form)
            .replacingOccurrences(of: "'", with: "")
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
    }
}

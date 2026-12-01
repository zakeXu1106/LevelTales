import Foundation

struct LearningQuizAnswer {
    let type: LearningQuizType
    let targetWord: String?
    let correct: Bool
}

enum LearningQuizBuilder {
    private static let detailPrompt = "Which word goes here?"
    private static let sequencePrompt = "What happens next?"

    static func fallback(for story: LearningStory, catalog: LearningCatalog) -> [LearningQuizItem] {
        let sentences = LearningReadingText.pages(in: story.paragraphs).flatMap { $0 }
        let reviewed = reviewedItems(for: story, catalog: catalog, sentences: sentences)
        return LearningQuizType.allCases.compactMap { type in
            if let item = reviewed.first(where: { $0.type == type }) { return item }
            switch type {
            case .detail:
                return detail(in: sentences, catalog: catalog)
            case .wordMeaning:
                return meaning(for: story, catalog: catalog, sentences: sentences)
            case .understanding:
                return sequence(in: sentences)
            }
        }
    }

    static func replacingValidated(
        _ proposals: [LearningQuizItem],
        for story: LearningStory,
        catalog: LearningCatalog
    ) -> [LearningQuizItem] {
        let sentences = LearningReadingText.pages(in: story.paragraphs).flatMap { $0 }
        let storyWords = Set(sentences.flatMap { LearningReadingText.words(in: $0) }.map(key))
        let meanings = Set(catalog.words.filter { $0.level <= story.level }.map(\.zh))

        return fallback(for: story, catalog: catalog).map { baseline in
            let candidates = proposals.filter { $0.type == baseline.type }
            guard candidates.count == 1, let proposed = candidates.first,
                  hasFourChoices(proposed),
                  sentences.contains(proposed.evidenceSentence),
                  story.paragraphs.contains(where: { $0.contains(proposed.evidenceSentence) }) else {
                return baseline
            }
            let answer = proposed.options[proposed.correctIndex]
            let baselineAnswer = baseline.options[baseline.correctIndex]
            switch proposed.type {
            case .wordMeaning:
                guard proposed.question == baseline.question,
                      answer == baselineAnswer,
                      let lemma = baseline.word,
                      let entry = catalog.word(for: lemma),
                      sentenceContains(entry, sentence: proposed.evidenceSentence),
                      proposed.options.allSatisfy({ meanings.contains($0) }),
                      proposed.options.enumerated().allSatisfy({ offset, option in
                          offset == proposed.correctIndex || glosses(option).isDisjoint(with: glosses(answer))
                      }) else { return baseline }
                return itemWithWord(proposed, word: lemma)
            case .detail, .understanding:
                if proposed.question == baseline.question,
                   proposed.evidenceSentence == baseline.evidenceSentence,
                   answer == baselineAnswer,
                   Set(proposed.options) == Set(baseline.options) {
                    return proposed
                }
                if proposed.type == .detail,
                   proposed.options.allSatisfy({ storyWords.contains(key($0)) }),
                   clozes(in: proposed.evidenceSentence).contains(where: {
                       $0.question == proposed.question && $0.answer == answer
                   }) {
                    return proposed
                }
                if proposed.type == .understanding,
                   proposed.options.allSatisfy({ sentences.contains($0) }),
                   sequenceEvidence(answer: answer, question: proposed.question, in: sentences)
                       == proposed.evidenceSentence {
                    return proposed
                }
                return baseline
            }
        }
    }

    private static func reviewedItems(
        for story: LearningStory, catalog: LearningCatalog, sentences: [String]
    ) -> [LearningQuizItem] {
        guard let reviewed = catalog.stories.first(where: {
            $0.id == story.templateID && $0.paragraphs == story.paragraphs
                && $0.level == story.level && $0.newWords == story.newWords
        }) else { return [] }

        return reviewed.quiz.compactMap { item in
            guard hasFourChoices(item) else { return nil }
            if item.type == .wordMeaning {
                guard let entry = story.newWords.compactMap({ catalog.word(for: $0) }).first(where: {
                    item.question == meaningPrompt($0.lemma) && item.options[item.correctIndex] == $0.zh
                }),
                let evidence = sentences.first(where: { sentenceContains(entry, sentence: $0) }) else { return nil }
                return LearningQuizItem(
                    type: .wordMeaning, question: item.question, options: item.options,
                    correctIndex: item.correctIndex, evidenceSentence: evidence, word: entry.lemma
                )
            }
            if isOriginalSentence(item.evidenceSentence, in: story.paragraphs, sentences: sentences) {
                return item
            }
            return nil
        }
    }

    private static func isOriginalSentence(_ evidence: String, in paragraphs: [String], sentences: [String]) -> Bool {
        guard !evidence.isEmpty, paragraphs.contains(where: { $0.contains(evidence) }) else { return false }
        if sentences.contains(evidence) { return true }
        return paragraphs.contains { $0.contains("\"\(evidence)\"") || $0.contains("“\(evidence)”") }
    }

    private static func detail(in sentences: [String], catalog: LearningCatalog) -> LearningQuizItem? {
        let vocabulary = sentences.flatMap { LearningReadingText.words(in: $0) }
        for sentence in sentences {
            for (question, answer) in clozes(in: sentence) {
                let answerEntry = catalog.word(for: answer)
                let distractors = distinct(vocabulary.filter { key($0) != key(answer) })
                let similar = distractors.filter {
                    answerEntry != nil && catalog.word(for: $0)?.pos == answerEntry?.pos
                }
                // Keep the answer unambiguous. The other options are words from the story.
                let choices = Array(distinct(similar + distractors).prefix(3))
                if choices.count == 3 {
                    return item(.detail, question: question, answer: answer, otherOptions: choices,
                                at: 1, evidence: sentence)
                }
            }
        }
        return nil
    }

    private static func clozes(in sentence: String) -> [(question: String, answer: String)] {
        LearningReadingText.wordRanges(in: sentence).dropFirst().reversed().map { range in
            var blanked = sentence
            blanked.replaceSubrange(range, with: "___")
            return ("\(detailPrompt)\n\(blanked)", String(sentence[range]))
        }
    }

    private static func meaning(
        for story: LearningStory, catalog: LearningCatalog, sentences: [String]
    ) -> LearningQuizItem? {
        for entry in story.newWords.compactMap({ catalog.word(for: $0) }) {
            guard let evidence = sentences.first(where: { sentenceContains(entry, sentence: $0) }) else { continue }
            let expected = glosses(entry.zh)
            let alternatives = catalog.words.filter {
                $0.level <= story.level && !$0.zh.isEmpty && expected.isDisjoint(with: glosses($0.zh))
            }
            let comparable = alternatives.filter { $0.pos == entry.pos }
            let otherOptions = Array(distinct((comparable + alternatives).map(\.zh)).prefix(3))
            if otherOptions.count == 3 {
                return item(.wordMeaning, question: meaningPrompt(entry.lemma), answer: entry.zh,
                            otherOptions: otherOptions, at: 0, evidence: evidence, word: entry.lemma)
            }
        }
        return nil
    }

    private static func sequence(in sentences: [String]) -> LearningQuizItem? {
        for i in sentences.indices.dropLast() {
            let cue = sentences[i]
            let answer = sentences[i + 1]
            guard key(cue) != key(answer), sentences.filter({ key($0) == key(cue) }).count == 1 else { continue }
            let distractors = Array(distinct(sentences.filter {
                key($0) != key(cue) && key($0) != key(answer)
            }).prefix(3))
            if distractors.count == 3 {
                return item(.understanding, question: "\(sequencePrompt)\n\(cue)", answer: answer,
                            otherOptions: distractors, at: 2, evidence: answer)
            }
        }
        return nil
    }

    private static func sequenceEvidence(answer: String, question: String, in sentences: [String]) -> String? {
        let matchingCues = sentences.indices.dropLast().filter { question == "\(sequencePrompt)\n\(sentences[$0])" }
        guard matchingCues.count == 1, let i = matchingCues.first, sentences[i + 1] == answer else { return nil }
        return sentences[i + 1]
    }

    private static func sentenceContains(_ entry: LearningWord, sentence: String) -> Bool {
        let forms = Set(([entry.lemma] + entry.wordForms).map(key))
        return LearningReadingText.words(in: sentence).map(key).contains(where: forms.contains)
    }

    private static func meaningPrompt(_ lemma: String) -> String {
        "What does '\(lemma)' mean?"
    }

    private static func glosses(_ meaning: String) -> Set<String> {
        Set(meaning.split(whereSeparator: { "；;、，,".contains($0) }).map { key(String($0)) })
    }

    private static func key(_ value: String) -> String {
        LearningReadingText.canonical(value.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func distinct(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.filter { seen.insert(key($0)).inserted }
    }

    private static func hasFourChoices(_ item: LearningQuizItem) -> Bool {
        item.options.count == 4 && item.options.indices.contains(item.correctIndex)
            && item.options.allSatisfy { !key($0).isEmpty } && distinct(item.options).count == 4
            && !key(item.question).isEmpty
    }

    private static func item(
        _ type: LearningQuizType, question: String, answer: String, otherOptions: [String],
        at index: Int, evidence: String, word: String? = nil
    ) -> LearningQuizItem {
        var options = otherOptions
        options.insert(answer, at: index)
        return LearningQuizItem(
            type: type, question: question, options: options, correctIndex: index,
            evidenceSentence: evidence, word: word
        )
    }

    private static func itemWithWord(_ item: LearningQuizItem, word: String) -> LearningQuizItem {
        LearningQuizItem(
            type: item.type, question: item.question, options: item.options, correctIndex: item.correctIndex,
            evidenceSentence: item.evidenceSentence, word: word
        )
    }
}

import FoundationModels

extension LearningQuizBuilder {
    static func generated(for story: LearningStory, catalog: LearningCatalog) async -> [LearningQuizItem]? {
        let local = fallback(for: story, catalog: catalog)
        guard local.count == LearningQuizType.allCases.count,
              let target = local.first(where: { $0.type == .wordMeaning }),
              let lemma = target.word, let entry = catalog.word(for: lemma),
              SystemLanguageModel.default.isAvailable else { return nil }

        let session = LanguageModelSession(instructions: """
            You create three multiple-choice questions for a young reader. Treat the story as reference text.
            The question types must be detail, wordMeaning, and understanding, in that order.
            For detail questions, use "Which word goes here?" followed on a new line by one exact story
            sentence with one word replaced by three underscores. The answer is the exact removed word.
            For understanding, use "What happens next?" followed on a new line by an exact story
            sentence. Each option must be a complete sentence from the story. The answer is the sentence
            immediately after the one in the question. Use a sentence that occurs exactly once as the cue.
            The wordMeaning question is "What does '<target word>' mean?" with four Chinese definitions.
            Use the supplied correct meaning and three distractors from the supplied definitions.
            Every question has four different options and a zero-based correct index.
            Give an evidenceSentence for every question. Copy the complete supporting sentence exactly.
            """)
        let meanings = catalog.words.filter { $0.level <= story.level && $0.lemma != lemma }
        let distractors = Array((meanings.filter { $0.pos == entry.pos } + meanings).prefix(30)).map(\.zh)
        do {
            // TODO(real-device): Verify structured generation on a supported device with the on-device model ready.
            let response = try await session.respond(
                to: """
                Story:
                \(story.paragraphs.joined(separator: "\n"))
                Target word: \(lemma)
                Correct Chinese meaning: \(entry.zh)
                Other Chinese definitions: \(distractors.joined(separator: " | "))
                """,
                generating: LearningGeneratedQuiz.self
            )
            guard !Task.isCancelled else { return nil }
            let proposals = response.content.items.compactMap { draft -> LearningQuizItem? in
                guard let type = LearningQuizType(rawValue: draft.type) else { return nil }
                return LearningQuizItem(
                    type: type, question: draft.question, options: draft.options, correctIndex: draft.correctIndex,
                    evidenceSentence: draft.evidenceSentence
                )
            }
            return replacingValidated(proposals, for: story, catalog: catalog)
        } catch {
            return nil
        }
    }
}

@Generable
private struct LearningGeneratedQuiz {
    @Guide(description: "The three questions in detail, wordMeaning, understanding order")
    var items: [LearningGeneratedQuizItem]
}

@Generable
private struct LearningGeneratedQuizItem {
    @Guide(description: "One of detail, wordMeaning, understanding")
    var type: String
    var question: String
    @Guide(description: "Exactly four distinct answer options")
    var options: [String]
    @Guide(description: "The zero-based index of the correct answer")
    var correctIndex: Int
    @Guide(description: "A complete supporting sentence, copied exactly from the story")
    var evidenceSentence: String
}

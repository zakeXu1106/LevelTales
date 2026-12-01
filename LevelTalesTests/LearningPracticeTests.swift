import Foundation
import XCTest
@testable import LevelTales

final class LearningPracticeTests: XCTestCase {
    func testFollowAlongAlignsMissingAndRepeatedWords() {
        let target = "The brave dog can run."
        XCTAssertEqual(
            compare(target, "The brave dog run.", confidence: 0.90),
            .flagged([.init(wordIndex: 3, word: "can")])
        )
        XCTAssertEqual(compare(target, "The the brave dog can run run.", confidence: 0.90), .flagged([]))
        XCTAssertEqual(compare("I see the dog and the dog.", "I see the dog and dog.", confidence: 0.90),
                       .flagged([.init(wordIndex: 5, word: "the")]))
    }

    func testFollowAlongConfidenceAndThreeWordLimit() {
        let target = "The brave dog can run."
        XCTAssertEqual(compare(target, "", confidence: 0.40), .encouragementOnly)
        XCTAssertEqual(compare(target, "", confidence: nil), .encouragementOnly)
        XCTAssertEqual(compare(target, "", confidence: 0.55), .flagged([
            .init(wordIndex: 0, word: "The"),
            .init(wordIndex: 1, word: "brave"),
            .init(wordIndex: 2, word: "dog")
        ]))
    }

    func testContractionsAlignToTheOriginalWordPosition() {
        XCTAssertEqual(compare("I can’t run.", "I can not run", confidence: 0.90), .flagged([]))
        XCTAssertEqual(compare("I can’t run.", "I run", confidence: 0.90),
                       .flagged([.init(wordIndex: 1, word: "can’t")]))
    }

    func testQuizReplacesAnUnverifiableProposedAnswer() throws {
        let catalog = makeCatalog()
        let story = modelStory()
        let fallback = LearningQuizBuilder.fallback(for: story, catalog: catalog)
        XCTAssertEqual(fallback.map(\.type), [.detail, .wordMeaning, .understanding])
        let detail = try XCTUnwrap(fallback.first)
        let wrongIndex = (detail.correctIndex + 1) % detail.options.count
        let invalid = LearningQuizItem(type: .detail, question: detail.question, options: detail.options,
                                      correctIndex: wrongIndex, evidenceSentence: detail.evidenceSentence)
        XCTAssertEqual(LearningQuizBuilder.replacingValidated([invalid], for: story, catalog: catalog), fallback)

        let wrongEvidence = LearningQuizItem(type: .detail, question: detail.question, options: detail.options,
                                            correctIndex: detail.correctIndex, evidenceSentence: "I like apples.")
        XCTAssertEqual(LearningQuizBuilder.replacingValidated([wrongEvidence], for: story, catalog: catalog), fallback)

        let reordered = Array(detail.options.reversed())
        let valid = LearningQuizItem(type: .detail, question: detail.question, options: reordered,
                                    correctIndex: reordered.count - 1 - detail.correctIndex,
                                    evidenceSentence: detail.evidenceSentence)
        XCTAssertEqual(LearningQuizBuilder.replacingValidated([valid], for: story, catalog: catalog).first, valid)
    }

    func testQuizUsesTheStoryGlossAndAnExactEvidenceSentence() throws {
        let quiz = LearningQuizBuilder.fallback(for: modelStory(), catalog: makeCatalog())
        let question = try XCTUnwrap(quiz.first(where: { $0.type == .wordMeaning }))
        XCTAssertEqual(question.word, "dog")
        XCTAssertEqual(question.options[question.correctIndex], "狗")
        XCTAssertEqual(question.evidenceSentence, "I have a dog.")
    }

    private func compare(_ target: String, _ heard: String, confidence: Double?) -> LearningSpeechComparison {
        LearningSpeechComparison.compare(target: target, transcript: heard, averageConfidence: confidence,
                                         contractions: ["can't": "can not"])
    }

    private func modelStory() -> LearningStory {
        LearningStory(
            id: "dog", level: .one, theme: "animals", title: "My Dog",
            paragraphs: ["I have a dog. I see a bird. The dog can run.", "I wave at the bird. The bird flies."],
            newWords: ["dog"], quiz: [], source: .model
        )
    }

    private func makeCatalog() -> LearningCatalog {
        let words = """
            [
              {"lemma":"dog","wordForms":["dog","dogs"],"pos":"noun","phonetic":"","zh":"狗","level":1,"isSightWord":false,"frequencyRank":1},
              {"lemma":"bird","wordForms":["bird"],"pos":"noun","phonetic":"","zh":"鸟","level":1,"isSightWord":false,"frequencyRank":2},
              {"lemma":"fish","wordForms":["fish"],"pos":"noun","phonetic":"","zh":"鱼","level":1,"isSightWord":false,"frequencyRank":3},
              {"lemma":"cat","wordForms":["cat"],"pos":"noun","phonetic":"","zh":"猫","level":1,"isSightWord":false,"frequencyRank":4}
            ]
            """
        return LearningCatalog { name in name == "words" ? Data(words.utf8) : nil }
    }
}

import XCTest
@testable import LevelTales

final class LearningCatalogTests: XCTestCase {
    private let catalog = LearningCatalog.shared

    func testPlacementQuestionPoolAndExtremeResults() {
        for level in LearningLevel.allCases {
            let pool = catalog.questions.filter { $0.level == level }
            XCTAssertGreaterThanOrEqual(pool.count, 20, level.label)
            XCTAssertEqual(Set(pool.map(\.id)).count, pool.count)
        }
        for correct in [true, false] {
            var engine = LearningPlacementEngine(questions: catalog.questions)
            for _ in 0..<16 {
                guard engine.result == nil, let question = engine.currentQuestion,
                      let answer = question.options.firstIndex(where: { $0.isCorrect == correct }) else { break }
                engine.answer(answer)
            }
            XCTAssertEqual(engine.result, correct ? .six : .one)
            XCTAssertEqual(engine.answers.suffix(3).filter { $0.correct == correct }.count, 3)
        }
    }

    func testEveryLevelHasReachableSafeOfflineStoriesAndThreeGroundedQuestions() {
        let validator = LearningReadingValidator(catalog: catalog)
        XCTAssertFalse(catalog.blacklist.isEmpty)
        XCTAssertEqual(catalog.themes.count, 12)
        XCTAssertEqual(catalog.words(for: .one).count, 150)
        XCTAssertEqual(catalog.word(for: "dogs")?.lemma, "dog")
        for level in LearningLevel.allCases {
            let stories = catalog.stories.filter { $0.level == level && validator.validateTemplate($0) }
            XCTAssertGreaterThanOrEqual(stories.count, level <= .three ? 10 : 5, level.label)
            for story in stories {
                let items = LearningQuizBuilder.fallback(for: story, catalog: catalog)
                XCTAssertEqual(Set(items.map(\.type)), Set(LearningQuizType.allCases), story.id)
                let body = story.paragraphs.joined(separator: " ")
                for item in items {
                    XCTAssertTrue(item.options.indices.contains(item.correctIndex), story.id)
                    XCTAssertFalse(item.evidenceSentence.isEmpty, story.id)
                    XCTAssertTrue(body.contains(item.evidenceSentence), story.id)
                }
            }
        }
    }
}

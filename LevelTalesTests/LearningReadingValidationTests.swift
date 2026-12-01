import Foundation
import XCTest
@testable import LevelTales

final class LearningReadingValidationTests: XCTestCase {
    private let validator = LearningReadingValidator(catalog: .shared)

    func testA1CountsRepeatedNewWordOutsideLevelAndNormalizesForms() {
        let result = validator.validate(
            "I HAVE a dog. The dog is BRAVE. The brave dog can run!",
            level: .one, expectedWords: ["brave"]
        )
        XCTAssertTrue(result.passed)
        XCTAssertEqual(result.violationRate, 0)
        XCTAssertEqual(validator.lemma(for: "dogs"), "dog")
    }

    func testA1ExpandsCurlyApostropheContractions() {
        let result = validator.validate("I’m happy. We’re happy.", level: .one, expectedWords: ["happy"])
        XCTAssertTrue(result.passed)
        XCTAssertEqual(result.violationRate, 0)
    }

    func testA1RejectsMissingSecondUseAndEmptyText() {
        let result = validator.validate(
            "I have a dog. The dog is brave. The dog can run.",
            level: .one, expectedWords: ["brave"]
        )
        XCTAssertFalse(result.passed)
        XCTAssertEqual(result.missingNewWords, ["brave"])
        XCTAssertFalse(validator.validate("", level: .one, expectedWords: []).passed)
    }

    func testA1ReplacesUnapprovedWordsAndRevalidatesFullStory() throws {
        let draft = [
            "I have a dog. I see my dog. The dog is enormous. I love my dog.",
            "I have a ball. I see a ball. I like the ball. I love the ball.",
            "I see a dog. I have a dog. I like my dog. I love my dog."
        ]
        let result = try XCTUnwrap(validator.validatedModelDraft(
            title: "My Big Dog", paragraphs: draft, statedWords: ["dog", "ball"],
            level: .one, expectedWords: ["dog", "ball"]
        ))
        XCTAssertTrue(result.paragraphs[0].contains("The dog is big."))
        XCTAssertFalse(result.paragraphs.joined().contains("enormous"))
    }

    func testA1RejectsBlacklistedRawAndNormalizedTerms() {
        XCTAssertTrue(validator.validate("I see a GUN.", level: .one, expectedWords: []).unsafe)
        XCTAssertTrue(validator.validate("I see a gun’s end.", level: .one, expectedWords: []).unsafe)
        XCTAssertTrue(validator.validate("I say shut, up.", level: .one, expectedWords: []).unsafe)
    }

    func testPaginationPreservesSentencesAndAvoidsOrphanLastSentence() {
        let pages = LearningReadingText.pages(in: [
            "I see a cat. I see a dog. I see a duck.",
            "I see a cow. I see a pig."
        ])
        XCTAssertEqual(pages.map(\.count), [3, 2])
        XCTAssertEqual(pages[1], ["I see a cow.", "I see a pig."])
        XCTAssertEqual(LearningReadingText.sentences(in: "I see a cat. unclosed"), [])
    }
}

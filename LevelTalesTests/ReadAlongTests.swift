import Foundation
import XCTest
@testable import LevelTales

final class ReadAlongTests: XCTestCase {
    func testMixedLanguageSentenceOffsetsUsePlaybackSeconds() {
        XCTAssertEqual(ReadAlongTimeline.sentences("小兔跑了。 Good night! 回家"), ["小兔跑了。", "Good night!", "回家"])
        XCTAssertEqual(ReadAlongTimeline.sentence(at: 1.25, starts: [0, 1.25, 2]), 1)
        XCTAssertEqual(ReadAlongTimeline.sentence(at: 9, starts: [0, 1.25, 2]), 2)
        XCTAssertNil(ReadAlongTimeline.sentence(at: .nan, starts: [0, 2]))
        XCTAssertNil(ReadAlongTimeline.sentence(at: 2, starts: [0, 2, 1]))
    }

    func testPlaybackQueueAdvancesInOrderAndStopsAtEnd() {
        let first = UUID()
        let second = UUID()
        var queue = ReadAlongQueue()
        queue.add(first)
        queue.add(first)
        queue.add(second)
        XCTAssertEqual(queue.next(), first)
        XCTAssertEqual(queue.next(), second)
        XCTAssertNil(queue.next())
    }

    func testAudioKeyInvalidatesOnContentOrVoiceChange() {
        let book = UUID()
        let version = UUID()
        let key = ReadAlongAudioKey(book: book, revision: version, voice: "device-v1")
        XCTAssertNotEqual(key, ReadAlongAudioKey(book: book, revision: version, voice: "device-v2"))
        XCTAssertNotEqual(key, ReadAlongAudioKey(book: book, revision: UUID(), voice: "device-v1"))
        XCTAssertNotEqual(key, ReadAlongAudioKey(book: UUID(), revision: version, voice: "device-v1"))
    }
}

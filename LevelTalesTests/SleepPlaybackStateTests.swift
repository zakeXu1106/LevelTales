import XCTest
@testable import LevelTales

final class SleepPlaybackStateTests: XCTestCase {
    func testTransportNeverSilentlyReplacesFamilyNarration() {
        typealias Action = ReadAlongTransportAction
        XCTAssertEqual(Action.resolve(active: false, preparing: false, blocked: true,
                                      retryable: true, needsDeviceConsent: true), .chooseAlternative)
        XCTAssertEqual(Action.resolve(active: false, preparing: false, blocked: false,
                                      retryable: true, needsDeviceConsent: true), .retry)
        XCTAssertEqual(Action.resolve(active: false, preparing: false, blocked: false,
                                      retryable: false, needsDeviceConsent: true), .temporary)
        XCTAssertEqual(Action.resolve(active: false, preparing: false, blocked: false,
                                      retryable: false, needsDeviceConsent: false), .play)
    }

    func testActiveAudioAlwaysKeepsCancelOrPauseAvailable() {
        for preparing in [true, false] {
            let action = ReadAlongTransportAction.resolve(active: true, preparing: preparing,
                                                          blocked: true, retryable: true, needsDeviceConsent: true)
            XCTAssertEqual(action, preparing ? .cancel : .pause)
        }
    }

    func testInterruptionBlocksPlayAndNeverResumesAutomatically() {
        var state = SleepPlaybackState()
        XCTAssertTrue(state.start())
        state.interruptionBegan()
        XCTAssertEqual(state.status, .paused)
        XCTAssertFalse(state.start())
        XCTAssertEqual(state.pageEnd(completed: 2, current: 2, pageCount: 12, advances: true), .ignore)
        state.interruptionEnded()
        XCTAssertEqual(state.status, .paused)
        XCTAssertTrue(state.start())
        state.pause() // audio route disconnected or user paused
        XCTAssertEqual(state.status, .paused)
    }

    func testNaturalAudioCompletionAdvancesEachPageAndNeverLoops() {
        var state = SleepPlaybackState()
        XCTAssertTrue(state.start())
        for page in 0..<10 {
            XCTAssertEqual(state.pageEnd(completed: page, current: page, pageCount: 11, advances: true),
                           .advance(to: page + 1))
        }
        XCTAssertEqual(state.pageEnd(completed: 9, current: 10, pageCount: 11, advances: true), .ignore)
        XCTAssertEqual(state.pageEnd(completed: 10, current: 10, pageCount: 11, advances: true), .finish)
        state.stop()
        XCTAssertEqual(state.pageEnd(completed: 0, current: 0, pageCount: 11, advances: true), .ignore)
    }

    func testSinglePageModeAndRemoteSkipBounds() {
        var state = SleepPlaybackState()
        XCTAssertTrue(state.start())
        XCTAssertEqual(state.pageEnd(completed: 2, current: 2, pageCount: 11, advances: false), .stop)
        XCTAssertNil(SleepPlaybackState.adjacentPage(-1, current: 0, pageCount: 11))
        XCTAssertNil(SleepPlaybackState.adjacentPage(1, current: 10, pageCount: 11))
        XCTAssertNil(SleepPlaybackState.adjacentPage(1, current: 0, pageCount: 0))
        XCTAssertEqual(SleepPlaybackState.adjacentPage(-1, current: 10, pageCount: 11), 9)
    }
    func testSleepFadeIsTenSecondsAndCarriesVolumeAcrossPages() {
        XCTAssertEqual(SleepPlaybackState.fadeSeconds, 10)
        XCTAssertEqual(SleepPlaybackState.fadeVolume(remaining: 14), 1)
        XCTAssertEqual(SleepPlaybackState.fadeVolume(remaining: 5), 0.5)
        XCTAssertEqual(SleepPlaybackState.fadeVolume(remaining: -1), 0)
    }

    func testFamilyNarrationRecoveryKeepsCurrentOrPendingSentence() {
        XCTAssertEqual(ReadAlongNarrationRecovery.sentenceToResume(highlighted: 3, pending: 1), 3)
        XCTAssertEqual(ReadAlongNarrationRecovery.sentenceToResume(highlighted: nil, pending: 2), 2)
        XCTAssertNil(ReadAlongNarrationRecovery.sentenceToResume(highlighted: nil, pending: nil))
    }

    func testFamilyNarrationRecoveryExplainsSamePageAndExplicitChoice() {
        for sentence in [nil, 1] as [Int?] {
            let message = ReadAlongNarrationRecovery.message(sentence: sentence)
            XCTAssertTrue(message.contains("已保留本页"))
            XCTAssertTrue(message.contains("重试"))
            XCTAssertTrue(message.contains("选择其他旁白"))
            XCTAssertTrue(message.contains("本页开头"))
        }
    }

    func testBedtimeResumePrefersLastAudioOverBookDefaultUnlessExplicitlySelected() {
        let select = ReadAlongNarrationRecovery.requestedEdition
        XCTAssertEqual(select(nil, true, "old-family", "default-family"), "old-family")
        XCTAssertEqual(select(nil, true, nil, "default-family"), "device")
        XCTAssertEqual(select("new-family", true, "old-family", nil), "new-family")
        XCTAssertEqual(select(nil, false, nil, "default-family"), "default-family")
    }
}

import XCTest
@testable import LevelTales

final class SleepPlaybackStateTests: XCTestCase {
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
}

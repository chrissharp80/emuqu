@testable import Emuqu
import XCTest

/// The finished morning status shows for a beat and clears itself, without
/// the stop that set it waiting, and never clears a status set after it.
@MainActor
final class MorningCoordinationTests: XCTestCase {
    private let complete = RRCollector.MorningProcessingStatus.complete(beats: 100, streamedBeats: 100, deviceBeats: nil, source: "streaming")

    func testTheFinishedStatusShowsAtOnceAndClearsAfterTheHold() async {
        let coordination = MorningCoordination()

        coordination.showCompleteBriefly(complete)

        XCTAssertEqual(coordination.morningStatus, complete, "the status is set before the call returns")
        await pause(beyondTheHold: coordination)
        XCTAssertNil(coordination.morningStatus)
    }

    func testAStatusSetDuringTheHoldIsNotCleared() async {
        let coordination = MorningCoordination()
        coordination.showCompleteBriefly(complete)

        coordination.morningStatus = .analyzing(beats: 50, streamedBeats: 50, deviceBeats: nil, source: "streaming")
        await pause(beyondTheHold: coordination)

        XCTAssertEqual(coordination.morningStatus, .analyzing(beats: 50, streamedBeats: 50, deviceBeats: nil, source: "streaming"))
    }

    func testASecondFinishedStatusGetsItsOwnFullHold() async {
        let coordination = MorningCoordination()
        let later = RRCollector.MorningProcessingStatus.complete(beats: 200, streamedBeats: 200, deviceBeats: nil, source: "streaming")
        coordination.showCompleteBriefly(complete)
        await pauseFor(MorningCoordination.completeStatusHoldSeconds * 0.6)

        coordination.showCompleteBriefly(later)
        await pauseFor(MorningCoordination.completeStatusHoldSeconds * 0.6)

        XCTAssertEqual(coordination.morningStatus, later, "the first night's clear must not end the second night's hold")
    }

    private func pause(beyondTheHold coordination: MorningCoordination) async {
        await pauseFor(MorningCoordination.completeStatusHoldSeconds + 0.5)
    }

    private func pauseFor(_ seconds: TimeInterval) async {
        _ = await pauseUnlessCancelled(seconds: seconds)
    }
}

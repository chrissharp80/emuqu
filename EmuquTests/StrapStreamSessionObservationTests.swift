@testable import Emuqu
import Observation
import XCTest

/// The session's beat buffer is not observed: an overnight session appends
/// tens of thousands of beats, and a view reading the buffer must not be
/// re-rendered on every one. Views read the count and the recent window.
@MainActor
final class StrapStreamSessionObservationTests: XCTestCase {
    func testBufferAppendsDoNotNotifyObservers() {
        let stream = PolarManager().stream
        stream.beginForTest()
        let rendered = expectation(description: "an append to the beat buffer re-rendered a view that read it")
        rendered.isInverted = true
        withObservationTracking {
            _ = stream.streamedRRPoints
        } onChange: {
            rendered.fulfill()
        }

        stream.ingestHeartRate([StrapHRSample(hr: 60, rrsMs: [1_000, 1_000], rrAvailable: true)], elapsedMs: 2_000)

        XCTAssertEqual(stream.streamedRRPoints.count, 2)
        wait(for: [rendered], timeout: 0.2)
    }

    func testTheBeatCountIsStillObserved() {
        let stream = PolarManager().stream
        stream.beginForTest()
        let counted = expectation(description: "the beat count is observed")
        withObservationTracking {
            _ = stream.streamedRRCount
        } onChange: {
            counted.fulfill()
        }

        stream.ingestHeartRate([StrapHRSample(hr: 60, rrsMs: [1_000], rrAvailable: true)], elapsedMs: 1_000)

        wait(for: [counted], timeout: 1)
    }
}

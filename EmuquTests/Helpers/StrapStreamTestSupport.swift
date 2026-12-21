@testable import Emuqu
import Foundation

/// Puts a `StrapStreamSession` in the state a running session would be in,
/// for a test that feeds it batches without a strap. The session's own
/// `resetStreamingState()` starts it; the arguments then stand in for a
/// session already under way.
extension StrapStreamSession {
    func beginForTest(
        startTime: Date = Date(),
        cumulativeMs: Int64 = 0,
        existingPoints: [RRPoint] = []
    ) {
        resetStreamingState()
        streamingStartTime = startTime
        streamingCumulativeMs = cumulativeMs
        _streamedRRPoints = existingPoints
        streamedRRCount = existingPoints.count
        recentRRPoints = Array(existingPoints.suffix(Self.recentRRWindowSize))
        lastUIUpdateBeatCount = existingPoints.count
    }

    /// Feeds a batch as though it arrived `elapsedMs` after the session started.
    func ingestHeartRate(_ samples: [StrapHRSample], elapsedMs: Int64) {
        let start = streamingStartTime ?? Date()
        ingestHeartRate(samples, receivedAt: start.addingTimeInterval(TimeInterval(elapsedMs) / 1000))
    }
}

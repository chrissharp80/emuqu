@testable import Emuqu
import XCTest

/// What a finished workout is called, from its α1 time or its peak heart rate.
final class SessionEffortTests: XCTestCase {
    private func effort(easy: Int, threshold: Int, veryHard: Int) -> SessionEffort? {
        SessionEffort(.init(easy: easy * 60, threshold: threshold * 60, veryHard: veryHard * 60))
    }

    /// Warm-up, recoveries and cool-down hold most of the minutes of a 5 × 4.
    func testAnIntervalSessionIsHardThoughMostOfItWasEasy() {
        XCTAssertEqual(effort(easy: 35, threshold: 10, veryHard: 10), .hard)
    }

    func testAFewHardMinutesDoNotNameALongEasyRide() {
        XCTAssertEqual(effort(easy: 170, threshold: 5, veryHard: 5), .easy)
    }

    func testATempoBlockNamesTheSession() {
        XCTAssertEqual(effort(easy: 40, threshold: 20, veryHard: 0), .threshold)
        XCTAssertEqual(effort(easy: 50, threshold: 6, veryHard: 0), .easy)
    }

    /// A short session has no minimum time to reach: its majority names it.
    func testAShortSessionIsNamedByItsMajority() {
        XCTAssertEqual(effort(easy: 1, threshold: 5, veryHard: 0), .threshold)
        XCTAssertEqual(effort(easy: 1, threshold: 0, veryHard: 3), .hard)
        XCTAssertEqual(effort(easy: 2, threshold: 1, veryHard: 2), .hard)
    }

    /// "Mostly easy" is written of every easy session with harder time in it.
    func testAnEasySessionAlwaysHasMostOfItsTimeEasy() {
        for easy in 0 ... 30 {
            for threshold in 0 ... 30 {
                for veryHard in 0 ... 30 where effort(easy: easy, threshold: threshold, veryHard: veryHard) == .easy {
                    XCTAssertGreaterThan(easy, threshold + veryHard)
                }
            }
        }
    }

    func testNoAlpha1TimeHasNoEffort() {
        XCTAssertNil(effort(easy: 0, threshold: 0, veryHard: 0))
    }

    private func heartRateEffort(_ blocks: [(bpm: Int, minutes: Int)]) -> MeasuredEffort? {
        let bpm = blocks.flatMap { Array(repeating: $0.bpm, count: $0.minutes * 12) }
        let samples = bpm.enumerated().map { WorkoutSample(offsetSec: $0.offset * 5, heartRate: $0.element) }
        return MeasuredEffort(samples: samples, userMaxHR: 200)
    }

    func testWithoutAlpha1HeartRateTimeNamesTheSession() {
        XCTAssertEqual(heartRateEffort([(140, 40), (175, 8)])?.effort, .hard)
        XCTAssertEqual(heartRateEffort([(140, 40), (155, 20)])?.effort, .threshold)
        XCTAssertEqual(heartRateEffort([(140, 40)])?.source, .heartRate)
    }

    /// One sprint in a long easy ride.
    func testAHeartRateSpikeDoesNotNameTheSession() {
        XCTAssertEqual(heartRateEffort([(120, 119), (175, 1)])?.effort, .easy)
    }

    /// A saved run's text follows the chip, whatever text it was saved with.
    @MainActor
    func testASavedWorkoutsTextNamesItAsItsChipDoes() {
        pinEnglishLanguage()
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        var session = HRVSession(startDate: start, sessionType: .workout)
        session.endDate = start.addingTimeInterval(56 * 60)
        session.workoutMetadata = WorkoutMetadata(sport: .run)
        let saved = WorkoutAnalysisSnapshot(
            secondsBelowAT1: 50 * 60, secondsBetweenAT1AT2: 6 * 60, secondsAboveAT2: 0, howYouDidNarrative: "Threshold workout"
        )
        XCTAssertEqual(saved.effort, .easy)
        let text = WorkoutAnalysisSnapshotBuilder.howYouDid(session, snapshot: saved, load: nil)
        XCTAssertTrue(text.hasPrefix("Mostly easy"), text)
    }
}

/// The rule both workout-built caches recompute by.
final class ArchivedWorkoutChangesTests: XCTestCase {
    func testOnlyADifferentWorkoutSetIsAChange() {
        var changes = ArchivedWorkoutChanges(reflected: "a")
        XCTAssertFalse(changes.noteChange(to: "a"))
        XCTAssertTrue(changes.noteChange(to: "b"))
        XCTAssertFalse(changes.noteChange(to: "b"))
    }

    func testAComputeAWorkoutChangeOvertookIsOutOfDate() {
        var changes = ArchivedWorkoutChanges(reflected: "a")
        XCTAssertFalse(changes.landed(startedFrom: "a", current: "a"))
        XCTAssertTrue(changes.landed(startedFrom: "a", current: "b"))
        XCTAssertEqual(changes.reflected, "a")
    }
}

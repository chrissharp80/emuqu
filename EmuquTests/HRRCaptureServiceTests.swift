@testable import Emuqu
import XCTest

/// Tests for `HRRCaptureService`'s pure steps: every reading kept in offset
/// order, and the strap tier reading each target on its own. The async
/// multi-tier capture itself requires a live Polar/HealthKit stack and is
/// exercised by integration tests; this file pins the pure logic.
final class HRRCaptureServiceTests: XCTestCase {

    private func sample(offset: Int, drop: Int, provenance: HRRSample.Provenance = .strap, peak: Int = 175) -> HRRSample {
        HRRSample(
            offsetSec: offset,
            hr: peak - drop,
            drop: drop,
            peakHR: peak,
            provenance: provenance
        )
    }

    // MARK: - Every reading is kept

    func testReadingsComeBackInOffsetOrder() {
        let input = [sample(offset: 120, drop: 55), sample(offset: 60, drop: 40)]
        XCTAssertEqual(HRRCaptureService.inOffsetOrder(input).map(\.offsetSec), [60, 120])
    }

    /// A rate above the one at Stop is a drop below zero (Cole 1999 measures
    /// the fall from Stop), kept and graded as measured.
    func testAReadingAboveTheStopRateIsKept() {
        let kept = HRRCaptureService.inOffsetOrder([sample(offset: 60, drop: -4), sample(offset: 120, drop: 20)])
        XCTAssertEqual(kept.map(\.drop), [-4, 20])
    }

    /// A 2-minute reading under the 1-minute one is what was measured.
    func testALaterReadingUnderAnEarlierOneIsKept() {
        let input = [
            sample(offset: 60, drop: 45, provenance: .strap),
            sample(offset: 120, drop: 24, provenance: .watchSamples)
        ]
        XCTAssertEqual(HRRCaptureService.inOffsetOrder(input).map(\.drop), [45, 24])
    }

    func testEmptyInput() {
        XCTAssertTrue(HRRCaptureService.inOffsetOrder([]).isEmpty)
    }

    // MARK: - A strap value missing at one target

    /// No strap heart rate at +60 s: the +120 s reading is still taken.
    func testAMissingStrapValueAtOneMinuteStillReadsTwoMinutes() {
        let reads = [
            HRRCaptureService.StrapRead(target: 60, offsetSec: 60, hr: nil),
            HRRCaptureService.StrapRead(target: 120, offsetSec: 121, hr: 120)
        ]
        let samples = HRRCaptureService.strapSamples(from: reads, stopHR: 150)
        XCTAssertEqual(samples.map(\.offsetSec), [121])
        XCTAssertEqual(samples.first?.drop, 30)
        XCTAssertEqual(samples.first?.provenance, .strap)
    }

    func testAStrapReadTakenOutsideTheTargetToleranceIsNotStored() {
        let late = HRRSample.targetToleranceSec + 61
        let reads = [HRRCaptureService.StrapRead(target: 60, offsetSec: late, hr: 120)]
        XCTAssertTrue(HRRCaptureService.strapSamples(from: reads, stopHR: 150).isEmpty)
    }

    // MARK: - Heart rate at Stop

    /// A strap silent for two minutes before Stop leaves its last rate in
    /// the samples. Recovery measured from it would be a fall that happened
    /// while nothing was measuring, so there is no stop rate and no capture.
    @MainActor
    func testAStaleLastHeartRateGivesNoStopRate() {
        let stop = Date()
        let hr = WorkoutRecorder.heartRateAtStop(
            live: nil, lastSampled: 172, lastReadingAt: stop.addingTimeInterval(-120), stopDate: stop, now: stop
        )
        XCTAssertNil(hr)
        XCTAssertNil(
            WorkoutRecorder.heartRateAtStop(live: 172, lastSampled: 172, lastReadingAt: nil, stopDate: stop, now: stop),
            "no source ever sent a reading"
        )
    }

    /// A reading inside the window is the rate at Stop: the live one, else
    /// the last sampled one.
    @MainActor
    func testAFreshHeartRateIsTheStopRate() {
        let stop = Date()
        XCTAssertEqual(
            WorkoutRecorder.heartRateAtStop(live: 165, lastSampled: 160, lastReadingAt: stop.addingTimeInterval(-1), stopDate: stop, now: stop), 165
        )
        XCTAssertEqual(
            WorkoutRecorder.heartRateAtStop(live: nil, lastSampled: 160, lastReadingAt: stop.addingTimeInterval(-3), stopDate: stop, now: stop), 160
        )
        XCTAssertEqual(
            WorkoutRecorder.heartRateAtStop(
                live: 150, lastSampled: 150, lastReadingAt: stop.addingTimeInterval(-WorkoutRecorder.stopHRMaxAgeSec), stopDate: stop, now: stop
            ),
            150
        )
    }

    /// A Watch End queued out of range reaches the phone after the tap. The
    /// rate on display then is the rate at arrival, not at the tap, and the
    /// minute after the tap is long gone: no stop rate, no capture.
    @MainActor
    func testAStopDatedEarlierThanArrivalGivesNoStopRate() {
        let now = Date()
        let tap = now.addingTimeInterval(-40 * 60)
        XCTAssertNil(
            WorkoutRecorder.heartRateAtStop(live: 150, lastSampled: 150, lastReadingAt: now, stopDate: tap, now: now)
        )
        XCTAssertEqual(
            WorkoutRecorder.heartRateAtStop(live: 150, lastSampled: 150, lastReadingAt: now, stopDate: now.addingTimeInterval(-1), now: now),
            150,
            "a live Watch End arrives within a second of the tap and keeps its recovery"
        )
    }

    /// With no rate at Stop no capture runs, yet the run resolves to no
    /// samples and the write-back stores them as empty, so the card leaves
    /// "capturing…".
    @MainActor
    func testNoStopRateResolvesToAnEmptyWriteBack() async {
        let run = WorkoutRecorder.HRRCaptureRun(
            stopDate: Date(timeIntervalSince1970: 1_700_000_000), reference: nil, samples: Task { [] }, strap: nil
        )
        let captured = await run.samples.value
        XCTAssertEqual(captured?.count, 0)
        XCTAssertEqual(WorkoutRecorder.hrrSamplesToWrite(captured, run: run, before: nil)?.count, 0)
    }
}

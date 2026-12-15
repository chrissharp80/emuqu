@testable import Emuqu
import XCTest

/// The asleep-only average: clean beats inside the asleep stretches, by the
/// same per-beat rule as the whole-recording average.
final class AsleepHeartRateTests: XCTestCase {
    /// `count` beats at `rrMs` from `startMs`, one after another.
    private func beats(from startMs: Int64, count: Int, rrMs: Int) -> [RRPoint] {
        (0 ..< count).map { RRPoint(t_ms: startMs + Int64($0 * rrMs), rr_ms: rrMs) }
    }

    private func clean(_ count: Int) -> [ArtifactFlags] {
        Array(repeating: ArtifactFlags(isArtifact: false, type: nil, confidence: 1), count: count)
    }

    /// Asleep at 60 bpm, then awake at 90 bpm: the awake beats are left out.
    func testTheAwakeStretchIsLeftOut() throws {
        let asleep = beats(from: 0, count: 600, rrMs: 1000)
        let awake = beats(from: 600_000, count: 600, rrMs: 667)
        let points = asleep + awake
        let mean = try XCTUnwrap(AsleepHeartRate.meanOverRanges(points: points, flags: clean(points.count), ranges: [(0, 599_000)]))
        XCTAssertEqual(mean, 60, accuracy: 0.01)
    }

    func testArtifactBeatsAreNotCounted() throws {
        let points = beats(from: 0, count: 400, rrMs: 1000) + [RRPoint(t_ms: 400_000, rr_ms: 300)]
        var flags = clean(points.count)
        flags[400] = ArtifactFlags(isArtifact: true, type: .technical, confidence: 0.9)
        let mean = try XCTUnwrap(AsleepHeartRate.meanOverRanges(points: points, flags: flags, ranges: [(0, 500_000)]))
        XCTAssertEqual(mean, 60, accuracy: 0.01)
    }

    func testTooFewAsleepBeatsShowNoFigure() {
        let points = beats(from: 0, count: AsleepHeartRate.minimumBeats - 1, rrMs: 1000)
        XCTAssertNil(AsleepHeartRate.meanOverRanges(points: points, flags: clean(points.count), ranges: [(0, 1_000_000)]))
    }

    func testNoRangesShowNoFigure() {
        let points = beats(from: 0, count: 600, rrMs: 1000)
        XCTAssertNil(AsleepHeartRate.meanOverRanges(points: points, flags: clean(points.count), ranges: []))
    }

    /// A beat inside two overlapping stretches counts once.
    func testOverlappingRangesCountABeatOnce() throws {
        let points = beats(from: 0, count: 300, rrMs: 1000) + beats(from: 300_000, count: 300, rrMs: 750)
        let mean = try XCTUnwrap(AsleepHeartRate.meanOverRanges(
            points: points, flags: clean(points.count), ranges: [(0, 299_000), (0, 299_000), (300_000, 600_000)]
        ))
        XCTAssertEqual(mean, 70, accuracy: 0.01)
    }

    /// Awake stages are not asleep stretches; every other stage is.
    func testAsleepRangesKeepEveryStageButAwake() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let stages: [SleepStageInterval] = [
            SleepStageInterval(stage: .core, start: start, end: start.addingTimeInterval(600)),
            SleepStageInterval(stage: .awake, start: start.addingTimeInterval(600), end: start.addingTimeInterval(900)),
            SleepStageInterval(stage: .deep, start: start.addingTimeInterval(900), end: start.addingTimeInterval(1200)),
            SleepStageInterval(stage: .unspecified, start: start.addingTimeInterval(1200), end: start.addingTimeInterval(1500))
        ]
        let ranges = OvernightStatsComputer.asleepStretches(in: stages) { MillisecondOffset.between($0, and: start, fallback: 0) }
        XCTAssertEqual(ranges.map(\.startMs), [0, 900_000, 1_200_000])
        XCTAssertEqual(ranges.map(\.endMs), [600_000, 1_200_000, 1_500_000])
    }
}

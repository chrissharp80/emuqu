@testable import Emuqu
import Foundation
import XCTest

/// The overnight summary keeps a missing nadir, max or peak as absent, so the
/// cards show "—" rather than "0 ms" / "0 bpm".
final class OvernightStatsAbsenceTests: XCTestCase {
    func testNoRollingRMSSDGivesNoPeak() {
        let stats = computer(beats: 20).computeOvernightStats()
        XCTAssertTrue(stats.rollingRMSSD.isEmpty)
        XCTAssertNil(stats.peak)
    }

    func testFullNightHasPeakAndNadir() throws {
        let stats = computer(beats: 600).computeOvernightStats()
        let peak = try XCTUnwrap(stats.peak)
        XCTAssertGreaterThan(peak.rmssd, 0)
        let nadir = try XCTUnwrap(stats.nadir)
        XCTAssertEqual(stats.minHR, nadir.hr)
        XCTAssertNotNil(stats.maxHR)
    }

    func testEmptyStatsHaveNoHeartRateOrPeak() {
        XCTAssertNil(OvernightStats.empty.nadir)
        XCTAssertNil(OvernightStats.empty.maxHR)
        XCTAssertNil(OvernightStats.empty.peak)
    }

    func testHealthKitSamplesFillAMissingNadir() throws {
        let filled = OvernightStats.empty.withHealthKitHR(
            [(timeMs: 60_000, hr: 52), (timeMs: 120_000, hr: 48), (timeMs: 180_000, hr: 61)],
            sessionStart: SnapshotFixtures.anchor, chartStartMs: 0, chartEndMs: 200_000
        )
        let nadir = try XCTUnwrap(filled.nadir)
        XCTAssertEqual(nadir.hr, 48)
        XCTAssertEqual(nadir.timeMs, 120_000)
        XCTAssertFalse(nadir.timeFormatted.isEmpty)
        XCTAssertEqual(filled.maxHR, 61)
    }

    func testStatCardShowsDashForAMissingValue() {
        XCTAssertEqual(OvernightStats.wholeNumberOrDash(nil), "—")
    }

    private func computer(beats: Int) -> OvernightStatsComputer {
        var session = SnapshotFixtures.overnightSession()
        session.rrSeries = SnapshotFixtures.rrSeries(beats: beats)
        return OvernightStatsComputer(
            session: session, result: SnapshotFixtures.analysisResult(),
            healthKitSleep: nil, zonesCache: .shared
        )
    }
}

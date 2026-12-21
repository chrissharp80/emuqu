@testable import Emuqu
import XCTest

/// Which archived workouts the HealthKit backfill will try to export.
///
/// Every foreground runs this over the archive, so a session that is eligible
/// but unexportable is retried on every launch until its retry ceiling burns
/// through — and each failure re-archives the session just to record the count.
final class WorkoutBackfillEligibilityTests: XCTestCase {
    private func workout(
        start: Date = Date(timeIntervalSince1970: 1_800_000_000),
        durationSeconds: TimeInterval? = 1_800,
        exportedAt: Date? = nil,
        failures: Int? = nil,
        metadata: WorkoutMetadata? = WorkoutMetadata(sport: .walk)
    ) -> HRVSession {
        var session = HRVSession(startDate: start, tags: [], sessionType: .workout)
        session.endDate = durationSeconds.map { start.addingTimeInterval($0) }
        session.workoutMetadata = metadata
        session.healthKitExportedAt = exportedAt
        session.healthKitExportFailureCount = failures
        return session
    }

    func testACompletedWorkoutIsEligible() {
        XCTAssertTrue(HealthKitBackfill.needsBackfill(workout()))
    }

    /// HealthKit rejects a workout whose collection ends where
    /// it began — "endDate must be after startDate" — and rejects it
    /// identically every time, so retrying can only ever fail again. A crashed
    /// recording can leave such a stub behind.
    func testAZeroLengthWorkoutIsNotEligible() {
        XCTAssertFalse(HealthKitBackfill.needsBackfill(workout(durationSeconds: 0)))
    }

    func testABackwardsWorkoutIsNotEligible() {
        XCTAssertFalse(HealthKitBackfill.needsBackfill(workout(durationSeconds: -60)))
    }

    /// One second forward is still forward. The guard rejects what HealthKit
    /// rejects, not everything that looks short — a genuinely brief recording
    /// belongs in Health like any other.
    func testAOneSecondWorkoutIsStillEligible() {
        XCTAssertTrue(HealthKitBackfill.needsBackfill(workout(durationSeconds: 1)))
    }

    func testAWorkoutStillRecordingIsNotEligible() {
        XCTAssertFalse(HealthKitBackfill.needsBackfill(workout(durationSeconds: nil)))
    }

    func testAnAlreadyExportedWorkoutIsNotEligible() {
        XCTAssertFalse(HealthKitBackfill.needsBackfill(workout(exportedAt: Date())))
    }

    func testAWorkoutPastItsRetryCeilingIsNotEligible() {
        let ceiling = HRVSession.healthKitExportRetryCeiling
        XCTAssertTrue(HealthKitBackfill.needsBackfill(workout(failures: ceiling - 1)))
        XCTAssertFalse(HealthKitBackfill.needsBackfill(workout(failures: ceiling)))
    }

    func testASessionWithNoWorkoutMetadataIsNotEligible() {
        XCTAssertFalse(HealthKitBackfill.needsBackfill(workout(metadata: nil)))
    }

    // MARK: - The backfill watermark

    private func entry(_ id: UUID, at date: Date) -> SessionArchiveEntry {
        SessionArchiveEntry(sessionId: id, date: date, endDate: date, fileHash: "h", filePath: "p", sessionType: .workout)
    }

    /// One workout deleted and another recorded at the same time keeps the
    /// count and the newest date, and still changes the watermark, so the
    /// new workout is scanned and exported.
    func testTheWatermarkChangesWhenAWorkoutIsReplacedUnderTheSameCountAndNewestDate() {
        let newest = Date(timeIntervalSince1970: 1_800_000_000)
        let kept = entry(UUID(), at: newest)
        let before = [kept, entry(UUID(), at: newest.addingTimeInterval(-86_400))]
        let after = [kept, entry(UUID(), at: newest.addingTimeInterval(-86_400))]
        XCTAssertNotEqual(HealthKitBackfill.backfillWatermark(before), HealthKitBackfill.backfillWatermark(after))
    }

    /// The order the archive lists the workouts in does not change it.
    func testTheWatermarkIgnoresTheOrderOfTheEntries() {
        let entries = [entry(UUID(), at: Date(timeIntervalSince1970: 1)), entry(UUID(), at: Date(timeIntervalSince1970: 2))]
        XCTAssertEqual(HealthKitBackfill.backfillWatermark(entries), HealthKitBackfill.backfillWatermark(entries.reversed()))
    }
}

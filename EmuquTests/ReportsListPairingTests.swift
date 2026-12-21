@testable import Emuqu
import Foundation
import XCTest

/// The Reports screen's three lists: every night a Recovery report, every
/// workout a Workout report, every day with a workout a Daily report paired
/// with the night before it from the archive index, so a night whose file
/// cannot be read neither drops the pairing nor renders a Daily report with
/// no night. A report another screen asks for opens its own row.
final class ReportsListPairingTests: XCTestCase {
    private let now = SnapshotFixtures.anchor.addingTimeInterval(12 * 3600)

    func testUnreadableNightStillPairsItsDay() throws {
        let nightStart = SnapshotFixtures.anchor.addingTimeInterval(-9 * 3600)
        let night = entry(start: nightStart, type: .overnight)
        let workout = SnapshotFixtures.workoutSession(start: SnapshotFixtures.anchor)
        let workoutEntry = entry(start: workout.startDate, type: .workout, id: workout.id)

        let list = ReportsListView.buildRows(entries: [night, workoutEntry], now: now) { id in
            id == workout.id ? workout : nil
        }

        XCTAssertEqual(list.unreadableCount, 1)
        let daily = try XCTUnwrap(list.rows.first { $0.kind == .daily })
        XCTAssertEqual(daily.overnightId, night.sessionId)
        XCTAssertNil(daily.overnightSession)
        XCTAssertFalse(list.rows.contains { $0.kind == .recovery }, "an unreadable night has no recovery row")
    }

    func testEveryWorkoutHasAWorkoutReport() throws {
        let workout = SnapshotFixtures.workoutSession(start: SnapshotFixtures.anchor)
        let list = ReportsListView.buildRows(entries: [entry(start: workout.startDate, type: .workout, id: workout.id)], now: now) { _ in workout }
        let row = try XCTUnwrap(list.rows.first { $0.kind == .workout })
        XCTAssertEqual(row.workouts.map(\.id), [workout.id])
        XCTAssertNil(row.overnightId)
        XCTAssertEqual(list.unreadableCount, 0)
    }

    func testADayWithNoNightHasADailyReportWithoutOne() throws {
        let workout = SnapshotFixtures.workoutSession(start: SnapshotFixtures.anchor)
        let list = ReportsListView.buildRows(entries: [entry(start: workout.startDate, type: .workout, id: workout.id)], now: now) { _ in workout }
        let daily = try XCTUnwrap(list.rows.first { $0.kind == .daily })
        XCTAssertNil(daily.overnightId)
    }

    /// One Daily row per day, holding that day's workouts oldest first.
    func testTwoWorkoutsOnOneDayShareOneDailyReport() throws {
        let day = Calendar.current.startOfDay(for: SnapshotFixtures.anchor)
        let morning = SnapshotFixtures.workoutSession(start: day.addingTimeInterval(9 * 3600))
        let evening = SnapshotFixtures.workoutSession(start: day.addingTimeInterval(18 * 3600))
        let rows = ReportsListView.dailyRows([evening, morning], nights: [], overnights: [])
        let daily = try XCTUnwrap(rows.first)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(daily.workouts.map(\.id), [morning.id, evening.id])
        XCTAssertEqual(daily.sessionID, morning.id)
    }

    func testARequestOpensTheRowCoveringItsSession() throws {
        let workout = SnapshotFixtures.workoutSession(start: SnapshotFixtures.anchor)
        let rows = ReportsListView.buildRows(entries: [entry(start: workout.startDate, type: .workout, id: workout.id)], now: now) { _ in workout }.rows
        XCTAssertEqual(ReportsListView.row(for: ReportRequest(kind: .workout, sessionID: workout.id), in: rows)?.kind, .workout)
        XCTAssertEqual(ReportsListView.row(for: ReportRequest(kind: .daily, sessionID: workout.id), in: rows)?.kind, .daily)
        XCTAssertNil(ReportsListView.row(for: ReportRequest(kind: .recovery, sessionID: workout.id), in: rows))
        XCTAssertNil(ReportsListView.row(for: ReportRequest(kind: .workout, sessionID: UUID()), in: rows))
    }

    func testARequestWithNoSessionOpensTheNewestOfItsKind() {
        let older = SnapshotFixtures.workoutSession(start: SnapshotFixtures.anchor.addingTimeInterval(-2 * 86_400))
        let newer = SnapshotFixtures.workoutSession(start: SnapshotFixtures.anchor)
        let entries = [older, newer].map { entry(start: $0.startDate, type: .workout, id: $0.id) }
        let rows = ReportsListView.buildRows(entries: entries, now: now) { id in [older, newer].first { $0.id == id } }.rows
        XCTAssertEqual(ReportsListView.row(for: ReportRequest(kind: .workout), in: rows)?.sessionID, newer.id)
    }

    /// A report asked for from another screen is listed however old it is.
    func testAnAskedForSessionOlderThanTheListIsKept() {
        let old = SnapshotFixtures.workoutSession(start: now.addingTimeInterval(-Double(ReportsListView.listedDays + 10) * 86_400))
        let entries = [entry(start: old.startDate, type: .workout, id: old.id)]
        XCTAssertTrue(ReportsListView.buildRows(entries: entries, now: now) { _ in old }.rows.isEmpty)
        XCTAssertFalse(ReportsListView.buildRows(entries: entries, now: now, keeping: old.id) { _ in old }.rows.isEmpty)
    }

    /// A write to a report's session changes the row's stamp, so the report
    /// page makes its PDF again instead of reusing the one made before.
    func testAWriteToASessionChangesItsRowStamp() throws {
        let workout = SnapshotFixtures.workoutSession(start: SnapshotFixtures.anchor)
        let before = ReportsListView.buildRows(entries: [entry(start: workout.startDate, type: .workout, id: workout.id, fileHash: "a")], now: now) { _ in workout }
        let after = ReportsListView.buildRows(entries: [entry(start: workout.startDate, type: .workout, id: workout.id, fileHash: "b")], now: now) { _ in workout }
        let stampBefore = try XCTUnwrap(before.rows.first { $0.kind == .workout }).contentStamp
        let stampAfter = try XCTUnwrap(after.rows.first { $0.kind == .workout }).contentStamp
        XCTAssertNotEqual(stampBefore, stampAfter)
    }

    func testPairedNightReadNeitherWayIsAnError() {
        XCTAssertThrowsError(try ReportBuilder.fullOvernight(id: UUID(), lightweight: nil) { _ in nil }) { error in
            guard case ReportsListError.overnightUnreadable = error else { return XCTFail("unexpected \(error)") }
        }
    }

    func testPairedNightFallsBackToItsLightweightCopy() throws {
        let night = SnapshotFixtures.overnightSession()
        let shown = try ReportBuilder.fullOvernight(id: night.id, lightweight: night) { _ in nil }
        XCTAssertEqual(shown?.id, night.id)
    }

    func testRowWithNoNightReadsNone() throws {
        XCTAssertNil(try ReportBuilder.fullOvernight(id: nil, lightweight: nil) { _ in XCTFail("no read expected"); return nil })
    }

    private func entry(start: Date, type: SessionType, id: UUID = UUID(), fileHash: String = "") -> SessionArchiveEntry {
        SessionArchiveEntry(
            sessionId: id, date: start, endDate: start.addingTimeInterval(3600), fileHash: fileHash, filePath: "",
            recoveryScore: nil, meanRMSSD: nil, sessionType: type
        )
    }
}

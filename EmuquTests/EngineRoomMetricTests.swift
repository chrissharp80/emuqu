@testable import Emuqu
import Foundation
import XCTest

/// The Engine Room grid metric keys the guide sheet and the history plot,
/// and the history plot keeps the user's most recent nights when one of them
/// cannot be read.
@MainActor
final class EngineRoomMetricTests: XCTestCase {

    // MARK: - Every grid metric is covered

    func testEveryPlottableMetricHasAValueInAFullResult() {
        let result = SnapshotFixtures.analysisResult()
        for metric in EngineRoomMetric.allCases where metric.isPlottable {
            XCTAssertNotNil(metric.historyValue(result), "\(metric.englishKey) has no history value")
        }
    }

    func testOnlyTheWindowClassificationIsNotPlottable() {
        let unplottable = EngineRoomMetric.allCases.filter { !$0.isPlottable }
        XCTAssertEqual(unplottable, [.quality(.windowClassification)])
    }

    func testEveryMetricHasItsOwnGuideText() {
        let unknown = MetricInfoSheet.unknownEntry().short
        for metric in EngineRoomMetric.allCases {
            let entry = MetricInfoSheet.entry(for: metric)
            XCTAssertNotEqual(entry.short, unknown, "\(metric.englishKey) shows the unknown-metric text")
            XCTAssertFalse(entry.body.isEmpty, "\(metric.englishKey) has an empty body")
        }
    }

    func testEnglishKeysAreUnique() {
        let keys = EngineRoomMetric.allCases.map(\.englishKey)
        XCTAssertEqual(Set(keys).count, keys.count)
    }

    // MARK: - History window

    func testAnUnreadableNightKeepsItsPlaceInTheWindow() {
        let entries = (0 ..< 31).map { overnightEntry(daysAgo: $0) }
        let corrupted = entries[5].sessionId
        let history = MetricCompareToHistorySheet.computePoints(metric: .timeDomain(.sdnn), entries: entries) { id in
            id == corrupted ? nil : SnapshotFixtures.overnightSession()
        }
        XCTAssertEqual(history.unreadable, 1)
        XCTAssertEqual(history.points.count, 29)
        let oldestInWindow = entries[29].date
        XCTAssertEqual(history.points.first?.date, oldestInWindow, "night 31 must not be pulled in")
    }

    func testIndexedMetricNeedsNoRead() {
        let entries = [overnightEntry(daysAgo: 0)]
        let history = MetricCompareToHistorySheet.computePoints(metric: .timeDomain(.rmssd), entries: entries) { _ in nil }
        XCTAssertEqual(history.points.map(\.value), [45])
        XCTAssertEqual(history.unreadable, 0)
    }

    private func overnightEntry(daysAgo: Int) -> SessionArchiveEntry {
        let start = SnapshotFixtures.anchor.addingTimeInterval(-Double(daysAgo) * 86_400)
        return SessionArchiveEntry(
            sessionId: UUID(), date: start, endDate: start.addingTimeInterval(8 * 3600), fileHash: "", filePath: "",
            recoveryScore: 7, meanRMSSD: 45, sessionType: .overnight
        )
    }
}

@testable import Emuqu
import XCTest

/// Section 17.3. The arithmetic is tested on every run. The report itself is
/// the owner's: run this suite on a device with `EMUQU_VO2_REPORT_CUTOFF`
/// set to a date (YYYY-MM-DD) and it reads that device's own history and
/// writes the report to the test's temporary directory. It never runs in the
/// app and never on a user's phone.
final class VO2RealHikeReportTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }

    private func person() -> VO2Person {
        VO2Person(
            birthday: Date(timeIntervalSince1970: 0), isFemale: false, setup: VO2SetupAnswers(),
            setupDate: Date(timeIntervalSince1970: 1_700_000_000),
            maxHeartRate: VO2MaxHeartRateSetting(value: 180, source: .typedOrAccepted, setOn: nil, highestRefused: nil),
            medications: [], weights: [VO2DatedValue(date: .distantPast, value: 75)],
            appleResting: [VO2DatedValue(date: Date(timeIntervalSince1970: 1_699_000_000), value: 58)], overnightLows: []
        )
    }

    func testNoLaterWorkoutsReportsNotEnoughData() {
        let report = VO2RealHikeReport(person: person(), anchors: [], inputs: [], cutoff: Date(timeIntervalSince1970: 1_700_000_000), calendar: calendar)
        let results = report.run()
        XCTAssertEqual(results.count, 3)
        for result in results {
            guard case .notEnoughData = result.versusPlainModel else { return XCTFail("expected not enough data, got \(result.versusPlainModel)") }
        }
    }

    func testRegressionRecoversASlope() {
        let x = (0 ..< 50).map(Double.init)
        let fit = VO2RealHikeReport.regression(x: x, y: x.map { 2 + 0.05 * $0 })
        XCTAssertEqual(fit.slope, 0.05, accuracy: 1e-9)
        XCTAssertEqual(fit.slopeSE, 0, accuracy: 1e-9)
    }

    func testVerdictNeedsTheWholeIntervalInsideFourBeats() {
        XCTAssertEqual(VO2RealHikeReport.verdict(center: 1, half: 2, label: "x"), .pass("x: -1.0 to 3.0 bpm"))
        XCTAssertEqual(VO2RealHikeReport.verdict(center: 3, half: 2, label: "x"), .miss("x: 1.0 to 5.0 bpm"))
    }

    func testGoldenSectionFindsTheMinimum() {
        XCTAssertEqual(VO2RealHikeReport.goldenSection({ pow($0 - 42, 2) }, low: 15, high: 90), 42, accuracy: 1e-3)
    }

    func testUphillMinusFlatNeedsTenOfEach() {
        let few = VO2RealHikeReport.WorkoutMisses(climbPerKm: 0, misses: Array(repeating: 1, count: 19), grades: Array(repeating: 0, count: 19), plainMisses: [])
        XCTAssertNil(VO2RealHikeReport.uphillMinusFlat(few))
        let grades = Array(repeating: 0.0, count: 10) + Array(repeating: 5.0, count: 10)
        let misses = Array(repeating: 1.0, count: 10) + Array(repeating: 4.0, count: 10)
        let enough = VO2RealHikeReport.WorkoutMisses(climbPerKm: 0, misses: misses, grades: grades, plainMisses: [])
        XCTAssertEqual(VO2RealHikeReport.uphillMinusFlat(enough) ?? .nan, 3, accuracy: 1e-9)
    }

    /// The owner's run on this device's own history.
    @MainActor
    func testOwnerReportOnDeviceHistoryWhenACutoffIsGiven() async throws {
        XCTAssertEqual(VO2RealHikeReport.format(1.24), "1.2")
        guard let text = ProcessInfo.processInfo.environment["EMUQU_VO2_REPORT_CUTOFF"],
              let cutoff = ISO8601DateFormatter.dateOnly.date(from: text) else { return }
        let coordinator = AppDependencies.live.analysis.vo2MaxCoordinator
        let answer = await coordinator.gather(generation: coordinator.store.generation, asksQuestions: false)
        let gathered = try XCTUnwrap(answer, "Apple Health did not answer")
        let usable = gathered.catalog.filter(\.isUsable)
        var inputs = await coordinator.loadHealthInputs(usable.map(\.summary), gathered: gathered).inputs
        for entry in usable {
            guard case let .archive(id) = entry.source, entry.watchRoute == nil, case let .input(input, _) = VO2MaxCoordinator.readArchiveNow(id, archive: coordinator.archive, watchRoute: nil, streetHeights: gathered.streetHeights) else { continue }
            inputs[entry.summary.id] = input
        }
        let report = VO2RealHikeReport(person: gathered.person, anchors: gathered.anchors, inputs: inputs.values.sorted { $0.start < $1.start }, cutoff: cutoff, calendar: VO2MaxCoordinator.engineCalendar)
        let lines = report.run().map { "\($0.activity)\n  hilly vs flat: \($0.hillyVersusFlat.map(String.init(describing:)) ?? "n/a")\n  climbs vs flats: \($0.climbsVersusFlats.map(String.init(describing:)) ?? "n/a")\n  vs plain model: \($0.versusPlainModel)" }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("VO2RealHikeReport.txt")
        try lines.joined(separator: "\n\n").write(to: url, atomically: true, encoding: .utf8)
        print("VO2 real-hike report written to \(url.path)\n" + lines.joined(separator: "\n\n"))
    }
}

private extension ISO8601DateFormatter {
    static var dateOnly: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        return formatter
    }
}

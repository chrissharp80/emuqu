@testable import Emuqu
import Foundation
import XCTest

/// What the workout report says: its headline names what α1 measured, its
/// Avg HR comes from the per-second samples, and tomorrow's advice after a
/// long easy session shows the TSB it depends on.
@MainActor
final class WorkoutReportWordingTests: XCTestCase {
    private func session(samples: [WorkoutSample], trainingSnapshot: TrainingContext? = nil) -> HRVSession {
        let start = Date(timeIntervalSince1970: 1_700_040_000)
        var session = HRVSession(startDate: start, sessionType: .workout)
        session.endDate = start.addingTimeInterval(Double(samples.count))
        session.workoutMetadata = WorkoutMetadata(sport: .run, distanceMeters: 5_000, samples: samples)
        session.trainingSnapshot = trainingSnapshot
        return session
    }

    /// Thirty easy minutes: every α1 reading at 0.9, heart rate 120 then 140.
    private func easySamples(heartRate: Bool = true) -> [WorkoutSample] {
        (0 ..< 1_800).map { i in
            WorkoutSample(offsetSec: i, heartRate: heartRate ? (i < 900 ? 120 : 140) : nil, distanceMeters: Double(i) * 2.8, alpha1: 0.9)
        }
    }

    private func report(_ session: HRVSession) -> WorkoutPDFReport {
        WorkoutPDFReport(
            session: session, track: [], userMaxHR: 190, userRestingHR: 50, userLTHR: 168,
            anchorSources: HeartRateAnchorSources(maxHR: .entered, restingHR: .entered, lthr: .entered),
            loadAnchors: TrainingLoadSeries.HeartRateAnchors(restingHR: 50, maxHR: 190, lthr: 168), loadFTP: .none,
            userBodyWeightKg: 70, units: .metric, hrrBaseline: .stop
        )
    }

    private func training(tsb: Double) -> TrainingContext {
        TrainingContext(atl: 50, ctl: 50 + tsb, tsb: tsb, yesterdayTrimp: 0, vo2Max: nil, daysSinceHardWorkout: nil, recentWorkouts: nil)
    }

    // MARK: - Headline from α1

    func testTheEasyHeadlineNamesTheMinutesBelowAT1AndNoZone() {
        let pdf = report(session(samples: easySamples()))
        let stats = pdf.drawing.alpha1Stats()
        let blurb = pdf.drawing.sessionVerdict().blurb
        XCTAssertTrue(blurb.contains("AT1"), blurb)
        XCTAssertTrue(blurb.contains("\(stats.secondsBelowAT1 / 60)"), blurb)
        XCTAssertFalse(blurb.contains("Z2"), blurb)
        XCTAssertFalse(pdf.drawing.whatsWorkingPoints().joined().contains("Z2"))
        XCTAssertFalse(pdf.clinicalInterpretation().contains("Zone-2"))
    }

    func testTheTimeBelowAT1RowSaysItCountsTimeWithAnAlpha1Reading() {
        let pdf = report(session(samples: easySamples()))
        let rows = pdf.drawing.physiology.alpha1StatRows(pdf.drawing.alpha1Stats(), bundle: LanguageManager.appBundle)
        XCTAssertTrue(rows.contains { $0.0 == String(localized: "Time below AT1 with an α1 reading (α1 ≥ 0.75)", bundle: LanguageManager.appBundle) })
    }

    // MARK: - Avg HR from the samples

    /// A live workout has no HRV analysis, so `meanHR` is nil; Avg HR is the
    /// mean of the per-second samples.
    func testAvgHRIsTheMeanOfThePerSecondSamples() throws {
        let live = session(samples: easySamples())
        XCTAssertNil(live.meanHR)
        XCTAssertEqual(try XCTUnwrap(live.workoutMetadata?.meanSampleHeartRate), 130, accuracy: 1e-9)
        let avg = try XCTUnwrap(report(live).execSummaryMetrics().first { $0.0 == String(localized: "Avg HR", bundle: LanguageManager.appBundle) })
        XCTAssertEqual(avg.1, String(localized: "\(130) bpm", bundle: LanguageManager.appBundle))
    }

    func testAvgHRIsADashOnlyWithoutHeartRateSamples() throws {
        let noHR = session(samples: easySamples(heartRate: false))
        XCTAssertNil(noHR.workoutMetadata?.meanSampleHeartRate)
        let avg = try XCTUnwrap(report(noHR).execSummaryMetrics().first { $0.0 == String(localized: "Avg HR", bundle: LanguageManager.appBundle) })
        XCTAssertEqual(avg.1, "—")
    }

    // MARK: - Tomorrow after a long easy session

    func testLongAerobicAdviceShowsTheTSBItDependsOn() throws {
        let freshPDF = report(session(samples: easySamples(), trainingSnapshot: training(tsb: 4)))
        let fresh = freshPDF.drawing.longAerobicAdvice(bundle: LanguageManager.appBundle)
        let freshAfter = try XCTUnwrap(freshPDF.drawing.balanceAfterWorkout())
        XCTAssertTrue(fresh.contains(String(format: "%+.0f", locale: LanguageManager.appLocale, freshAfter.rounded())), fresh)
        let tiredPDF = report(session(samples: easySamples(), trainingSnapshot: training(tsb: -22)))
        let tired = tiredPDF.drawing.longAerobicAdvice(bundle: LanguageManager.appBundle)
        let tiredAfter = try XCTUnwrap(tiredPDF.drawing.balanceAfterWorkout())
        XCTAssertTrue(tired.contains(String(format: "%+.0f", locale: LanguageManager.appLocale, tiredAfter.rounded())), tired)
        XCTAssertNotEqual(fresh, tired)
    }

    /// The reported walk: −12 saved at Stop, before the walk counted, and an
    /// hrTSS of 44. Tomorrow starts from the balance with the walk in it.
    func testTomorrowsBalanceCountsTheWorkoutItFollows() throws {
        var walk = session(samples: easySamples(), trainingSnapshot: TrainingContext(
            atl: 44, ctl: 32, tsb: -12, yesterdayTrimp: 0, vo2Max: nil, daysSinceHardWorkout: nil, recentWorkouts: nil
        ))
        walk.workoutMetadata?.hrTSS = 44
        let pdf = report(walk)
        XCTAssertEqual(pdf.workoutLoad, 44, accuracy: 0.001)
        let after = try XCTUnwrap(pdf.drawing.balanceAfterWorkout())
        XCTAssertEqual(after, -12 - 44 * (exp(-1.0 / 42) - exp(-1.0 / 7)), accuracy: 0.001)
        XCTAssertLessThan(after, -12, "a workout lowers the balance it is added to")
    }

    func testAddingALoadStepsTheDayItWasLeftOutOf() {
        let day = TrainingLoadSeries.Point(atl: 30, ctl: 40)
        let withLoad = day.stepped(load: 60)
        let stepThenAdd = TrainingLoadSeries.adding(load: 60, to: day.stepped(load: 0))
        XCTAssertEqual(stepThenAdd.atl, withLoad.atl, accuracy: 1e-9)
        XCTAssertEqual(stepThenAdd.ctl, withLoad.ctl, accuracy: 1e-9)
    }

    func testLongAerobicAdviceNamesNoTSBWithoutASavedSnapshot() {
        let pdf = report(session(samples: easySamples()))
        XCTAssertEqual(
            pdf.drawing.longAerobicAdvice(bundle: LanguageManager.appBundle),
            String(localized: "Long aerobic session — no training-load balance (TSB) was saved with it, so let tomorrow morning's reading choose between another easy day and a quality session.", bundle: LanguageManager.appBundle)
        )
        XCTAssertTrue(pdf.drawing.forTomorrowPoints().contains(pdf.drawing.longAerobicAdvice(bundle: LanguageManager.appBundle)))
    }
}

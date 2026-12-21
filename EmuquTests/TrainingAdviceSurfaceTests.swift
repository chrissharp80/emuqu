@testable import Emuqu
import HealthKit
import XCTest

/// The recovery card's message on Flo's context and the PDF, and the live
/// load's monotony, all reach the shared training advice gate.
///
/// Before, the morning card, the PDF breakdown and Flo's "note:" line printed
/// `breakdown.message`, which takes no load, so a 92 under a 1.99 acute:chronic
/// ratio still said "Go hard" there while the steps beneath it said to ease
/// off; and the live load handed the gate no monotony, so a heavy week of
/// identical sessions never held the push on a "right now" surface.
@MainActor
final class TrainingAdviceSurfaceTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        pinEnglishLanguage()
    }

    private let heavy = TrainingContext(
        atl: 79.6, ctl: 40, tsb: -39.6, yesterdayTrimp: 80, vo2Max: nil, daysSinceHardWorkout: 1, recentWorkouts: nil
    )
    private let clear = TrainingContext(
        atl: 40, ctl: 40, tsb: 0, yesterdayTrimp: 40, vo2Max: nil, daysSinceHardWorkout: 4, recentWorkouts: nil
    )

    private func liveLoad(acwr: Double, monotony: Double? = nil, strain: Double? = nil) -> TrainingLoadRegistry.TrainingLoad {
        TrainingLoadRegistry.TrainingLoad(
            atl: acwr * 40, ctl: 40, tsb: 40 - acwr * 40, acwr: acwr, todayTrimp: nil,
            provenance: .live(asOf: Date()), monotony: monotony, strain: strain
        )
    }

    private func strongBreakdown() -> RecoveryScoreCalculator.ScoreBreakdown {
        let factors = ["HRV", "Sleep", "Vitals"].map {
            RecoveryScoreCalculator.ScoreFactor(label: $0, detail: "", score: 92, weight: 1.0 / 3, impact: .positive)
        }
        return RecoveryScoreCalculator.ScoreBreakdown(compositeScore: 92, tier: 3, factors: factors, penalties: [])
    }

    private func night(endingDaysAgo days: Double, frozen: TrainingContext) -> HRVSession {
        let end = Date().addingTimeInterval(-days * 86_400)
        var session = HRVSession(
            id: UUID(), startDate: end.addingTimeInterval(-8 * 3_600), endDate: end,
            state: .complete, sessionType: .overnight, rrSeries: nil, analysisResult: nil, artifactFlags: nil
        )
        session.recoveryScore = 9.2
        session.scoreBreakdown = strongBreakdown()
        session.trainingSnapshot = frozen
        return session
    }

    // MARK: - Flo's score note

    /// Today's note reads the live load: frozen clear, live at ACWR 1.99.
    func testFloTodayNoteReadsTheLiveLoad() throws {
        let today = night(endingDaysAgo: 0, frozen: clear)
        let context = ContextBuilder.build(
            services: ContextServices(.current), sharing: .allData,
            latestSession: today, recentSessions: [today], userSettings: UserSettings(),
            liveLoadSnapshot: liveLoad(acwr: 1.99)
        )
        let note = try XCTUnwrap(context.today?.scoreMessage)
        XCTAssertFalse(note.contains("Go hard"), note)
        XCTAssertTrue(note.contains("an easier session"), note)
    }

    /// A past night's note reads the load frozen with it, not today's.
    func testFloPastNoteReadsItsFrozenLoad() throws {
        let past = night(endingDaysAgo: 3, frozen: heavy)
        let context = ContextBuilder.build(
            services: ContextServices(.current), sharing: .allData,
            latestSession: past, recentSessions: [past], userSettings: UserSettings(),
            liveLoadSnapshot: liveLoad(acwr: 1.0)
        )
        let note = try XCTUnwrap(context.today?.scoreMessage)
        XCTAssertTrue(note.contains("an easier session"), note)
        XCTAssertEqual(context.recent.first?.scoreMessage, note)
    }

    // MARK: - PDF breakdown message

    func testPDFBreakdownMessageReadsTheReportsTrainingLoad() {
        let session = night(endingDaysAgo: 3, frozen: heavy)
        let inputs = PDFReportGenerator.ReportInputs(
            session: session, result: TrainingAdviceSurfaceTests.emptyResult, series: nil, artifactFlags: [],
            hasRawData: false, sleepData: nil, sleepTrend: nil, recentSessions: [], healthKitHR: nil,
            vitals: nil, compositeRecoveryScore: 92, scoreBreakdown: strongBreakdown(), baselineStats: nil,
            trainingContext: heavy, frozenTrainingContext: heavy, adviceLiveLoad: nil,
            style: .comprehensive, sections: .all
        )
        XCTAssertEqual(PDFReportGenerator { AppDependencies.current.app.settingsManager.settingsSnapshot }.adviceAssessment(inputs).level, .easier)
    }

    private static let emptyResult = HRVAnalysisResult(
        windowStart: 0, windowEnd: 10,
        timeDomain: TimeDomainMetrics(
            meanRR: 1_000, sdnn: 60, rmssd: 50, pnn50: 20, sdsd: 45, meanHR: 58, sdHR: 5, triangularIndex: nil
        ),
        frequencyDomain: nil,
        nonlinear: NonlinearMetrics(
            sd1: 30, sd2: 60, sd1Sd2Ratio: 0.5, sampleEntropy: 1.5,
            approxEntropy: 1.3, dfaAlpha1: 0.9, dfaAlpha2: nil, dfaAlpha1R2: 0.95
        ),
        ansMetrics: nil, artifactPercentage: 2, cleanBeatCount: 500, analysisDate: Date()
    )

    // MARK: - Monotony on the live load

    /// Monotony 2.5 with strain 2,000 is Foster's warning; the live load now
    /// carries it to the gate, which holds the push.
    func testLiveLoadMonotonyHoldsThePush() {
        let monotonous = liveLoad(acwr: 1.0, monotony: 2.5, strain: 2_000)
        XCTAssertEqual(TrainingAdviceGate.level(.init(live: monotonous)), .holdPush)
        XCTAssertEqual(TrainingAdviceGate.level(.init(live: liveLoad(acwr: 1.0))), .clear)
    }

    // MARK: - Training since the reading

    /// Training since today's reading that pulled readiness down is the
    /// Dashboard's "let it absorb": the gate holds the push and says why, and
    /// a strong score's message says the same instead of "Go hard".
    func testTrainingSinceTheReadingHoldsThePushAndLetsItAbsorb() {
        var trained = liveLoad(acwr: 1.0)
        trained.trainedSinceReading = true
        let advice = TrainingAdviceGate.assess(.init(live: trained))

        XCTAssertEqual(advice.level, .holdPush)
        XCTAssertEqual(advice.reasons, [.trainedSinceReading])
        XCTAssertEqual(advice.reasonLine(bundle: LanguageManager.appBundle), "Training since this morning's reading is still settling — let it absorb.")
        let message = ScoreBreakdownCopy.message(for: strongBreakdown(), advice: advice)
        XCTAssertFalse(message.contains("Go hard"), message)
        XCTAssertTrue(message.contains("let it absorb"), message)
    }

    /// Flo's note for today's reading reads the same flag from the live load.
    func testFloTodayNoteLetsTodaysTrainingAbsorb() throws {
        let today = night(endingDaysAgo: 0, frozen: clear)
        var trained = liveLoad(acwr: 1.0)
        trained.trainedSinceReading = true
        let context = ContextBuilder.build(
            services: ContextServices(.current), sharing: .allData,
            latestSession: today, recentSessions: [today], userSettings: UserSettings(),
            liveLoadSnapshot: trained
        )
        let note = try XCTUnwrap(context.today?.scoreMessage)
        XCTAssertFalse(note.contains("Go hard"), note)
        XCTAssertTrue(note.contains("let it absorb"), note)
    }

    private func trainedMetrics(now: Date) -> TrainingMetrics {
        let run = HealthKitManager.WorkoutSummary(
            date: now.addingTimeInterval(-3_600), type: .running, durationMinutes: 60, caloriesBurned: nil, averageHR: 165, maxHR: nil
        )
        return TrainingMetrics(atl: 60, ctl: 40, tsb: -20, dailyTrimp: [:], todayTrimp: 150, todayWorkouts: [run], recentWorkouts: [run])
    }

    /// The mark and the Dashboard's "let it absorb" are one value, after
    /// midnight too, when the Dashboard still headlines yesterday's reading.
    func testTheMarkIsTheDashboardsLetItAbsorb() throws {
        for hoursAgo in [6.0, 20.0] {
            let now = Date()
            let reading = night(endingDaysAgo: hoursAgo / 24, frozen: clear)
            let dashboard = try XCTUnwrap(LiveReadiness.forReading(reading, metrics: trainedMetrics(now: now), now: now))
            XCTAssertTrue(dashboard.pulledDownByTodaysTraining, "control, \(hoursAgo) h")

            var load = liveLoad(acwr: 1.0)
            load.mark(reading, metrics: trainedMetrics(now: now), now: now)

            XCTAssertTrue(load.trainedSinceReading, "\(hoursAgo) h")
            XCTAssertTrue(load.applies(to: reading), "\(hoursAgo) h")
            XCTAssertEqual(TrainingAdviceGate.assess(.about(reading, live: load)).reasons, [.trainedSinceReading], "\(hoursAgo) h")
        }
    }

    /// A past night the load was not read for keeps its frozen load.
    func testAPastNightIgnoresTheLiveLoad() {
        let past = night(endingDaysAgo: 3, frozen: heavy)
        XCTAssertFalse(liveLoad(acwr: 1.0).applies(to: past))
        XCTAssertEqual(TrainingAdviceGate.level(.about(past, live: liveLoad(acwr: 1.0))), .easier)
    }

    /// Monday's report read on Thursday is about Monday.
    func testAnOldHeadlineNightIsNotMarked() {
        var load = liveLoad(acwr: 1.0)
        load.mark(night(endingDaysAgo: 3, frozen: clear), metrics: trainedMetrics(now: Date()))
        XCTAssertNil(load.currentReadingID)
        XCTAssertFalse(load.trainedSinceReading)
    }

    /// The readiness screen's word is held as the Dashboard's line is.
    func testReadinessIsNotReadyWhileTrainingAbsorbs() throws {
        let now = Date()
        let readiness = try XCTUnwrap(LiveReadiness.forReading(night(endingDaysAgo: 0.25, frozen: clear), metrics: trainedMetrics(now: now), now: now))
        XCTAssertTrue(readiness.pulledDownByTodaysTraining)
        XCTAssertFalse(TrainingAdviceGate.allowsPush(recoveryScore: 92, load: readiness.adviceLoad))
    }

    /// A clear load does not open a hard day the score's breakdown holds back.
    func testAWeakFactorHoldsTheHardDay() {
        let load = TrainingAdviceGate.Load(context: clear)
        XCTAssertTrue(TrainingAdviceGate.allowsHardDay(recoveryScore: 92, breakdown: strongBreakdown(), load: load))
        let weakSleep = RecoveryScoreCalculator.ScoreBreakdown(
            compositeScore: 92, tier: 3,
            factors: [
                .init(label: "HRV", detail: "", score: 98, weight: 0.9, impact: .positive),
                .init(label: "Sleep", detail: "", score: 55, weight: 0.1, impact: .negative)
            ],
            penalties: []
        )
        XCTAssertFalse(TrainingAdviceGate.allowsHardDay(recoveryScore: 92, breakdown: weakSleep, load: load))
    }

    /// The score detail goes by the live load, as Morning Results does.
    func testTheScoreDetailLetsTodaysTrainingAbsorb() {
        let today = night(endingDaysAgo: 0, frozen: clear)
        var trained = liveLoad(acwr: 1.0)
        trained.trainedSinceReading = true
        let view = RecoveryScoreDetailView(
            session: today, result: Self.emptyResult, recentSessions: [], baselineStats: nil, totalSessionCount: 20, liveLoad: trained
        )
        XCTAssertFalse(view.hardDayAllowed)
        XCTAssertEqual(view.buildActions().first, "Training since this morning's reading is still settling — let it absorb.")
    }
}

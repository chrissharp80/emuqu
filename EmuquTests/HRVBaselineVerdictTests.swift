@testable import Emuqu
import XCTest

/// Two classes of defect, tested across the surfaces that describe last
/// night's HRV against the baseline:
///
/// * a screen grading a value the score did not use: a reading the score left
///   out (`HRVDataQuality.scoresHRVAtBaseline`, `.insufficient` / `.preSleep`)
///   is named as not used, with the reason, and never called above or below
///   the baseline;
/// * two surfaces classifying the same value with different thresholds: every
///   above / within / below call is the score's own band
///   (`RecoveryScoreCalculator.hrvBaselineBand`), drawn in the user's own
///   night-to-night spread, never a fixed percentage.
///
/// The two users: a steady one whose spread sits at the floor (ln SD 0.10),
/// 9 % below the baseline, which the score marks down; and a variable one
/// (ln SD 0.35), 12 % below, which the score reads as at the baseline.
@MainActor
final class HRVBaselineVerdictTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        pinEnglishLanguage()
    }

    private let baseline = 50.0
    private let steadyNineBelow = 45.5
    private let variableTwelveBelow = 44.0

    private var steady: BaselineTracker.RecoveryBaselineStats { stats(lnSD: BaselineConstants.lnRmssdSDFloor) }
    private var variable: BaselineTracker.RecoveryBaselineStats { stats(lnSD: 0.35) }

    // MARK: - The rule

    /// The band is the score's: below exactly when the HRV base score falls
    /// under its at-baseline value, above exactly when it rises over it.
    func testBandIsWhereTheScoresHRVBaseScoreLeavesItsBaselineValue() {
        let atBaseline = RecoveryScoreCalculator.zToRecoveryScore(0)
        for step in -70 ... 40 {
            let z = Double(step) * 0.05
            let score = RecoveryScoreCalculator.zToRecoveryScore(z)
            let expected: HRVBaselineBand = score > atBaseline ? .above : (score < atBaseline ? .below : .within)
            XCTAssertEqual(RecoveryScoreCalculator.hrvBaselineBand(z: z), expected, "z \(z)")
        }
    }

    func testSteadyUserNineBelowIsBelowTheBandAndTheScoreMarksItDown() throws {
        XCTAssertEqual(RecoveryScoreCalculator.hrvBaselineBand(rmssd: steadyNineBelow, stats: steady), .below)
        let z = try XCTUnwrap(RecoveryScoreCalculator.hrvBaselineZ(rmssd: steadyNineBelow, lnMean: log(baseline), lnSD: steady.lnRmssdSD))
        XCTAssertLessThan(RecoveryScoreCalculator.zToRecoveryScore(z), RecoveryScoreCalculator.zToRecoveryScore(0))
    }

    func testVariableUserTwelveBelowIsWithinTheBandAndTheScoreReadsItAtBaseline() throws {
        XCTAssertEqual(RecoveryScoreCalculator.hrvBaselineBand(rmssd: variableTwelveBelow, stats: variable), .within)
        let z = try XCTUnwrap(RecoveryScoreCalculator.hrvBaselineZ(rmssd: variableTwelveBelow, lnMean: log(baseline), lnSD: variable.lnRmssdSD))
        XCTAssertEqual(RecoveryScoreCalculator.zToRecoveryScore(z), RecoveryScoreCalculator.zToRecoveryScore(0))
    }

    /// The screens' predicate is the scorer's: the acceptance decision's
    /// `useBaselineHRV` and the stored session's flag agree for every quality.
    func testTheScreensReadTheScorersRuleForEveryQuality() {
        for quality in HRVDataQuality.allCases {
            XCTAssertEqual(
                HRVDataQuality.scoresHRVAtBaseline(quality),
                SessionAcceptanceService.HRVQualityDecision(dataQuality: quality).useBaselineHRV, "\(quality)"
            )
            XCTAssertEqual(night(rmssd: 40, quality: quality).scoresHRVAtBaseline, HRVDataQuality.scoresHRVAtBaseline(quality))
        }
        XCTAssertFalse(HRVDataQuality.scoresHRVAtBaseline(nil), "a legacy unrated reading is scored")
        XCTAssertEqual(HRVReadingSetAside(.insufficient), .tooShortOrNoisy)
        XCTAssertEqual(HRVReadingSetAside(.preSleep), .beforeSleep)
        XCTAssertNil(HRVReadingSetAside(.good))
        XCTAssertNil(HRVReadingSetAside.replacedByBaseline(.preSleep, baselineKnown: false), "no baseline: used as recorded")
    }

    // MARK: - Recovery score detail

    func testDetailCallsTheSteadyUserNineBelowBelowBaseline() {
        let view = detail(rmssd: steadyNineBelow, stats: steady)
        XCTAssertEqual(view.hrvExplanation()?.title, "Below your baseline")
        XCTAssertTrue(view.goodDayActions(load: view.adviceLoad).contains { $0.contains("under your baseline") })
    }

    func testDetailCallsTheVariableUserTwelveBelowWithinTheUsualRange() {
        let view = detail(rmssd: variableTwelveBelow, stats: variable)
        XCTAssertEqual(view.hrvExplanation()?.title, "Within your usual range")
        XCTAssertFalse(view.goodDayActions(load: view.adviceLoad).contains { $0.contains("under your baseline") })
    }

    func testDetailNeverGradesAReadingTheScoreLeftOut() {
        for (quality, reason) in [(HRVDataQuality.insufficient, "too short or too noisy"), (.preSleep, "before you fell asleep")] {
            let view = detail(rmssd: 30, stats: steady, quality: quality)
            let card = view.hrvExplanation()
            XCTAssertEqual(card?.title, "HRV reading not used", "\(quality)")
            XCTAssertTrue(card?.body.contains(reason) ?? false, card?.body ?? "")
            XCTAssertTrue(card?.body.contains("set the HRV part at your baseline") ?? false, card?.body ?? "")
            XCTAssertNil(view.hrvPercentVsBaseline)
            XCTAssertNil(view.hrvBand)
            XCTAssertNil(view.deltaText)
            XCTAssertEqual(view.hrvFinding(), "HRV 30 ms, not used for the score")
            XCTAssertFalse(view.goodDayActions(load: view.adviceLoad).contains { $0.contains("under your baseline") })
        }
    }

    /// The control: the same 30 ms on a night the score used is graded.
    func testDetailGradesTheSameReadingWhenTheScoreUsedIt() {
        let view = detail(rmssd: 30, stats: steady, quality: .good)
        XCTAssertEqual(view.hrvExplanation()?.title, "Below your baseline")
        XCTAssertNotNil(view.deltaText)
    }

    func testBannerSaysWhatTheScoreDidWithALeftOutReading() {
        XCTAssertTrue(ScoreBreakdownCopy.setAsideSentence(.tooShortOrNoisy, baselineKnown: true).contains("set the HRV part at your baseline"))
        XCTAssertTrue(ScoreBreakdownCopy.setAsideSentence(.beforeSleep, baselineKnown: true).contains("before you fell asleep"))
        XCTAssertTrue(ScoreBreakdownCopy.setAsideSentence(.beforeSleep, baselineKnown: false).contains("used it as recorded"))
        XCTAssertFalse(ScoreBreakdownCopy.setAsideSentence(.tooShortOrNoisy, baselineKnown: true).contains("partial data"))
    }

    // MARK: - The tiers the cards, the HRV screens and the PDF show

    func testTierLabelsFollowTheBand() {
        XCTAssertEqual(AnalysisSummaryGenerator.personalCategory(rmssd: steadyNineBelow, stats: steady), .fair)
        XCTAssertEqual(AnalysisSummaryGenerator.personalCategory(rmssd: variableTwelveBelow, stats: variable), .good)
        XCTAssertEqual(HRVDetailV2View.HRVVerdict.from(rmssd: steadyNineBelow, mean: log(baseline), sd: steady.lnRmssdSD), .fair)
        XCTAssertEqual(HRVDetailV2View.HRVVerdict.from(rmssd: variableTwelveBelow, mean: log(baseline), sd: variable.lnRmssdSD), .good)
    }

    func testTrendRowVerdictFollowsTheBand() {
        XCTAssertNil(SessionHRVDetailView.trendVerdict(pctChange: -12, higherIsBetter: true, band: .within))
        XCTAssertEqual(SessionHRVDetailView.trendVerdict(pctChange: -9, higherIsBetter: true, band: .below), false)
        XCTAssertEqual(SessionHRVDetailView.trendVerdict(pctChange: -9, higherIsBetter: true, band: nil), false)
    }

    // MARK: - Summary (Morning Results, PDF, Flo's context)

    func testSummaryCallsTheSteadyUserNineBelowBelowBaseline() {
        let summary = generator(rmssd: steadyNineBelow, stats: steady).generate()
        XCTAssertTrue(summary.keyFindings.contains { $0.contains("below your recent baseline") }, "\(summary.keyFindings)")
        XCTAssertFalse(summary.trendInsight.contains("consistent with your recent average"), summary.trendInsight)
    }

    func testSummaryCallsTheVariableUserTwelveBelowConsistent() {
        let summary = generator(rmssd: variableTwelveBelow, stats: variable).generate()
        XCTAssertFalse(summary.keyFindings.contains { $0.contains("below your recent baseline") }, "\(summary.keyFindings)")
        XCTAssertTrue(summary.trendInsight.contains("consistent with your recent average"), summary.trendInsight)
    }

    func testSummaryNeverGradesAReadingTheScoreLeftOut() {
        let summary = generator(rmssd: 30, stats: steady, quality: .preSleep).generate()
        let sentence = ScoreBreakdownCopy.setAsideSentence(.beforeSleep, baselineKnown: true)
        XCTAssertEqual(summary.analysisExplanation, sentence)
        XCTAssertEqual(summary.keyFindings.first, sentence)
        XCTAssertTrue(summary.trendInsight.contains(sentence), summary.trendInsight)
        XCTAssertTrue(summary.probableCauses.isEmpty)
        let graded = (summary.keyFindings + [summary.trendInsight]).filter {
            $0.contains("recent baseline") || $0.contains("your average") || $0.contains("reduced HRV")
        }
        XCTAssertTrue(graded.isEmpty, "\(graded)")
    }

    // MARK: - Fixtures

    private func stats(lnSD: Double) -> BaselineTracker.RecoveryBaselineStats {
        BaselineTracker.RecoveryBaselineStats(
            lnRmssdMean: log(baseline), lnRmssdSD: lnSD, lnRmssdCV7Day: nil,
            meanHRBaseline: 54, meanHRSD: 3, daysInWindow: 30
        )
    }

    private func detail(
        rmssd: Double, stats: BaselineTracker.RecoveryBaselineStats, quality: HRVDataQuality = .good
    ) -> RecoveryScoreDetailView {
        var session = night(rmssd: rmssd, quality: quality)
        session.recoveryScore = 8.0
        return RecoveryScoreDetailView(
            session: session, result: reading(rmssd: rmssd),
            recentSessions: [], baselineStats: stats, totalSessionCount: 30
        )
    }

    private func generator(
        rmssd: Double, stats: BaselineTracker.RecoveryBaselineStats, quality: HRVDataQuality = .good
    ) -> AnalysisSummaryGenerator {
        var session = night(rmssd: rmssd, quality: quality)
        session.recoveryScore = 8.0
        let earlier = (1 ... 5).map { night(rmssd: baseline, quality: .good, daysAgo: Double($0)) }
        return AnalysisSummaryGenerator(
            result: reading(rmssd: rmssd), session: session, recentSessions: earlier,
            sleep: AnalysisSleepInput(
                totalSleepMinutes: 330, inBedMinutes: 360, deepSleepMinutes: 60,
                remSleepMinutes: 70, awakeMinutes: 20, sleepEfficiency: 92
            ),
            canonicalBaselineRMSSD: exp(stats.lnRmssdMean), canonicalBaselineHR: stats.meanHRBaseline,
            canonicalBaselineLnSD: stats.lnRmssdSD
        )
    }

    private func night(rmssd: Double, quality: HRVDataQuality, daysAgo: Double = 0) -> HRVSession {
        let start = Date().addingTimeInterval(-daysAgo * 86_400 - 8 * 3_600)
        var session = HRVSession(
            id: UUID(), startDate: start, endDate: start.addingTimeInterval(8 * 3_600),
            state: .complete, sessionType: .overnight, rrSeries: nil,
            analysisResult: reading(rmssd: rmssd), artifactFlags: nil
        )
        session.hrvDataQuality = quality
        return session
    }

    private func reading(rmssd: Double) -> HRVAnalysisResult {
        var result = HRVAnalysisResult(
            windowStart: 100, windowEnd: 400,
            timeDomain: TimeDomainMetrics(
                meanRR: 1_100, sdnn: rmssd * 1.2, rmssd: rmssd, pnn50: 35,
                sdsd: rmssd * 0.95, meanHR: 54, sdHR: 3, triangularIndex: 12
            ),
            frequencyDomain: FrequencyDomainMetrics(vlf: 500, lf: 800, hf: 667, lfHfRatio: 1.2, totalPower: 2_100),
            nonlinear: NonlinearMetrics(
                sd1: 32, sd2: 48, sd1Sd2Ratio: 0.67, sampleEntropy: 1.5,
                approxEntropy: 1.2, dfaAlpha1: 0.95, dfaAlpha2: 0.85, dfaAlpha1R2: 0.95
            ),
            ansMetrics: ANSMetrics(
                stressIndex: 80, pnsIndex: 1.5, snsIndex: -0.5, readinessScore: 8,
                respirationRate: 14, nocturnalHRDip: 12, daytimeRestingHR: 62, nocturnalMedianHR: 54
            ),
            artifactPercentage: 2, cleanBeatCount: 290, analysisDate: Date()
        )
        result.isConsolidated = true
        result.isOrganizedRecovery = true
        result.windowHRStability = 0.04
        return result
    }
}

@testable import Emuqu
import Foundation
import PDFKit
import XCTest

/// The recovery report's methodology page: the night's RMSSD spread, the
/// lines it states for a night, and that the page is the PDF's last.
final class RecoveryReportMethodologyTests: XCTestCase {
    // MARK: - Overnight distribution

    private func samples(_ values: [Double], startMs: Int64 = 0, stepMs: Int64 = 1_000) -> [OvernightPeakHRV.Sample] {
        values.enumerated().map { i, rmssd in
            OvernightPeakHRV.Sample(index: i * 30, rmssd: rmssd, timeMs: startMs + Int64(i) * stepMs)
        }
    }

    func testDistributionReadsTheSamplesInsideTheSleepPeriod() throws {
        // Samples at 0…8 s; the sleep period covers 2…6 s, so 10, 20, 90 and
        // 95 fall outside it and only 30, 40, 50, 60, 70 count.
        let night = samples([10, 20, 30, 40, 50, 60, 70, 90, 95].map(Double.init))
        let distribution = try XCTUnwrap(OvernightHRVDistribution.rmssdSpreadAcrossSleep(from: night, sleepWindowMs: (2_000, 6_000)))
        XCTAssertEqual(distribution.rmssdWindowCount, 5)
        XCTAssertEqual(distribution.medianRMSSD, 50)
        XCTAssertEqual(distribution.lowerQuartileRMSSD, 40)
        XCTAssertEqual(distribution.upperQuartileRMSSD, 60)
        XCTAssertEqual(distribution.highestRMSSD, 70)
    }

    func testQuartilesInterpolateBetweenRanks() {
        XCTAssertEqual(OvernightHRVDistribution.interpolatedQuantile([10, 20, 30, 40], 0.25), 17.5, accuracy: 1e-9)
        XCTAssertEqual(OvernightHRVDistribution.interpolatedQuantile([10, 20, 30, 40], 0.5), 25, accuracy: 1e-9)
    }

    func testPercentBelowCountsStrictlyLowerWindows() throws {
        let distribution = try XCTUnwrap(OvernightHRVDistribution.rmssdSpreadAcrossSleep(from: samples([10, 20, 30, 40]), sleepWindowMs: (0, 10_000)))
        XCTAssertEqual(distribution.percentOfWindowsBelow(35), 75)
        XCTAssertEqual(distribution.percentOfWindowsBelow(10), 0)
        XCTAssertEqual(distribution.percentOfWindowsBelow(41), 100)
    }

    func testTooFewWindowsGiveNoDistribution() {
        XCTAssertNil(OvernightHRVDistribution.rmssdSpreadAcrossSleep(from: samples([30, 40, 50]), sleepWindowMs: (0, 10_000)))
    }

    // MARK: - Lines

    private var baseline: BaselineTracker.RecoveryBaselineStats {
        BaselineTracker.RecoveryBaselineStats(
            lnRmssdMean: log(54.0), lnRmssdSD: 0.2, lnRmssdCV7Day: 6.0,
            meanHRBaseline: 55, meanHRSD: 3, daysInWindow: 30
        )
    }

    private func breakdown(tier: Int, version: String = ScoringVersion.current) -> RecoveryScoreCalculator.ScoreBreakdown {
        let hrv = ScoreFactorFacts(hrv: ScoreFactorFacts.HRV(rmssd: 43, z: -1.14, baseScore: 60, adjustments: []))
        let factor = RecoveryScoreCalculator.ScoreFactor(label: "HRV", detail: "", score: 60, weight: 0.6, impact: .neutral, facts: hrv)
        return RecoveryScoreCalculator.ScoreBreakdown(
            compositeScore: 74, tier: tier, factors: [factor], penalties: [], scoringVersion: version
        )
    }

    private func inputs(
        breakdown: RecoveryScoreCalculator.ScoreBreakdown?,
        advice: TrainingAdviceGate.Assessment = .clear,
        baseline: BaselineTracker.RecoveryBaselineStats? = nil
    ) -> RecoveryReportMethodology.MethodologyInputs {
        RecoveryReportMethodology.MethodologyInputs(
            breakdown: breakdown, loadAdvice: advice, windowReason: nil, windowRMSSD: nil,
            distribution: nil, baseline: baseline, sleepTargetHours: 8
        )
    }

    private func text(_ sections: [RecoveryReportMethodology.MethodologySection]) -> String {
        sections.flatMap { [$0.sectionHeading] + $0.sectionLines }.joined(separator: "\n")
    }

    func testTheTierLineSaysItNamesInputsNotRecovery() {
        let page = text(RecoveryReportMethodology.sections(inputs(breakdown: breakdown(tier: 3))))
        XCTAssertTrue(page.contains("This night: Tier 3. The tier says which inputs were available, not how well you recovered."), page)
        XCTAssertTrue(page.contains("Tier 3: HRV, sleep and vitals, weighted 60/25/15, or 80/20/0"), page)
    }

    func testTheSleepLengthLinesNameTheTargetAndTheCap() {
        let page = RecoveryReportMethodology.sleepLength(targetHours: 6).sectionLines.joined(separator: "\n")
        XCTAssertTrue(page.contains("6.0 h now"), page)
        XCTAssertTrue(page.contains("Below 85% of the target the sleep score is capped: at most 90 at 85%, falling to 60 with no sleep."), page)
    }

    func testTheWindowLinesSayTheBaselineUsesTheSameWindows() {
        let page = RecoveryReportMethodology.analysisWindow(nil).sectionLines.joined(separator: "\n")
        XCTAssertTrue(page.contains("Your baseline is built from each night's analysis window"), page)
    }

    func testTheNightKeepsTheVersionItWasScoredWith() {
        let lines = RecoveryReportMethodology.versionLines(breakdown(tier: 2, version: "v3.10.oct2026"))
        XCTAssertEqual(lines.first, "Scoring algorithm: v3.10.oct2026.")
        XCTAssertEqual(lines.count, 2, "a night scored by an older algorithm names this build's too")
        XCTAssertEqual(RecoveryReportMethodology.versionLines(breakdown(tier: 2)).count, 1)
    }

    func testTheBaselineLinesQuoteTheStatsAndTheScoredZ() {
        let section = RecoveryReportMethodology.baseline(baseline, hrv: RecoveryReportMethodology.hrvFacts(breakdown(tier: 3)))
        let page = section.sectionLines.joined(separator: "\n")
        XCTAssertTrue(page.contains("30 nights in the baseline"), page)
        XCTAssertTrue(page.contains("Full algorithm"), page)
        XCTAssertTrue(page.contains("geometric mean 54.0 ms"), page)
        XCTAssertTrue(page.contains("43.0 ms is z = -1.14"), page)
    }

    func testAnEasierDayNamesItsLoadReason() {
        let advice = TrainingAdviceGate.Assessment(level: .easier, reasons: [.heavyFatigue])
        let lines = RecoveryReportMethodology.trainingAdvice(advice).sectionLines
        XCTAssertTrue(lines.contains("This night: an easier session."), lines.joined(separator: "\n"))
        XCTAssertTrue(lines.contains("Carrying significant fatigue — consider a lighter session"), lines.joined(separator: "\n"))
    }

    func testEveryEvidenceEntryIsListedWithItsStatus() {
        let lines = RecoveryReportMethodology.evidence().sectionLines
        for entry in ReportEvidenceRegister.recoveryReport {
            XCTAssertTrue(lines.contains("\(entry.id): \(entry.status.rawValue)"), entry.id)
        }
    }

    // MARK: - The page in the PDF

    func testTheMethodologyPageIsTheReportsLast() throws {
        let generator = PDFReportGenerator(settingsProvider: { UserSettings() })
        let session = HRVSession(
            id: UUID(),
            startDate: Date(timeIntervalSince1970: 1_700_000_000),
            endDate: Date(timeIntervalSince1970: 1_700_028_800),
            state: .complete,
            sessionType: .overnight,
            rrSeries: nil,
            analysisResult: HRVAnalysisResult(
                windowStart: 0, windowEnd: 600_000,
                timeDomain: TimeDomainMetrics(meanRR: 1_000, sdnn: 54, rmssd: 45, pnn50: 20, sdsd: 43, meanHR: 60, sdHR: 3, triangularIndex: 12),
                frequencyDomain: FrequencyDomainMetrics(vlf: 500, lf: 800, hf: 700, lfHfRatio: 1.14, totalPower: 2_000),
                nonlinear: NonlinearMetrics(sd1: 32, sd2: 48, sd1Sd2Ratio: 0.67, sampleEntropy: 1.5, approxEntropy: 1.2, dfaAlpha1: 0.95, dfaAlpha2: 0.85, dfaAlpha1R2: 0.95),
                ansMetrics: nil,
                artifactPercentage: 3, cleanBeatCount: 590,
                analysisDate: Date(timeIntervalSince1970: 1_700_010_000)
            ),
            artifactFlags: nil
        )
        let data = try XCTUnwrap(generator.generateReport(
            for: session, scoreBreakdown: breakdown(tier: 3), baselineStats: baseline, style: .summary, sections: .summaryPreset
        ))
        let document = try XCTUnwrap(PDFDocument(data: data))
        // The page may run to a second sheet; its last section, Documentation,
        // ends the report either way.
        let last = try XCTUnwrap(document.page(at: document.pageCount - 1)?.string)
        XCTAssertTrue(last.contains("Science register:"), last)
        let whole = try XCTUnwrap(document.string)
        XCTAssertTrue(whole.contains("How This Report Was Calculated"))
        XCTAssertTrue(whole.contains("hrv-time-domain-arithmetic: validated"))
    }
}

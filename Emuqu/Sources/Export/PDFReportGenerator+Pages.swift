import Foundation
import PDFKit
import UIKit

// The page-drawing helpers. Members are internal rather than `private` because
// Swift's `private` does not reach across files.

extension PDFReportGenerator {
    // MARK: - Page Drawing Helpers

    /// Draw Page 1: header, summary card, optional sections, tags, and footer
    @discardableResult
    func drawPage1_SummaryAndMetrics(
        _ inputs: ReportInputs,
        pageNumber: inout Int,
        in context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) -> CGFloat {
        PDFReadingDirection.beginPage(context)
        var y = sections.drawHeader(session: inputs.session, result: inputs.result, in: context, pageRect: pageRect)
        y = sections.drawSummaryCard(
            result: inputs.result,
            ans: inputs.result.ansMetrics,
            compositeScore: inputs.compositeRecoveryScore,
            rating: summaryHRVRating(inputs),
            yPosition: y,
            in: context,
            pageRect: pageRect
        )
        y = drawPage1Sections(inputs, y: y, pageNumber: &pageNumber, in: context, pageRect: pageRect)
        y = drawPage1Tail(inputs, y: y, pageNumber: &pageNumber, in: context, pageRect: pageRect)
        sections.drawFooter(pageNumber: pageNumber, in: context, pageRect: pageRect)
        pageNumber += 1
        return y
    }

    /// The summary hero's rating: against the score's baseline on the score's
    /// own bands, and not graded when the score replaced the reading with the
    /// baseline.
    func summaryHRVRating(_ inputs: ReportInputs) -> ReportSectionRenderer.HeroHRVRating {
        let replaced = HRVReadingSetAside.replacedByBaseline(
            inputs.session.hrvDataQuality, baselineKnown: inputs.baselineStats != nil
        )
        return sections.heroHRVRating(
            inputs.result.timeDomain.rmssd, baselineStats: inputs.baselineStats, replacedByBaseline: replaced != nil
        )
    }

    /// The optional stat sections, each drawn only when its data exists and the
    /// caller asked for it. Each starts a new page first when its full height
    /// (heading included) would run past the bottom limit.
    func drawPage1Sections(
        _ inputs: ReportInputs,
        y: CGFloat,
        pageNumber: inout Int,
        in context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) -> CGFloat {
        var y = drawOvernightStatsIfAvailable(inputs, y: y, pageNumber: &pageNumber, in: context, pageRect: pageRect)
        if inputs.sections.contains(.sleep), let sleep = inputs.sleepData, sleep.totalSleepMinutes > 0 {
            let stages = sleep.deepSleepMinutes != nil || sleep.remSleepMinutes != nil
            y = sections.ensureSpace(needed: stages ? 130 : 86, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
            y = drawSleepAnalysisSection(sleep: sleep, yPosition: y, in: context, pageRect: pageRect)
        }
        if inputs.sections.contains(.trainingLoad), let training = inputs.trainingContext {
            y = sections.ensureSpace(needed: 86, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
            y = drawTrainingLoadSection(training: training, yPosition: y, in: context, pageRect: pageRect)
        }
        if inputs.sections.contains(.vitals), let vitalsData = inputs.vitals, vitalsData.hasAnyData {
            y = sections.ensureSpace(needed: 86, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
            y = drawVitalsSection(vitals: vitalsData, yPosition: y, in: context, pageRect: pageRect)
        }
        return drawScoreBreakdownIfSelected(inputs, y: y, pageNumber: &pageNumber, in: context, pageRect: pageRect)
    }

    /// The score breakdown, on a new page when its measured height does not fit.
    func drawScoreBreakdownIfSelected(
        _ inputs: ReportInputs,
        y: CGFloat,
        pageNumber: inout Int,
        in context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) -> CGFloat {
        guard inputs.sections.contains(.scoreBreakdown), let breakdown = inputs.scoreBreakdown else { return y }
        let loadLevel = adviceLoadLevel(inputs)
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let needed = sections.scoreBreakdownHeight(breakdown: breakdown, loadLevel: loadLevel, contentWidth: contentWidth)
        let top = sections.ensureSpace(needed: needed, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        return sections.drawScoreBreakdownSection(breakdown: breakdown, loadLevel: loadLevel, yPosition: top, in: context, pageRect: pageRect)
    }

    /// The advice gate's read of the report's training load: today's live
    /// load when the caller captured one for today's session, else the
    /// session's frozen load — what MorningResultsViewModel.adviceLoadLevel
    /// and the report's steps read, so the breakdown message reads the same.
    func adviceLoadLevel(_ inputs: ReportInputs) -> TrainingAdviceGate.LoadLevel {
        TrainingAdviceGate.level(.preferring(live: inputs.adviceLiveLoad, frozen: inputs.frozenTrainingContext))
    }

    /// Sleep, nadir and peak HRV — only meaningful with a raw RR series. The
    /// section is 135 pt (heading, card, gap); a new page starts first when
    /// that does not fit.
    func drawOvernightStatsIfAvailable(
        _ inputs: ReportInputs,
        y: CGFloat,
        pageNumber: inout Int,
        in context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) -> CGFloat {
        guard inputs.sections.contains(.overnightStats), inputs.hasRawData, let series = inputs.series else { return y }
        let top = sections.ensureSpace(needed: 135, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        return overnight.drawOvernightStatsSection(inputs, series: series, yPosition: top, pageRect: pageRect)
    }

    /// Detailed tables, tags/notes, and the imported-data caveat.
    func drawPage1Tail(
        _ inputs: ReportInputs,
        y: CGFloat,
        pageNumber: inout Int,
        in context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) -> CGFloat {
        var y = y
        if inputs.style == .comprehensive, inputs.sections.contains(.deepDive) {
            y = drawDetailedMetricTables(
                result: inputs.result,
                yPosition: y,
                pageNumber: &pageNumber,
                in: context,
                pageRect: pageRect
            )
        }
        y = drawTagsAndNotesIfAny(inputs.session, y: y, pageNumber: &pageNumber, in: context, pageRect: pageRect)
        if !inputs.hasRawData {
            let needed = importedDataNoteHeight(session: inputs.session, pageRect: pageRect)
            y = sections.ensureSpace(needed: needed, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
            y = drawImportedDataNote(yPosition: y, session: inputs.session, in: context, pageRect: pageRect)
        }
        return y
    }

    /// Tags and notes, when the session has tags or a non-empty note: room for
    /// the heading and a row of tags plus the whole note (up to one page body)
    /// is made first.
    func drawTagsAndNotesIfAny(
        _ session: HRVSession,
        y: CGFloat,
        pageNumber: inout Int,
        in context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) -> CGFloat {
        guard !session.tags.isEmpty || !(session.notes ?? "").isEmpty else { return y }
        let pageBody = pageRect.height - config.margins.top - config.margins.bottom - 70
        let notesHeight = min(overnight.sessionNotesHeight(session: session, pageRect: pageRect), pageBody)
        let top = sections.ensureSpace(needed: 50 + notesHeight, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        return overnight.drawTagsAndNotesSection(session: session, yPosition: top, in: context, pageRect: pageRect)
    }

    /// Draw detailed metric tables (time domain, frequency domain, nonlinear, ANS)
    func drawDetailedMetricTables(
        result: HRVAnalysisResult, yPosition: CGFloat, pageNumber: inout Int,
        in context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) -> CGFloat {
        var y = sections.ensureSpace(needed: 60, y: yPosition, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        y = sections.drawTimeDomainSection(result, yPosition: y, in: context, pageRect: pageRect)

        if let fd = result.frequencyDomain {
            y = sections.ensureSpace(needed: 60, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
            y = sections.drawFrequencyDomainSection(fd, yPosition: y, in: context, pageRect: pageRect)
        }

        y = sections.ensureSpace(needed: 60, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        y = sections.drawNonlinearSection(result, yPosition: y, in: context, pageRect: pageRect)

        if let ans = result.ansMetrics {
            y = sections.ensureSpace(needed: 60, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
            y = sections.drawANSSection(ans, yPosition: y, in: context, pageRect: pageRect)
        }

        return y
    }

    /// Draw Page 2: visualizations (overnight HR chart, Poincare, PSD, tachogram)
    /// for the report's RR series. The six blocks are taller together than one
    /// page, so each after the first makes room for its own height first
    /// (`ensureSpace`) and continues on a new page when it would reach the
    /// footer.
    @discardableResult
    func drawPage2_Visualizations(
        _ inputs: ReportInputs,
        series: RRSeries,
        pageNumber: inout Int,
        in context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) -> CGFloat {
        PDFReadingDirection.beginPage(context)
        var y = config.margins.top
        y = overnight.drawOvernightHRChart(series: series, result: inputs.result, yPosition: y, in: context, pageRect: pageRect)
        y = sections.ensureSpace(needed: 220, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        y = sections.drawPoincarePlot(series: series, flags: inputs.artifactFlags, result: inputs.result, yPosition: y, in: context, pageRect: pageRect)

        if let fd = inputs.result.frequencyDomain {
            let window = inputs.result.windowStart ..< max(inputs.result.windowStart, inputs.result.windowEnd)
            y = sections.ensureSpace(needed: 150, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
            y = sections.drawPSDGraph(series: series, flags: inputs.artifactFlags, fd: fd, window: window, yPosition: y, in: context, pageRect: pageRect)
        }

        y = sections.ensureSpace(needed: 115, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        y = sections.drawTachogram(series: series, flags: inputs.artifactFlags, result: inputs.result, yPosition: y, in: context, pageRect: pageRect)
        y = drawQualityAndWindow(inputs, series: series, y: y, pageNumber: &pageNumber, in: context, pageRect: pageRect)
        sections.drawFooter(pageNumber: pageNumber, in: context, pageRect: pageRect)
        pageNumber += 1
        return y
    }

    /// The Data Quality block and, when the result has window info, the
    /// Analysis Window card, each after making room for its height.
    private func drawQualityAndWindow(
        _ inputs: ReportInputs, series: RRSeries, y: CGFloat, pageNumber: inout Int,
        in context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) -> CGFloat {
        var y = sections.ensureSpace(needed: 78, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        y = sections.drawQualitySection(inputs.result, session: inputs.session, yPosition: y, in: context, pageRect: pageRect)
        guard inputs.result.windowStartMs != nil || inputs.result.windowSelectionReason != nil else { return y }
        y = sections.ensureSpace(needed: 100, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        return sections.drawWindowSelectionSection(result: inputs.result, series: series, yPosition: y, in: context, pageRect: pageRect)
    }

    /// Draw deep-dive analysis pages and analysis summary
    func drawDeepDivePages(
        _ inputs: ReportInputs,
        pageNumber: inout Int,
        in context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) {
        PDFReadingDirection.beginPage(context)
        var y = deepDive.drawDeepHRVAnalysis(
            result: inputs.result,
            session: inputs.session,
            recentSessions: inputs.recentSessions,
            pageNumber: &pageNumber,
            yPosition: config.margins.top,
            in: context,
            pageRect: pageRect
        )
        y = drawDeepSleepIfAvailable(inputs, y: y, pageNumber: &pageNumber, in: context, pageRect: pageRect)
        y = drawDeepTrainingAndVitals(inputs, y: y, pageNumber: &pageNumber, in: context, pageRect: pageRect)
        _ = y
        sections.drawFooter(pageNumber: pageNumber, in: context, pageRect: pageRect)
        pageNumber += 1
        drawAnalysisSummaryPage(inputs, pageNumber: pageNumber, in: context, pageRect: pageRect)
    }

    /// Each deep-dive block honours its own section switch too: turning off
    /// Recovery Vitals before sending the report to a coach must keep the
    /// vitals analysis out of the deep dive as well.
    func drawDeepTrainingAndVitals(
        _ inputs: ReportInputs,
        y: CGFloat,
        pageNumber: inout Int,
        in context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) -> CGFloat {
        var y = y
        if inputs.sections.contains(.trainingLoad), let training = inputs.trainingContext {
            y = sections.ensureSpace(needed: 100, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
            y = deepDive.drawDeepTrainingAnalysis(training: training, pageNumber: &pageNumber, yPosition: y, in: context, pageRect: pageRect)
        }

        if inputs.sections.contains(.vitals), let vitalsData = inputs.vitals, vitalsData.hasAnyData {
            y = sections.ensureSpace(needed: 100, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
            y = deepDive.drawDeepVitalsAnalysis(vitals: vitalsData, pageNumber: &pageNumber, yPosition: y, in: context, pageRect: pageRect)
        }
        return y
    }

    func drawDeepSleepIfAvailable(
        _ inputs: ReportInputs,
        y: CGFloat,
        pageNumber: inout Int,
        in context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) -> CGFloat {
        guard inputs.sections.contains(.sleep), let sleep = inputs.sleepData, sleep.totalSleepMinutes > 0 else { return y }
        let y = sections.ensureSpace(needed: 100, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        return deepDive.drawDeepSleepAnalysis(
            sleep: sleep,
            sleepTrend: inputs.sleepTrend,
            pageNumber: &pageNumber,
            yPosition: y,
            in: context,
            pageRect: pageRect
        )
    }

    func drawAnalysisSummaryPage(
        _ inputs: ReportInputs,
        pageNumber: Int,
        in context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) {
        PDFReadingDirection.beginPage(context)
        var page = pageNumber
        _ = drawAnalysisSummarySection(inputs, yPosition: config.margins.top, pageNumber: &page, in: context, pageRect: pageRect)
        sections.drawFooter(pageNumber: page, in: context, pageRect: pageRect)
    }

    /// Generate and save PDF to temporary file, return URL
    /// - Parameters:
    ///   - session: The HRV session to generate a report for
    ///   - sleepData: HealthKit sleep data for accurate sleep reporting
    ///   - sleepTrend: Sleep trend data for context
    ///   - recentSessions: Recent sessions for trend comparison
    ///   - healthKitHR: HealthKit heart rate statistics (mean, min, max, nadir time) for accurate HR reporting
    ///   - vitals: Recovery vitals data for the report
    ///   - compositeRecoveryScore: Composite recovery score (0-100)
    func generateReportURL(
        for session: HRVSession,
        sleepData: SleepData? = nil,
        sleepTrend: SleepTrendData? = nil,
        recentSessions: [HRVSession] = [],
        healthKitHR: HeartRateStats? = nil,
        vitals: VitalsData? = nil,
        compositeRecoveryScore: Double? = nil,
        scoreBreakdown: RecoveryScoreCalculator.ScoreBreakdown? = nil,
        baselineStats: BaselineTracker.RecoveryBaselineStats? = nil,
        liveLoadSnapshot: TrainingLoadRegistry.TrainingLoad? = nil,
        style: ReportStyle = .comprehensive,
        sections: ReportSections = .all
    ) -> URL? {
        guard let data = generateReport(
            for: session,
            sleepData: sleepData,
            sleepTrend: sleepTrend,
            recentSessions: recentSessions,
            healthKitHR: healthKitHR,
            vitals: vitals,
            compositeRecoveryScore: compositeRecoveryScore,
            scoreBreakdown: scoreBreakdown,
            baselineStats: baselineStats,
            liveLoadSnapshot: liveLoadSnapshot,
            style: style,
            sections: sections
        ) else { return nil }
        return writeReport(data, for: session)
    }

    /// Writes the rendered PDF to a timestamped file in the export folder
    /// (`ExportFile`: atomic, complete file protection). Returns nil (and
    /// logs) rather than throwing, because every caller treats a failed export
    /// as "no share sheet" rather than an error to surface.
    func writeReport(_ data: Data, for session: HRVSession) -> URL? {
        // A machine stamp, the same in every locale and calendar.
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.calendar = Calendar(identifier: .gregorian)
        dateFormatter.dateFormat = "yyyyMMdd_HHmmss"
        let reportDate = session.endDate ?? session.startDate
        let filename = "Emuqu_Recovery_\(dateFormatter.string(from: reportDate)).pdf"
        do {
            return try ExportFile.write(data, named: filename)
        } catch {
            debugLog("[PDFReportGenerator] Failed to write PDF: \(error)")
            return nil
        }
    }
}

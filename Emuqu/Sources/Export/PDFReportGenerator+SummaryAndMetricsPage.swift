// Page 1: the header, the summary card, the sections the user picked
// (score breakdown, overnight stats, sleep, training load, vitals), tags and
// notes, and the detailed metric tables.

import Foundation
import PDFKit
import UIKit

extension PDFReportGenerator {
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
            y = drawTrainingLoadSection(training: training, moment: reportLoadMoment(live: inputs.adviceLiveLoad), yPosition: y, in: context, pageRect: pageRect)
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
        let advice = adviceAssessment(inputs)
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let needed = sections.scoreBreakdownHeight(breakdown: breakdown, advice: advice, contentWidth: contentWidth)
        let top = sections.ensureSpace(needed: needed, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        return sections.drawScoreBreakdownSection(breakdown: breakdown, advice: advice, yPosition: top, in: context, pageRect: pageRect)
    }

    /// The advice gate's read of the report's training load: today's live
    /// load when the caller captured one for today's session, else the
    /// session's frozen load — what MorningResultsViewModel.adviceAssessment
    /// and the report's steps read, so the breakdown message reads the same.
    func adviceAssessment(_ inputs: ReportInputs) -> TrainingAdviceGate.Assessment {
        TrainingAdviceGate.assess(.preferring(live: inputs.adviceLiveLoad, frozen: inputs.frozenTrainingContext))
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
}

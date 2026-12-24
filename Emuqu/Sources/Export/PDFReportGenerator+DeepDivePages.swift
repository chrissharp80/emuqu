// The comprehensive report's deep-dive pages (HRV, sleep, training load,
// vitals, each behind its own section switch) and the analysis summary page.

import Foundation
import PDFKit
import UIKit

extension PDFReportGenerator {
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
        drawAnalysisSummaryPage(inputs, pageNumber: &pageNumber, in: context, pageRect: pageRect)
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
            y = deepDive.drawDeepTrainingAnalysis(training: training, moment: reportLoadMoment(live: inputs.adviceLiveLoad), pageNumber: &pageNumber, yPosition: y, in: context, pageRect: pageRect)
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
        pageNumber: inout Int,
        in context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) {
        PDFReadingDirection.beginPage(context)
        _ = drawAnalysisSummarySection(inputs, yPosition: config.margins.top, pageNumber: &pageNumber, in: context, pageRect: pageRect)
        sections.drawFooter(pageNumber: pageNumber, in: context, pageRect: pageRect)
        pageNumber += 1
    }
}

// Rendering the report straight to a timestamped PDF file in the export
// folder, for the share sheet.

import Foundation
import PDFKit
import UIKit

extension PDFReportGenerator {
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

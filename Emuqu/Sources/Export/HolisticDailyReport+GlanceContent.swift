// What page 1 says: the morning-recovery and workout-output stat rows, and
// the loop paragraph and tomorrow's action from the shared analysis.

import CoreLocation
import Foundation
import PDFKit
import UIKit

extension HolisticDailyReport {
    /// The left "morning recovery" column, one stat per row.
    func morningRecoveryRows() -> [GlanceRow] {
        let bundle = LanguageManager.appBundle
        guard overnightSession != nil else {
            return [GlanceRow(String(localized: "Status", bundle: bundle), String(localized: "No morning data", bundle: bundle), String(localized: "Start an overnight session to enable the loop story.", bundle: bundle), config.amber)]
        }
        return [
            morningHRVRow(bundle: bundle),
            morningSleepRow(bundle: bundle),
            morningTrainingBalanceRow(bundle: bundle)
        ].compactMap { $0 }
    }

    func morningHRVRow(bundle: Bundle) -> GlanceRow? {
        guard let rmssd = overnightSession?.rmssd else { return nil }
        var sub: String?
        var subColor: UIColor?
        if analysis().overnightReplacedByBaseline != nil {
            sub = ScoreBreakdownCopy.setAsideLabel
            subColor = config.textSecondary
        } else if let pct = analysis().hrvPercentVsBaseline {
            let dir = pct >= 0 ? "+" : ""
            sub = String(localized: "\(dir)\(Int(pct.rounded()))% vs your recent baseline", bundle: bundle)
            // Coloured by the score's own band, not a fixed percentage.
            subColor = analysis().isRecoveryAboveBaseline
                ? config.sage : (analysis().isRecoveryBelowBaseline ? config.primary : config.textSecondary)
        }
        return GlanceRow(String(localized: "HRV (RMSSD)", bundle: bundle), "\(Int(rmssd.rounded())) ms", sub, subColor)
    }

    func morningSleepRow(bundle: Bundle) -> GlanceRow? {
        guard let sleep = overnightSession?.sleepSnapshot else { return nil }
        let total = sleep.nightSleepMinutes
        let dur = reportHoursMinutes(total)
        // Efficiency is already a 0-100 percentage; nil when the night's wake was not measured.
        let eff = if let efficiency = sleep.measuredSleepEfficiency {
            String(localized: "\(Int(efficiency.rounded()))% efficiency", bundle: bundle)
        } else {
            String(localized: "Efficiency not measured", bundle: bundle)
        }
        return GlanceRow(String(localized: "Sleep", bundle: bundle), dur, eff, config.textSecondary)
    }

    func morningTrainingBalanceRow(bundle: Bundle) -> GlanceRow? {
        guard let snap = trainingLoadForReport() else { return nil }
        let tsbStr = String(format: "%+.1f", locale: LanguageManager.appLocale, snap.tsb)
        let interp: String
        let interpColor: UIColor
        if snap.tsb > 5 {
            interp = String(localized: "Fresh — quality session ready", bundle: bundle); interpColor = config.sage
        } else if snap.tsb < TrainingAdviceGate.heavyFatigueTSB {
            // The advice gate's heavy-fatigue line, so page 1 never says "go
            // easy" while page 2's tier, read through the same gate, allows more.
            interp = String(localized: "Tired — go easy or rest", bundle: bundle); interpColor = config.primary
        } else {
            interp = String(localized: "Balanced load", bundle: bundle); interpColor = config.textSecondary
        }
        return GlanceRow(String(localized: "Form (TSB)", bundle: bundle), tsbStr, interp, interpColor)
    }

    /// The right "today's workout" column.
    func workoutOutputRows() -> [GlanceRow] {
        let bundle = LanguageManager.appBundle
        return [
            workoutSummaryRow(bundle: bundle),
            workoutInternalLoadRow(bundle: bundle),
            workoutTSSRow(bundle: bundle),
            workoutHRRRow(bundle: bundle)
        ].compactMap { $0 }
    }

    func workoutSummaryRow(bundle: Bundle) -> GlanceRow? {
        let meta = workoutSession.workoutMetadata
        let sport = meta?.sport.localizedName ?? String(localized: "Workout", bundle: bundle)
        let dist = meta?.distanceMeters.map { units.formatDistance(meters: $0) } ?? "—"
        let durSec = workoutSession.activeWorkoutSeconds ?? 0
        let durStr = formatDuration(Int(durSec))
        return GlanceRow(sport.uppercased(with: LanguageManager.appLocale), "\(dist) · \(durStr)", nil, nil)
    }

    func workoutInternalLoadRow(bundle: Bundle) -> GlanceRow? {
        let meta = workoutSession.workoutMetadata
        guard let trimp = meta?.luciaTRIMP else { return nil }
        let measured = analysis().workoutEffort
        let color = measured?.effort == .hard ? config.primary : config.sage
        return GlanceRow(String(localized: "Internal load", bundle: bundle), "TRIMP \(Int(trimp.rounded()))", measured?.label, color)
    }

    func workoutTSSRow(bundle: Bundle) -> GlanceRow? {
        let meta = workoutSession.workoutMetadata
        guard let hrTSS = meta?.hrTSS else { return nil }
        return GlanceRow("HRSS", "\(Int(hrTSS.rounded()))", String(localized: "1hr@LTHR = 100", bundle: bundle), config.textSecondary)
    }

    func workoutHRRRow(bundle: Bundle) -> GlanceRow? {
        let meta = workoutSession.workoutMetadata
        guard let one = meta?.hrrReadings(shownFrom: hrrBaseline)?.bestAtOneMinute else { return nil }
        let reading = hrrGlanceReading(one, bundle: bundle)
        return GlanceRow(String(localized: "1-min HRR", bundle: bundle), "−\(one.shownDrop) bpm", reading.text, reading.color)
    }

    /// The band a one-minute drop reads in, and its colour.
    private func hrrGlanceReading(_ one: HRRSample, bundle: Bundle) -> (text: String, color: UIColor) {
        // The bands below were set on the heart rate at Stop (register
        // `hrr-from-session-peak`).
        if one.measuredFrom == .peak {
            return (String(localized: "From peak heart rate, not graded", bundle: bundle), config.textSecondary)
        }
        if one.drop >= 18 { return (String(localized: "Strong vagal recovery", bundle: bundle), config.sage) }
        // The register's `hrr-12bpm-band` asks for the cut-off's original
        // context (Cole 1999, maximal testing) to be stated.
        if one.drop >= 12 {
            return (String(localized: "At or above 12 bpm (cut-off from maximal testing)", bundle: bundle), config.sage)
        }
        return (String(localized: "Below 12 bpm (cut-off from maximal testing)", bundle: bundle), config.amber)
    }

    /// Delegates to the shared analysis so the PDF and the Dashboard
    /// card render identical prose.
    func loopParagraph() -> String { analysis().loopParagraph }

    func tomorrowAction() -> String { analysis().tomorrowAction }
}

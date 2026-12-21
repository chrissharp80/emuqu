import Charts
import SwiftUI

/// Wording the detail screen picks from its inputs. Nothing here reads view
/// state.
@MainActor
enum RecoveryDetailCopy {
    /// The stored source tag (`DataSourceSummary.source`), not display text.
    static func dataSourceLabel(_ source: DataSource?) -> String {
        switch source {
        case .streaming?: String(localized: "Streaming", bundle: LanguageManager.appBundle)
        case .internal?: String(localized: "Strap recording", bundle: LanguageManager.appBundle)
        case .composite?: String(localized: "Merged", bundle: LanguageManager.appBundle)
        // Not shown raw: the tag is internal English text.
        case nil: String(localized: "Unknown", bundle: LanguageManager.appBundle)
        }
    }

    /// `ScoreDetailBuilder` labels factors with fixed English identifiers;
    /// these are their catalog names.
    static func factorName(_ label: String) -> String {
        switch label {
        case "HRV": String(localized: "HRV", bundle: LanguageManager.appBundle)
        case "Sleep": String(localized: "Sleep", bundle: LanguageManager.appBundle)
        case "Vitals": String(localized: "Vitals", bundle: LanguageManager.appBundle)
        case "Training Load": String(localized: "Training Load", bundle: LanguageManager.appBundle)
        default: label
        }
    }

    /// Names breathing and temperature as in range only when both were
    /// measured; the strap's heart rate alone makes the vitals non-empty.
    static func sleepHRAboveBaselineFormat(_ vitals: RecoveryVitals?) -> String {
        guard let v = vitals, v.respiratoryRate != nil, v.wristTemperature != nil else {
            return String(localized: "Overnight heart rate averaged %d bpm, %d above your usual.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Overnight heart rate averaged %d bpm, %d above your usual. Breathing and temperature are in range, so this is the one vital out of line tonight.", bundle: LanguageManager.appBundle)
    }

    /// The HRV card for a reading the score replaced with the baseline: what
    /// happened to it and why, and no grade.
    static func replacedByBaselineExplanation(_ reason: HRVReadingSetAside) -> RecoveryScoreDetailView.Explanation {
        RecoveryScoreDetailView.Explanation(
            title: String(localized: "HRV reading not used", bundle: LanguageManager.appBundle),
            body: ScoreBreakdownCopy.setAsideSentence(reason, baselineKnown: true),
            badge: String(localized: "Scored at baseline", bundle: LanguageManager.appBundle),
            badgeColor: AppTheme.textSecondary
        )
    }

    /// SpO₂ below its floor with breathing and temperature in range: a low
    /// reading, so not the "above your usual range" card.
    static var lowSpO2Explanation: RecoveryScoreDetailView.Explanation {
        RecoveryScoreDetailView.Explanation(
            title: String(localized: "Blood Oxygen (SpO₂)", bundle: LanguageManager.appBundle),
            body: String(localized: "Vitals penalties are deducted after the weighted composite. Elevated respiratory rate, temperature, or low SpO₂ signal physiological stress that may not yet appear in HRV.", bundle: LanguageManager.appBundle),
            badge: String(localized: "Watch", bundle: LanguageManager.appBundle),
            badgeColor: AppTheme.wongCaution
        )
    }

    /// With neither breathing rate nor temperature measured, only the strap's
    /// heart rate was compared among the vitals, and the card says so, naming
    /// the vitals that were missing so it does not read as if HRV went
    /// unmeasured.
    static func normalVitalsExplanation(_ vitals: RecoveryVitals?) -> RecoveryScoreDetailView.Explanation {
        guard let v = vitals, v.respiratoryRate == nil, v.wristTemperature == nil else {
            return RecoveryScoreDetailView.Explanation(
                title: String(localized: "All vitals at baseline", bundle: LanguageManager.appBundle),
                // Not a list: naming every vital claimed temperatures nobody measured.
                body: String(localized: "Every vital measured last night is within your usual range. No systemic stress flagged.", bundle: LanguageManager.appBundle),
                badge: String(localized: "Contributing factor", bundle: LanguageManager.appBundle),
                badgeColor: AppTheme.wongOptimal
            )
        }
        return RecoveryScoreDetailView.Explanation(
            title: String(localized: "Sleep heart rate at baseline", bundle: LanguageManager.appBundle),
            body: String(localized: "Sleep heart rate is within your usual range. Breathing rate and wrist temperature come from Apple Health and weren't recorded last night, so heart rate was the only vital compared.", bundle: LanguageManager.appBundle),
            badge: String(localized: "Contributing factor", bundle: LanguageManager.appBundle),
            badgeColor: AppTheme.wongOptimal
        )
    }

    /// The value clause is left out when no SpO₂ reading is in hand, rather
    /// than reading "averaged 0%". The value is the night's average
    /// (`oxygenSaturation`), the reading the penalty is judged on
    /// (`RecoveryVitals.isSpO2Concerning`), so it is worded as one and not
    /// as the lowest reading.
    static func spo2PenaltyText(points: Int, value: Double?) -> String {
        guard let value else {
            return String(localized: "−\(points) penalty: low SpO₂.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "−\(points) penalty: SpO₂ averaged \(Int(value.rounded()))%.", bundle: LanguageManager.appBundle)
    }

    /// The method a stored result was selected by: from its stored
    /// `windowSelection`, else from the English line older results carry
    /// (`WindowSelectionReasonText.method`). Nil for the default
    /// organized-recovery selection.
    static func storedWindowMethod(_ selection: WindowSelection?, reason: String?) -> WindowSelectionMethod? {
        guard let selection, selection.isKnown else { return WindowSelectionReasonText.method(reason) }
        return selection.windowMethod
    }

    /// The window picker's starting segment: Best Recovery for the default
    /// selection; nil for any other method, whose window no segment names,
    /// so every segment is a tap that re-analyses.
    static func initialSegment(for selection: WindowSelection?, reason: String?) -> RecoveryWindowSegment? {
        storedWindowMethod(selection, reason: reason) == nil ? .bestRecovery : nil
    }
}

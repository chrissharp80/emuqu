// A result's window classification and window-selection reason in the app's
// language.

import Foundation

extension HRVAnalysisResult {
    /// `windowClassification` in the app's language. The stored value is an
    /// English storage key (a `WindowClassification` raw value or "Peak
    /// Capacity"); an unrecognised one is shown as stored.
    var displayWindowClassification: String? {
        guard let stored = windowClassification else { return nil }
        let b = LanguageManager.appBundle
        return switch stored {
        case "Organized Recovery": String(localized: "Organized Recovery", bundle: b)
        case "Flexible / Unconsolidated": String(localized: "Flexible / Unconsolidated", bundle: b)
        case "High Variability": String(localized: "High Variability", bundle: b)
        case "Insufficient Data": String(localized: "Insufficient Data", bundle: b)
        case "Peak Capacity": String(localized: "Peak Capacity", bundle: b)
        default: stored
        }
    }

    /// How the window was chosen, in the app's language: from the stored
    /// `windowSelection` when it has a sentence, else from the English
    /// `windowSelectionReason` line older results carry, read back by the
    /// legacy parser (`WindowSelectionReasonText`). A line in none of its
    /// shapes is shown as stored.
    var displayWindowSelectionReason: String? {
        if let sentence = windowSelection?.localizedReason { return sentence }
        guard let stored = windowSelectionReason else { return nil }
        return WindowSelectionReasonText.localized(stored) ?? stored
    }
}

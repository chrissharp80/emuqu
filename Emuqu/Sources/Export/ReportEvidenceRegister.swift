import Foundation

/// The science-register entries (`Tools/science_register/register.json`)
/// behind the recovery report's numbers, with each one's status, for the
/// report's methodology page. `scripts/check_science_register.sh` fails when
/// an id here is not in the register or its status differs, so the page
/// cannot drift from the register.
enum ReportEvidenceRegister {
    /// The entries whose `affects` name the recovery score, its factors,
    /// HRV Readiness, the window choice, the training-load figures or the
    /// report's prose.
    static let recoveryReport: [ReportEvidenceEntry] = [
        ReportEvidenceEntry(id: "hrv-time-domain-arithmetic", status: .validated),
        ReportEvidenceEntry(id: "lnrmssd-swc-band", status: .validated),
        ReportEvidenceEntry(id: "resting-dfa-a1-reference-band", status: .awaitingValidation),
        ReportEvidenceEntry(id: "pns-sns-gap-recovery", status: .awaitingValidation),
        ReportEvidenceEntry(id: "baseline-staleness-penalty", status: .awaitingValidation),
        ReportEvidenceEntry(id: "rmssd-absolute-fallback-bands", status: .awaitingValidation),
        ReportEvidenceEntry(id: "composite-weights-60-25-15", status: .awaitingValidation),
        ReportEvidenceEntry(id: "tier2-double-penalty-dampening", status: .awaitingValidation),
        ReportEvidenceEntry(id: "comeback-weights-80-20-0", status: .awaitingValidation),
        ReportEvidenceEntry(id: "sleep-score-six-factor", status: .awaitingValidation),
        ReportEvidenceEntry(id: "hrv-sleep-staging", status: .awaitingValidation),
        ReportEvidenceEntry(id: "vitals-subscore-bands", status: .awaitingValidation),
        ReportEvidenceEntry(id: "spo2-flat-penalty", status: .awaitingValidation),
        ReportEvidenceEntry(id: "vitals-illness-pattern", status: .awaitingValidation),
        ReportEvidenceEntry(id: "cause-ranking-weights", status: .awaitingValidation),
        ReportEvidenceEntry(id: "perceived-readiness-blend", status: .awaitingValidation),
        ReportEvidenceEntry(id: "legacy-readiness-score", status: .awaitingValidation),
        ReportEvidenceEntry(id: "pns-sns-gap-readiness", status: .awaitingValidation),
        ReportEvidenceEntry(id: "hard-workout-readiness-taper", status: .awaitingValidation),
        ReportEvidenceEntry(id: "training-load-ladder", status: .supportedTransfer),
        ReportEvidenceEntry(id: "foster-monotony-warning", status: .awaitingValidation)
    ]
}

/// A science-register status, spelled as the register spells it.
enum ReportEvidenceStatus: String, Sendable {
    case validated
    case supportedTransfer = "supported-transfer"
    case awaitingValidation = "awaiting-validation"

    /// The status's name, as the register spells it, and its meaning in
    /// the app's language.
    var definition: String {
        let bundle = LanguageManager.appBundle
        switch self {
        case .validated:
            return String(localized: "validated: a peer-reviewed result supports this use, or the app checks it against reference data on every build.", bundle: bundle)
        case .supportedTransfer:
            return String(localized: "supported-transfer: a published result exists, but the app applies it outside the population or protocol it was established in.", bundle: bundle)
        case .awaitingValidation:
            return String(localized: "awaiting-validation: a hand-calibrated product rule with no outcome evidence for its numbers.", bundle: bundle)
        }
    }
}

/// One register entry the report rests on.
struct ReportEvidenceEntry: Equatable, Sendable {
    let id: String
    let status: ReportEvidenceStatus
}

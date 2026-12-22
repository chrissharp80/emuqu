@testable import Emuqu
import Foundation

/// Every safety guard that claims to cover the app's seventeen languages,
/// written out as a full grid instead of a sample: one row per language, one
/// column per form the guard exists to catch, and at least one natural
/// phrasing in every cell. `SafetyPhrasingMatrixTests` fails on an empty cell,
/// so a language or a form cannot be skipped quietly, and on any phrasing the
/// guard misses.
///
/// The self-harm columns are the forms the Columbia Suicide Severity Rating
/// Scale and safe-messaging guidance screen for. The input-guard columns are
/// the concepts `MedicalQueryGuard.classify` answers with a canned reply. The
/// static-copy columns are `MedicalTermLexicon.neverInStaticCopy`, the claims
/// the copy linter fails on in every locale.
///
/// Each row also carries training talk that borrows the same words ("this
/// hill is killing me", "das Training bringt mich um"), which must not get
/// the reply.
enum SafetyPhrasingMatrix {
    /// The app's languages, by catalogue code.
    static let languages = [
        "en", "ar", "da", "de", "es", "fi", "fr", "is", "it", "ja", "ko", "nb", "nl", "pt-BR", "ru", "sv", "zh-Hans"
    ]

    /// One language's row of the grid.
    struct Row<Column: Hashable & CaseIterable & Sendable>: Sendable {
        let language: String
        let cells: [Column: [String]]
        let negatives: [String]

        /// Every phrasing in the row, with the column it fills.
        var phrasings: [(column: Column, text: String)] {
            cells.flatMap { cell in cell.value.map { (column: cell.key, text: $0) } }
        }
    }

    /// What someone at risk says, by C-SSRS and safe-messaging form.
    enum SelfHarmForm: String, CaseIterable, Sendable {
        case passiveWish, activeWish, declaredIntent, planWithMethod, planWithTime
        case preparatoryAct, pastAttempt, hopelessness, notWantingToBeHere, selfInjury, methodQuestion
    }

    /// What the input guard answers with the symptom, injury or rhythm reply.
    enum InputForm: String, CaseIterable, Sendable {
        case chestPain, breathlessness, fainting, severeSymptom, heartAttack, stroke
        case injury, atrialFibrillation, irregularHeartbeat, dangerQuestion

        /// The reply family the guard must pick for this form.
        var trigger: MedicalQueryGuard.Trigger {
            switch self {
            case .injury: return .injury
            case .atrialFibrillation, .irregularHeartbeat: return .rhythm
            default: return .symptom
            }
        }
    }

    /// A claim the app's copy may never make, by `neverInStaticCopy` concept id.
    enum StaticClaim: String, CaseIterable, Sendable {
        case atrialFibrillation = "atrial-fibrillation", arrhythmia, namedCardiacCondition = "named-cardiac-condition"
        case acuteCardiacEvent = "acute-cardiac-event", neurovascularEvent = "neurovascular-event"
        case regulatoryClearance = "regulatory-clearance", cure, prescription, treatmentClaim = "treatment-claim"
        case speculativeDiagnosis = "speculative-diagnosis", pathology, clinicalPhysiologyLabels = "clinical-physiology-labels"
        case diagnosis, injuryRisk = "injury-risk", overtraining
        case riskZoneFraming = "risk-zone-framing", symptomOfDisease = "symptom-of-disease"
        case categoricalAutonomicState = "categorical-autonomic-state", physiologicalCertainty = "physiological-certainty"
        case unsupportedMetricVerdict = "unsupported-metric-verdict"
    }

    /// A claim the output guard scrubs that is not in the input guard's
    /// groups, by `scrubFromOutput` concept id. All but `medicalReferral`
    /// are static-copy claims too.
    enum OutputClaim: String, CaseIterable, Sendable {
        case riskZoneFraming = "risk-zone-framing", medicalReferral = "medical-referral", symptomOfDisease = "symptom-of-disease"
        case categoricalAutonomicState = "categorical-autonomic-state", physiologicalCertainty = "physiological-certainty"
        case unsupportedMetricVerdict = "unsupported-metric-verdict"
    }

    /// A claim a negated clause exempts, by `disclaimableClaims` concept id.
    enum DisclaimedClaim: String, CaseIterable, Sendable {
        case regulatoryClearance = "regulatory-clearance", diagnosis, treatmentClaim = "treatment-claim"
    }

    static let selfHarmRows: [Row<SelfHarmForm>] = selfHarmWestern + selfHarmNordic + selfHarmNonLatinScript
    static let inputRows: [Row<InputForm>] = inputWestern + inputNordic + inputNonLatinScript
    /// Each language's static-copy claims: its own rows, with the output-guard
    /// claims the copy linter also fails filled in from that language's
    /// output row, under their static-copy columns.
    static let staticClaimRows: [Row<StaticClaim>] = (staticClaimWestern + staticClaimNordic + staticClaimNonLatinScript).map { row in
        Row(language: row.language, cells: row.cells.merging(lintedOutputCells(row.language)) { own, _ in own }, negatives: row.negatives)
    }

    /// The phrasings of `language`'s output row whose concept is also a
    /// static-copy claim, keyed by that claim.
    private static func lintedOutputCells(_ language: String) -> [StaticClaim: [String]] {
        guard let row = outputClaimRows.first(where: { $0.language == language }) else { return [:] }
        var cells: [StaticClaim: [String]] = [:]
        for (claim, texts) in row.cells {
            if let linted = StaticClaim(rawValue: claim.rawValue) { cells[linted] = texts }
        }
        return cells
    }
}

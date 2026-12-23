import CoreLocation
import Foundation

/// Post-workout Coach Report email body, built from a template, not a model.
///
/// `renderConversationalSummary` turns an HRVSession + workoutMetadata into a
/// short coach-voice body for the auto Coach Report email: the headline, a
/// verdict on the effort, the physiology, a comparison with recent workouts of
/// the same sport, heart-rate recovery and tomorrow's advice. The full
/// breakdown travels as the attached PDF (`WorkoutPDFReport`), and the caller
/// appends `pdfFootnote` only when it is attached.
///
/// Pure function: given a session and its history it produces the same text
/// every time. It is honest about missing data: a sentence or paragraph whose
/// input was not recorded (heart rate for the intensity verdict, HRR for the
/// recovery paragraph) is left out rather than filled with a fabricated
/// value, and every sentence is localized in the app language.
enum CoachReportGenerator {
    // Every sentence is whole and localized: the email is sent as-is in the
    // app language, so nothing is spliced from English fragments.
    //
    // This file holds the running order and the headline. The paragraphs live
    // in `+EffortAndPhysiology`, `+HistoryComparison`, `+HeartRateRecovery` and
    // `+TomorrowAdvice`, the number formatters in `+Formatting`. Members used
    // across those files are internal, not private: Swift's `private` does not
    // reach across files.

    /// Closing line for the email body. The caller appends it only when the
    /// PDF is actually attached.
    static var pdfFootnote: String {
        "---\n\n*" + String(
            localized: "Full breakdown — splits, charts, route map, methodology — is in the attached PDF. Numbers in this email are summarised; the PDF is the source of truth.",
            bundle: LanguageManager.appBundle
        ) + "*"
    }
}

extension CoachReportGenerator {
    /// How many past workouts the comparison may decode: it reads at most 30
    /// same-sport sessions, so decoding the whole archive would be wasted work.
    static let historyLimit = 120

    /// Short, conversational coach voice — used as the body of the
    /// auto Coach Report email. Pairs with the PDF attachment
    /// (WorkoutPDFReport) so the user gets a quick read inline plus
    /// the full clinical breakdown attached. The caller appends
    /// `pdfFootnote` only when the PDF is actually attached.
    ///
    /// Takes the history already fetched: the post-workout email scheduler
    /// picks the newest `historyLimit` workouts from the archive index on the
    /// MainActor and decodes and renders on a detached task.
    ///
    /// The list below is the report's running order. `nil` means "this
    /// section had nothing to say" and drops out.
    static func renderConversationalSummary(
        session: HRVSession,
        pastWorkouts: [HRVSession],
        units: UnitsPreference,
        userMaxHR: Int,
        userRestingHR _: Int,
        hrrBaseline: HRRBaseline,
        workoutLoad: Double
    ) -> String {
        guard let meta = session.workoutMetadata else {
            return String(localized: "Coach Report", bundle: LanguageManager.appBundle) + "\n\n"
                + String(localized: "No workout data for this session, so there's nothing to report on.", bundle: LanguageManager.appBundle)
        }
        let paragraphs: [String?] = [
            summaryHeadline(session: session, meta: meta, units: units),
            openingVerdict(session: session, meta: meta, userMaxHR: userMaxHR),
            physiologyParagraph(meta: meta, userMaxHR: userMaxHR),
            historyComparison(session: session, meta: meta, pastWorkouts: pastWorkouts, units: units, userMaxHR: userMaxHR),
            recoveryParagraph(meta: meta, hrrBaseline: hrrBaseline),
            tomorrowParagraph(session: session, workoutLoad: workoutLoad)
        ]
        return paragraphs.compactMap { $0 }.joined(separator: "\n\n")
    }

    /// "**Run — Tuesday, 3 June 2026 at 07:14**\n\n5.20 km on **River Loop**, 28:40."
    /// A bold line rather than a Markdown heading: the email body is prose.
    static func summaryHeadline(
        session: HRVSession,
        meta: WorkoutMetadata,
        units: UnitsPreference
    ) -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.locale = LanguageManager.appLocale
        dateFormatter.dateStyle = .full
        dateFormatter.timeStyle = .short
        let dist = formatDistance(meta.distanceMeters, units: units)
        let dur = formatDuration(session.activeWorkoutSeconds ?? 0)
        let line: String = if let name = meta.recognizedRouteName, !name.isEmpty {
            String(localized: "\(dist) on **\(name)**, \(dur).", bundle: LanguageManager.appBundle)
        } else {
            String(localized: "\(dist), \(dur).", bundle: LanguageManager.appBundle)
        }
        return "**\(meta.sport.localizedName) — \(dateFormatter.string(from: session.startDate))**\n\n\(line)"
    }
}

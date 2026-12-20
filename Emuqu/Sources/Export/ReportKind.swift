import Foundation

/// The three reports the app makes, all from the Reports screen
/// (`ReportsListView`).
///
/// - `recovery`: one night's recovery PDF (`PDFReportGenerator`), with the
///   Report Sections presets.
/// - `workout`: one workout's PDF (`WorkoutPDFReport`).
/// - `daily`: one day — the morning's recovery summary, sleep, training load
///   and readiness, and a one-page summary of each workout that day
///   (`HolisticDailyReport`).
enum ReportKind: String, CaseIterable, Identifiable, Sendable {
    case recovery, workout, daily

    var id: String { rawValue }

    /// The segment label on the Reports screen.
    var label: String {
        switch self {
        case .recovery: String(localized: "Recovery", bundle: LanguageManager.appBundle)
        case .workout: String(localized: "Workout", bundle: LanguageManager.appBundle)
        case .daily: String(localized: "Daily", bundle: LanguageManager.appBundle)
        }
    }

    var iconName: String {
        switch self {
        case .recovery: "moon.stars.fill"
        case .workout: "doc.text.fill"
        case .daily: "doc.text.image.fill"
        }
    }
}

/// A report another screen asks the Reports screen to open: the kind, and the
/// session it is about. A nil `sessionID` opens the newest report of the kind.
/// Each request is its own presentation (`id`), so asking twice for the same
/// report opens it twice.
struct ReportRequest: Identifiable, Equatable, Sendable {
    let id = UUID()
    let kind: ReportKind
    let sessionID: UUID?

    init(kind: ReportKind, sessionID: UUID? = nil) {
        self.kind = kind
        self.sessionID = sessionID
    }

    static func == (lhs: ReportRequest, rhs: ReportRequest) -> Bool { lhs.id == rhs.id }
}

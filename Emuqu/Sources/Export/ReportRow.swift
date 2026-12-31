import SwiftUI

/// One report on the Reports screen: its kind, the sessions it reports on and
/// how its row reads.
struct ReportRow: Identifiable {
    /// Unique across the three lists: a workout's Workout report and the
    /// Daily report its day opens with share the workout's id.
    struct Key: Hashable {
        let kind: ReportKind
        let sessionID: UUID
    }

    let kind: ReportKind
    /// The session the row is listed under: the night for Recovery, the
    /// workout for Workout, the day's first workout for Daily.
    let sessionID: UUID
    let date: Date
    /// Workout: the one workout. Daily: the day's workouts, oldest first.
    /// Recovery: none.
    let workouts: [HRVSession]
    /// The reported night's id, from the archive index: Recovery's own night,
    /// Daily's night before its first workout. Set exactly when the row has a
    /// night.
    let overnightId: UUID?
    /// The night's lightweight copy, nil when it could not be read.
    let overnightSession: HRVSession?
    /// The archive file hashes of the row's sessions when the list was read
    /// (`stamped(with:)`): any write to one of them (a reanalysis, a note, a
    /// merge) changes it, so a PDF made before the write is not reused.
    private(set) var contentStamp = ""

    var id: Key { Key(kind: kind, sessionID: sessionID) }

    /// The sessions the row reports on: its night, then its workouts.
    var sessionIDs: [UUID] {
        (overnightId.map { [$0] } ?? []) + workouts.map(\.id)
    }

    /// This row with `contentStamp` read from `fileHashes` (session id →
    /// archive file hash); a session the index does not list reads "absent".
    func stamped(with fileHashes: [UUID: String]) -> ReportRow {
        var row = self
        row.contentStamp = sessionIDs.map { fileHashes[$0] ?? "absent" }.joined(separator: ",")
        return row
    }

    /// Whether the row reports on the session `id`: its own session, its
    /// night or one of its workouts.
    func covers(_ id: UUID) -> Bool {
        sessionID == id || overnightId == id || workouts.contains { $0.id == id }
    }

    /// The sports of the row's workouts in the app's language, in order,
    /// each once; nil without a named sport.
    var sportNames: String? {
        let names = workouts.compactMap { $0.workoutMetadata?.sport.localizedName }
        let unique = names.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return unique.isEmpty ? nil : unique.joined(separator: ", ")
    }

    var title: String {
        let sport = sportNames ?? String(localized: "Workout", bundle: LanguageManager.appBundle)
        switch kind {
        case .daily: return String(localized: "Daily Report — \(sport)", bundle: LanguageManager.appBundle)
        case .workout: return String(localized: "\(sport) Report", bundle: LanguageManager.appBundle)
        case .recovery: return String(localized: "Recovery / HRV Report", bundle: LanguageManager.appBundle)
        }
    }

    var subtitle: String {
        let stamp = LocalizedDateFormat.string(from: date, template: "yMMMdjmm")
        return ([stamp] + detailBits).joined(separator: " · ")
    }

    private var detailBits: [String] {
        switch kind {
        case .daily:
            distanceBit + (overnightId == nil ? [] : [String(localized: "with morning recovery", bundle: LanguageManager.appBundle)])
        case .workout:
            distanceBit
        case .recovery:
            recoveryScoreBit
        }
    }

    /// The workouts' distance together; nothing when none has one.
    private var distanceBit: [String] {
        let distances = workouts.compactMap { $0.workoutMetadata?.distanceMeters }
        guard !distances.isEmpty else { return [] }
        return [UnitsPreferenceStore.current.resolved.formatDistance(meters: distances.reduce(0, +))]
    }

    /// The frozen score first, as the recovery detail screen reads it, then
    /// the stored breakdown's composite: a legacy night has the first only.
    private var recoveryScoreBit: [String] {
        let frozen = overnightSession.flatMap(\.recoveryScore).map { $0 * 10 }
        guard let composite = frozen ?? overnightSession?.scoreBreakdown?.compositeScore else { return [] }
        guard let shown = ScoreVerdict.shownScore(composite) else {
            return [String(localized: "score unavailable", bundle: LanguageManager.appBundle)]
        }
        return [String(localized: "score \(shown)", bundle: LanguageManager.appBundle)]
    }

    @MainActor var iconTint: Color {
        switch kind {
        case .daily: AppTheme.primary
        case .workout: AppTheme.sage
        case .recovery: AppTheme.terracotta
        }
    }
}

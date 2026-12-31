import Foundation

/// Everything one report render needs, captured on the main actor before the
/// detached render starts, so the render never reaches back into view state.
struct ReportJob {
    let kind: ReportKind
    /// Workout: the one workout. Daily: the day's workouts, oldest first.
    /// Recovery: none. Lightweight until `ReportBuilder.withFullSessions`.
    var workouts: [HRVSession]
    /// The reported night: always read by id, even when the list could not
    /// read its lightweight copy (`overnight` nil).
    let overnightId: UUID?
    var overnight: HRVSession?
    /// Filled by `ReportBuilder.withFullSessions`, off the main actor.
    var recentOvernight: [HRVSession] = []
    let baselineStats: BaselineTracker.RecoveryBaselineStats?
    /// The settings the report draws with.
    let settings: UserSettings
    let units: UnitsPreference
    /// The recovery report's sections; the other reports have none to pick.
    let recoveryOptions: RecoveryReportOptions
    let pdfURL: URL
}

/// Renders a `ReportJob` onto its `pdfURL`: reads the full sessions, refreshes
/// the training load, draws the report and sets its file protection.
enum ReportBuilder {
    /// Refreshes and captures training load inside the render so the report
    /// reflects archive writes since the last cache refresh (plain `live()`
    /// could freeze a stale TSB/ACWR); see
    /// `TrainingLoadRegistry.liveRefreshed(from:)`. The PDF uses that live
    /// load only for a session from today; an older one shows its frozen load.
    /// A recovery or daily report reads its baseline nights from the archive's
    /// index, so it is refused while that index did not load
    /// (`HistoryExportGate`); a workout report reads only its workout.
    static func render(_ job: ReportJob, archive: SessionArchive, metrics: TrainingMetricsCache) async throws {
        if job.kind != .workout, !archive.hasCompleteIndex { throw ReportsListError.historyUnreadable }
        let full = try await Task.detached { try withFullSessions(job, archive: archive) }.value
        let load = await TrainingLoadRegistry.liveRefreshed(from: metrics, reading: full.overnight)
        try await draw(full, load: load)
        ExportFile.protectReport(job.pdfURL)
    }

    private static func draw(_ job: ReportJob, load: TrainingLoadRegistry.TrainingLoad?) async throws {
        let profile = ReportRenderer.Profile.from(job.settings, units: job.units)
        switch job.kind {
        case .recovery:
            try drawRecovery(job, load: load)
        case .workout:
            guard let workout = job.workouts.first else { throw ReportsListError.workoutMissing }
            try await ReportRenderer.renderWorkout(workout, profile: profile, to: job.pdfURL)
        case .daily:
            try await ReportRenderer.renderDaily(
                workouts: job.workouts, overnight: job.overnight, recentOvernight: job.recentOvernight,
                profile: profile, load: load, to: job.pdfURL
            )
        }
    }

    /// The recovery PDF from the frozen snapshots stored with the night — no
    /// live HealthKit query — so a report never blocks on HealthKit and an old
    /// night shows what was true at its morning analysis; the baseline is the
    /// one before that night.
    private static func drawRecovery(_ job: ReportJob, load: TrainingLoadRegistry.TrainingLoad?) throws {
        guard let night = job.overnight else { throw ReportsListError.recoverySessionMissing }
        let inputs = ReportRenderer.RecoveryInputs(
            recentOvernight: job.recentOvernight, baselineStats: job.baselineStats, load: load,
            settings: job.settings, options: job.recoveryOptions
        )
        guard try ReportRenderer.renderRecovery(night, inputs: inputs, to: job.pdfURL) else {
            throw ReportsListError.recoveryGenerationFailed
        }
    }

    /// The list holds lightweight sessions (RR series stripped); the PDFs need
    /// the full ones, or every raw-RR section drops out. Runs inside the
    /// detached task, so the decrypt stays off the main actor. A workout whose
    /// full read fails keeps its lightweight copy. A recovery or daily report
    /// also loads the overnights before its night (the day's first workout
    /// when it has none). Throws when the reported night can be read neither
    /// way (`fullOvernight`).
    nonisolated static func withFullSessions(_ job: ReportJob, archive: SessionArchive) throws -> ReportJob {
        var full = job
        full.workouts = job.workouts.map { archive.retrieveOrLog($0.id) ?? $0 }
        full.overnight = try fullOvernight(id: job.overnightId, lightweight: job.overnight) { archive.retrieveOrLog($0) }
        guard job.kind != .workout, let reportedNight = full.overnight?.startDate ?? job.workouts.first?.startDate else { return full }
        full.recentOvernight = ReportBaselineNights.before(reportedNight, archive: archive, sleepSchedule: job.settings.sleepSchedule)
        return full
    }

    /// The reported night for the render: the full session, else the
    /// lightweight copy the list read, else `overnightUnreadable`, so a
    /// paired row never renders as a Daily report with no night. Nil when the
    /// row has no night.
    nonisolated static func fullOvernight(id: UUID?, lightweight: HRVSession?, readFull: (UUID) -> HRVSession?) throws -> HRVSession? {
        guard let id else { return nil }
        if let full = readFull(id) { return full }
        guard let lightweight else { throw ReportsListError.overnightUnreadable }
        return lightweight
    }
}

/// Why a report could not be made, shown in the report page's alert.
enum ReportsListError: LocalizedError {
    case recoverySessionMissing
    case recoveryGenerationFailed
    case historyUnreadable
    /// The night a Daily report pairs with could not be read.
    case overnightUnreadable
    /// A Workout or Daily report with no workout to draw.
    case workoutMissing

    var errorDescription: String? {
        switch self {
        case .historyUnreadable:
            return HistoryExportGate.unreadableHistory
        case .recoverySessionMissing:
            return String(localized: "Recovery session data is missing — try reanalysing the session.", bundle: LanguageManager.appBundle)
        case .overnightUnreadable:
            return String(localized: "The night before this workout couldn't be read, so its Daily report can't be made. Try again in a moment.", bundle: LanguageManager.appBundle)
        case .recoveryGenerationFailed:
            return String(localized: "Couldn't generate the recovery PDF. The session may not have enough data.", bundle: LanguageManager.appBundle)
        case .workoutMissing:
            return String(localized: "No recent workout to report on. Finish a workout first.", bundle: LanguageManager.appBundle)
        }
    }
}

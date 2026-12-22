import CoreLocation
import Foundation

/// The overnights a report's baseline reaches back over, strictly before the
/// reported night, newest first, so a report is measured against the nights
/// before it and never against itself. Read (lightweight, from the archive
/// index) until they hold `count` baseline nights — distinct nights before
/// the reported one with a session `BaselineTracker.isBaselineCandidate`
/// admits — since the daily loop picks its nights from these with the
/// recovery score's rule (`BaselineTracker.baselineRMSSDs`) and must reach
/// the same 60.
enum ReportBaselineNights {
    static let count = BaselineTracker.recoveryWindowNights

    static func before(_ night: Date, archive: SessionArchive, sleepSchedule: SleepSchedule) -> [HRVSession] {
        let entries = archive.store.entries
            .filter { $0.sessionType == .overnight && $0.date < night }
            .sorted { $0.date > $1.date }
        let reportedNight = sleepSchedule.nightKey(for: night)
        var nights: [HRVSession] = []
        var baselineNights = Set<Date>()
        for entry in entries where baselineNights.count < count {
            guard let session = archive.retrieveLightweightOrLog(entry.sessionId) else { continue }
            nights.append(session)
            let key = sleepSchedule.nightKey(for: session.startDate)
            if key < reportedNight, BaselineTracker.isBaselineCandidate(session) { baselineNights.insert(key) }
        }
        return nights
    }
}

/// What the recovery report holds: its detail level and its sections, as the
/// Report Sections presets set them (`ReportSectionPicker`).
struct RecoveryReportOptions: Equatable, Sendable {
    let style: PDFReportGenerator.ReportStyle
    let sections: PDFReportGenerator.ReportSections

    /// The Full Report preset: every section, comprehensive.
    static let fullReport = RecoveryReportOptions(style: .comprehensive, sections: .all)
}

/// The three report renders, each onto a URL the caller names. Nonisolated:
/// the drawing runs off the main actor.
enum ReportRenderer {
    /// The user-profile numbers every report generator needs, bundled so the
    /// render helpers stay under the parameter-count limit.
    struct Profile {
        let maxHR: Int
        let restingHR: Int
        let lthr: Int
        /// Where `maxHR`, `restingHR` and `lthr` came from.
        let anchorSources: HeartRateAnchorSources
        /// The anchors the training-load series scores a workout at.
        let loadAnchors: TrainingLoadSeries.HeartRateAnchors
        /// The workout pages' calorie estimate.
        let bodyWeightKg: Double
        let units: UnitsPreference
        /// Assigns overnights to nights for the daily report's baseline.
        let sleepSchedule: SleepSchedule
        /// The reference Settings shows HRR drops from.
        let hrrBaseline: HRRBaseline
        let temperatureUnit: TemperatureUnit
        /// The FTPs the daily report reads a workout's power TSS at.
        let loadFTP: TrainingLoadPrecedence.FTPAnchors

        /// The profile `settings` describe, drawn in `units`.
        static func from(_ settings: UserSettings, units: UnitsPreference) -> Profile {
            Profile(
                maxHR: settings.effectiveMaxHR, restingHR: settings.effectiveRestingHR, lthr: settings.effectiveLTHR,
                anchorSources: settings.heartRateAnchorSources, loadAnchors: WorkoutLoadRestingHR.anchors(for: settings), bodyWeightKg: settings.effectiveBodyWeightKg, units: units, sleepSchedule: settings.sleepSchedule,
                hrrBaseline: settings.hrrBaseline, temperatureUnit: settings.temperatureUnit, loadFTP: .current(settings)
            )
        }
    }

    /// What the recovery render reads beyond the night itself.
    struct RecoveryInputs {
        let recentOvernight: [HRVSession]
        /// The baseline before the reported night.
        let baselineStats: BaselineTracker.RecoveryBaselineStats?
        let load: TrainingLoadRegistry.TrainingLoad?
        /// The settings the report draws with.
        let settings: UserSettings
        let options: RecoveryReportOptions
    }

    /// Frozen-snapshot recovery PDF (no live HealthKit query), moved onto
    /// `pdfURL` (`PDFReportGenerator` writes to its own URL); false when the
    /// session couldn't be rendered.
    static func renderRecovery(_ overnight: HRVSession, inputs: RecoveryInputs, to pdfURL: URL) throws -> Bool {
        let settings = inputs.settings
        let generator = PDFReportGenerator { settings }
        guard let url = recoveryPDFURL(for: overnight, inputs: inputs, generator: generator) else { return false }
        try replace(pdfURL, with: url)
        return true
    }

    private static func recoveryPDFURL(for overnight: HRVSession, inputs: RecoveryInputs, generator: PDFReportGenerator) -> URL? {
        let breakdown = overnight.scoreBreakdown
        return generator.generateReportURL(
            for: overnight,
            sleepData: overnight.sleepSnapshot.map { PDFReportGenerator.SleepData(from: $0) },
            sleepTrend: .recentNights(before: overnight, in: inputs.recentOvernight),
            recentSessions: inputs.recentOvernight,
            healthKitHR: nil,
            vitals: overnight.vitalsSnapshot.map { PDFReportGenerator.VitalsData(from: $0, night: overnight) },
            compositeRecoveryScore: breakdown.map { Double($0.compositeScore) },
            scoreBreakdown: breakdown,
            baselineStats: inputs.baselineStats,
            liveLoadSnapshot: inputs.load,
            style: inputs.options.style,
            sections: inputs.options.sections
        )
    }

    private static func replace(_ destination: URL, with source: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = attempt("ReportRenderer.remove") { try FileManager.default.removeItem(at: destination) }
        }
        try FileManager.default.moveItem(at: source, to: destination)
    }

    /// The daily report: the day's workouts, oldest first, and the night
    /// before the first of them.
    static func renderDaily(
        workouts: [HRVSession], overnight: HRVSession?, recentOvernight: [HRVSession],
        profile: Profile, load: TrainingLoadRegistry.TrainingLoad?, to pdfURL: URL
    ) async throws {
        guard let first = workouts.first else { throw ReportsListError.workoutMissing }
        let report = HolisticDailyReport(
            workoutSession: first,
            summarizedWorkouts: workouts,
            overnightSession: overnight,
            recentOvernightSessions: recentOvernight,
            userMaxHR: profile.maxHR,
            userRestingHR: profile.restingHR,
            userLTHR: profile.lthr,
            anchorSources: profile.anchorSources,
            loadAnchors: profile.loadAnchors,
            userBodyWeightKg: profile.bodyWeightKg,
            units: profile.units,
            hrrBaseline: profile.hrrBaseline,
            sleepSchedule: profile.sleepSchedule,
            temperatureUnit: profile.temperatureUnit,
            liveLoadSnapshot: load,
            loadFTP: profile.loadFTP
        )
        try await report.generate(to: pdfURL)
    }

    static func renderWorkout(_ workout: HRVSession, profile: Profile, to pdfURL: URL) async throws {
        let report = WorkoutPDFReport(
            session: workout,
            track: track(for: workout),
            userMaxHR: profile.maxHR,
            userRestingHR: profile.restingHR,
            userLTHR: profile.lthr,
            anchorSources: profile.anchorSources,
            loadAnchors: profile.loadAnchors,
            loadFTP: profile.loadFTP,
            userBodyWeightKg: profile.bodyWeightKg,
            units: profile.units,
            hrrBaseline: profile.hrrBaseline
        )
        try await report.generate(to: pdfURL)
    }

    /// The workout's GPS track, empty without one.
    static func track(for session: HRVSession) -> [CLLocation] {
        guard let polyline = session.workoutMetadata?.gpsPolyline else { return [] }
        return GPXExporter.decode(polyline: polyline, startDate: session.startDate, duration: session.duration)
    }
}

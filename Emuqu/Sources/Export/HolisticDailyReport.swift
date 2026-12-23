import Foundation
import UIKit

// MARK: - Holistic Daily Report
//
// The Daily report: one day in one PDF. Page 1 fuses the morning's recovery
// state (HRV, sleep, training balance) with the day's training output and
// explains the loop in plain English ("you absorbed the load" / "you pushed
// the edge — back off tomorrow"). Page 2 breaks the combined readiness score
// into its contributions. Then one summary page per workout that day, oldest
// first: the workout report's executive summary
// (`WorkoutPDFReport.drawExecutiveSummaryPage`), drawn in the same document,
// not the workout's whole report.
//
// Why a separate file: this report has its own conceptual axis (the LOOP —
// recovery × training × adaptation). Adding the loop logic to
// WorkoutPDFReport would conflate single-session analysis with the
// daily-state synthesis. They're different products.
//
// With no overnight session the cover pages still draw, page 1 showing a
// "No morning data" row. The AI Coach email (WorkoutSessionLifecycle+Metrics)
// sends the standalone WorkoutPDFReport instead when there is no night.
/// Immutable after construction, so it is `Sendable` and renders on whatever
/// task the caller detaches; the drawing APIs are thread-safe.
final class HolisticDailyReport: Sendable {
    // MARK: Config — mirrors WorkoutPDFReport.Config so the unique
    // pages share the same visual vocabulary as the deep-dive pages
    // they sit on top of.

    struct Config: Sendable {
        let pageSize: CGSize = CGSize(width: 612, height: 792)
        let margin: CGFloat = 36
        let titleFont = UIFont.systemFont(ofSize: 22, weight: .heavy)
        let heroFont = UIFont.systemFont(ofSize: 26, weight: .heavy)
        let sectionFont = UIFont.systemFont(ofSize: 11, weight: .bold)
        let bodyFont = UIFont.systemFont(ofSize: 11, weight: .regular)
        let captionFont = UIFont.systemFont(ofSize: 9, weight: .regular)
        let monoFont = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let primary = UIColor(red: 0.79, green: 0.33, blue: 0.25, alpha: 1.0)
        let sage = UIColor(red: 0.20, green: 0.55, blue: 0.35, alpha: 1.0)
        let amber = UIColor(red: 0.55, green: 0.45, blue: 0.30, alpha: 1.0)
        let textPrimary = UIColor(white: 0.10, alpha: 1.0)
        let textSecondary = UIColor(white: 0.35, alpha: 1.0)
        let textTertiary = UIColor(white: 0.55, alpha: 1.0)
        let divider = UIColor(white: 0.88, alpha: 1.0)
    }

    // MARK: Inputs

    /// The workout the cover pages read: the day's first.
    let workoutSession: HRVSession
    /// The workouts that get a summary page, oldest first.
    let summarizedWorkouts: [HRVSession]
    /// Optional — if nil, the cover pages still render, with a "No morning
    /// data" row in place of the morning column.
    let overnightSession: HRVSession?
    /// Optional — last 7-30 days of overnight sessions for baseline
    /// computation (HRV trend, sleep trend). Used by Page 1 to render
    /// "vs baseline" deltas. Empty array means no comparisons.
    let recentOvernightSessions: [HRVSession]
    let userMaxHR: Int
    let userRestingHR: Int
    let userLTHR: Int
    /// Where the three anchors above came from.
    let anchorSources: HeartRateAnchorSources
    /// The anchors and FTPs the training-load series scores a workout at.
    let loadAnchors: TrainingLoadSeries.HeartRateAnchors
    let loadFTP: TrainingLoadPrecedence.FTPAnchors
    /// The body weight the workout pages' calorie estimate uses.
    let userBodyWeightKg: Double
    let units: UnitsPreference
    /// The reference Settings shows HRR drops from.
    let hrrBaseline: HRRBaseline
    /// The user's temperature unit, for the score factor lines rebuilt from
    /// their stored numbers.
    let temperatureUnit: TemperatureUnit
    let config: Config
    /// Snapshot of the canonical training-load value captured on the
    /// MainActor BEFORE this report enters its (typically `Task.detached`)
    /// render path. Stored as an immutable value type so render-time
    /// reads need no actor hop and no `MainActor.assumeIsolated` trap.
    ///
    /// Crash guard: reading
    /// `TrainingLoadRegistry.live(from:)` inside the renderer via
    /// `MainActor.assumeIsolated` traps. PDF generation runs from
    /// `Task.detached(priority: .userInitiated)` (WorkoutSessionLifecycle+Metrics'
    /// coach report and `ReportBuilder.render`), so `assumeIsolated`
    /// triggers a fatal trap the moment the render touches training
    /// load. The caller captures the value on MainActor at
    /// construction time; renderers consume the stored snapshot.
    let liveLoadSnapshot: TrainingLoadRegistry.TrainingLoad?
    /// The shared daily-loop analysis, built once here: the report's inputs
    /// never change, and pages 1 and 2 read it about ten times.
    private let loopAnalysis: DailyLoopAnalysis

    init(
        workoutSession: HRVSession,
        summarizedWorkouts: [HRVSession],
        overnightSession: HRVSession?,
        recentOvernightSessions: [HRVSession] = [],
        userMaxHR: Int,
        userRestingHR: Int,
        userLTHR: Int,
        anchorSources: HeartRateAnchorSources,
        loadAnchors: TrainingLoadSeries.HeartRateAnchors,
        userBodyWeightKg: Double,
        units: UnitsPreference,
        hrrBaseline: HRRBaseline,
        sleepSchedule: SleepSchedule,
        temperatureUnit: TemperatureUnit = .regionDefault,
        liveLoadSnapshot: TrainingLoadRegistry.TrainingLoad? = nil, loadFTP: TrainingLoadPrecedence.FTPAnchors = .none,
        config: Config = Config()
    ) {
        self.workoutSession = workoutSession
        self.summarizedWorkouts = summarizedWorkouts
        self.overnightSession = overnightSession
        self.recentOvernightSessions = recentOvernightSessions
        (self.userMaxHR, self.userRestingHR) = (userMaxHR, userRestingHR)
        (self.userLTHR, self.anchorSources) = (userLTHR, anchorSources)
        (self.loadAnchors, self.loadFTP) = (loadAnchors, loadFTP)
        self.userBodyWeightKg = userBodyWeightKg
        (self.units, self.hrrBaseline) = (units, hrrBaseline)
        self.temperatureUnit = temperatureUnit
        // The live load only belongs on the current day's report; a past
        // day's keeps the load frozen with its sessions.
        let reportLoad = liveLoadSnapshot.flatMap { $0.applies(to: overnightSession ?? workoutSession) ? $0 : nil }
        self.liveLoadSnapshot = reportLoad
        self.config = config
        self.loopAnalysis = Self.makeLoopAnalysis(
            workoutSession: workoutSession, overnightSession: overnightSession,
            recentOvernightSessions: recentOvernightSessions, userMaxHR: userMaxHR,
            sleepSchedule: sleepSchedule, liveLoad: reportLoad
        ).readingLoad(at: loadFTP)
    }

    // MARK: Entry point

    /// Draws the cover pages, then one summary page per workout, into one
    /// PDF at `url` with complete file protection (`ExportFile`).
    func generate(to url: URL) async throws {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: config.pageSize))
        let summaries = summarizedWorkouts.map { workoutSummaryReport($0) }
        try renderer.writePDF(to: url) { ctx in
            drawTodayInOneGlancePage(ctx: ctx)
            drawWhyYourScorePage(ctx: ctx)
            summaries.forEach { $0.drawExecutiveSummaryPage(ctx: ctx) }
        }
        ExportFile.protect(url)
    }

    /// The workout report whose executive summary is that workout's page. Its
    /// summary page draws no map, so it is given no track.
    private func workoutSummaryReport(_ workout: HRVSession) -> WorkoutPDFReport {
        WorkoutPDFReport(
            session: workout,
            track: [],
            userMaxHR: userMaxHR,
            userRestingHR: userRestingHR,
            userLTHR: userLTHR,
            anchorSources: anchorSources,
            loadAnchors: loadAnchors,
            loadFTP: loadFTP,
            userBodyWeightKg: userBodyWeightKg,
            units: units,
            hrrBaseline: hrrBaseline
        )
    }

    // MARK: - Loop verdict (delegates to shared DailyLoopAnalysis)

    /// Snapshot the canonical training-load value at report-generation
    /// time. Reads through `TrainingLoadRegistry.live(from:)` so the report
    /// matches what the Dashboard's Load card shows at the moment the
    /// PDF is rendered, not the frozen morning-acceptance value.
    ///
    /// `workoutSession.trainingSnapshot` is frozen at session acceptance
    /// (pre-walk) while the dashboard shows the live cache value
    /// (post-walk); both are "correct" for their store, but a report that
    /// disagrees with the dashboard reads as stale. So both read through
    /// `TrainingLoadRegistry`.
    /// Falls back to the frozen session snapshot only when no live
    /// data exists (cold cache on first launch).
    ///
    /// Returns a shape-compatible `TrainingContext` so existing call
    /// sites that already understand that type can stay shape-stable —
    /// the only thing that changes is the source.
    func trainingLoadForReport() -> TrainingContext? {
        // Read from the MainActor-captured snapshot
        // (`liveLoadSnapshot`) passed into the initializer. PDF
        // generation runs on a detached task (see the callers named on
        // `liveLoadSnapshot`); calling
        // `MainActor.assumeIsolated` here would trap. Caller
        // captures via `TrainingLoadRegistry.live(from:)` on MainActor
        // BEFORE entering the detached task.
        if let live = liveLoadSnapshot {
            return TrainingContext(
                atl: live.atl,
                ctl: live.ctl,
                tsb: live.tsb,
                yesterdayTrimp: workoutSession.trainingSnapshot?.yesterdayLoad ?? 0,
                vo2Max: workoutSession.trainingSnapshot?.vo2Max,
                daysSinceHardWorkout: workoutSession.trainingSnapshot?.daysSinceHardWorkout,
                recentWorkouts: workoutSession.trainingSnapshot?.recentWorkouts
            )
        }
        return workoutSession.trainingSnapshot
            ?? overnightSession?.trainingSnapshot
    }

    /// Human-readable "as of" line for the report header (`drawLoadAsOf`):
    /// tells the reader exactly what era the load numbers in this PDF are
    /// from — the "report says one thing, dashboard says another"
    /// confusion is a missing-disclosure problem, not a bad-data problem.
    func loadAsOfDisplay() -> String? {
        liveLoadSnapshot?.disclosure
    }

    /// The shared analysis, built once at construction — both this PDF and
    /// the Dashboard SwiftUI card consume it so they cannot drift.
    func analysis() -> DailyLoopAnalysis {
        loopAnalysis
    }

    /// The baseline is built only from nights up to the one reported, so a
    /// past day's report is not measured against nights that came after it;
    /// `sleepSchedule` assigns the nights as the recovery score's baseline
    /// does. The gate reads the same load `adviceGateLoad()` does.
    private static func makeLoopAnalysis(
        workoutSession: HRVSession, overnightSession: HRVSession?, recentOvernightSessions: [HRVSession],
        userMaxHR: Int, sleepSchedule: SleepSchedule, liveLoad: TrainingLoadRegistry.TrainingLoad?
    ) -> DailyLoopAnalysis {
        let reportedNight = overnightSession?.startDate ?? workoutSession.startDate
        return DailyLoopAnalysis(
            workoutSession: workoutSession,
            overnightSession: overnightSession,
            recentOvernightSessions: recentOvernightSessions.filter { $0.startDate <= reportedNight },
            userMaxHR: userMaxHR,
            sleepSchedule: sleepSchedule,
            // The loop advises on tomorrow: the workout it reports on is no reason against it.
            adviceLoad: adviceGateLoad(live: liveLoad, workoutSession: workoutSession, overnightSession: overnightSession)?.beyondToday
        )
    }

    /// PDF-side colour mapping for the analysis tone — kept here so
    /// the shared model stays UIKit-free.
    func toneColor(_ tone: DailyLoopAnalysis.VerdictTone) -> UIColor {
        switch tone {
        case .positive: config.sage
        case .neutral: config.amber
        case .caution: config.primary
        }
    }
}

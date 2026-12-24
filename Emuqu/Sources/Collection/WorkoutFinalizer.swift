import AudioToolbox
import AVFoundation
import Combine
import CoreLocation
import Foundation
import UIKit

/// Turning a finished workout into an archived session: running the analysis,
/// assembling the metadata, writing it, and everything that has to happen
/// exactly once at the end of a workout.
///
/// Works from `recording`, what the recorder held when the workout stopped,
/// and the services it names; it reads nothing else of the recorder.
@MainActor
struct WorkoutFinalizer {
    /// What the recorder held at Stop. The ticker and sensors have stopped
    /// by then, so none of it changes while the finalizer runs.
    struct Recording {
        let session: HRVSession?
        let startDate: Date?
        /// The per-second samples, before any Apple Watch HR backfill.
        let samples: [WorkoutSample]
        /// Sample offsets whose HR came from the Watch's wrist while the
        /// strap was silent.
        let wristHROffsets: [Int]
        /// Sample offsets whose distance or pace the pedometer measured
        /// (`WorkoutCapture.pedometerOffsets`), every one of the workout's:
        /// the recorder never trims them. Nil reads as unmarked rows
        /// (`WorkoutMetadata.pedometerRows`).
        var pedometerOffsets: [Int]?
        /// The live coach snapshot taken at Stop, before the broker cleared.
        let liveSnapshot: AssistantContext.LiveWorkoutSnapshot?
        let pauseTimeline: PauseTimeline
        let pausedMotion: PausedMotionLedger
        let elapsedSeconds: Int
        let activeHRSource: WorkoutRecorder.HRSource
        /// The GPS and barometer, when this workout started them.
        let location: WorkoutLocationManager?
        let pedometerDistanceMeters: Double
        let footPodDistanceMeters: Double
        let motionDistanceMeters: Double
        /// The cap on the pedometer, foot-pod and erg distances for a stop
        /// dated earlier than it arrived (`WorkoutCapture.distanceAtEarlyStop`).
        let distanceCapMeters: Double?
        let power: WorkoutPowerTally
        /// The saved route this workout followed, if any.
        let routeName: String?
        /// Whether that route may be one read from an Apple Watch workout in
        /// Apple Health (`Route.fromAppleHealth`).
        let routeFromAppleHealth: Bool
    }

    let recording: Recording
    let settings: UserSettings
    let core: RecordingCore
    let services: WorkoutServices
    /// Archives the finished session and builds its stored coach context.
    let sessionLifecycle: WorkoutSessionLifecycle
}

extension WorkoutFinalizer {
    /// Assemble the finished `HRVSession` from the captured RR series, the
    /// per-tick sample buffer and the sensor/context caches, then archive it.
    /// Returns the session with how its save came out, so the summary can say
    /// when it is not saved yet.
    ///
    /// The archive is kept SYNCHRONOUS. Detaching it to a background task
    /// would make the .finished phase transition appear instantly, but it is a
    /// data-loss risk: if iOS suspends or kills the app (e.g. a memory SIGKILL
    /// right after End) between `stop()` returning and the detached archive
    /// completing, the session is lost. With calculateTrainingLoad bounded by
    /// a 1.5 s timeout, the synchronous archive only adds ~200 ms — well
    /// inside the iOS background-task budget.
    func finalizeSession(
        rrPoints: [RRPoint],
        stopDate: Date,
        hrrSamples: [HRRSample]
    ) async -> (session: HRVSession, saveOutcome: WorkoutSaveOutcome) {
        guard var session = recording.session, let startDate = recording.startDate else {
            debugLog("[WorkoutRecorder.finalize] no current session or start date — nothing to finalize or archive", level: .warning)
            return (HRVSession(sessionType: .workout), .notArchived)
        }
        var stages = FinalizeStageTimes()
        let analysis = analyzeWorkoutForFinalize(rrPoints: rrPoints, session: session, startDate: startDate)
        stages.mark("analysis")
        var metadata = makeBaseMetadata(session: session, sport: analysis.sport, computed: analysis.computed)
        await buildFinalizeMetadata(
            &metadata, analysis: analysis, rrPoints: rrPoints,
            startDate: startDate, stopDate: stopDate, hrrSamples: hrrSamples
        )
        stages.mark("metadata")
        await attachRecordAndLoad(to: &session, metadata: &metadata, analysis: analysis, rrPoints: rrPoints, startDate: startDate, stopDate: stopDate, stages: &stages)
        let outcome = sessionLifecycle.archive(session: session)
        stages.mark("archive")
        debugLog("[Recorder.finalize] stage times: \(stages.summary)")
        return (session, outcome)
    }

    /// Finalize's classification, coach context and training snapshot, each
    /// timed into `stages`.
    private func attachRecordAndLoad(
        to session: inout HRVSession, metadata: inout WorkoutMetadata, analysis: FinalizeAnalysis,
        rrPoints: [RRPoint], startDate: Date, stopDate: Date, stages: inout FinalizeStageTimes
    ) async {
        classifySessionAndAttachData(
            session: &session, metadata: &metadata, series: analysis.series,
            rrPoints: rrPoints, stopDate: stopDate,
            activeSeconds: TimeInterval(recording.pauseTimeline.activeSeconds(sessionStart: startDate, now: stopDate))
        )
        attachAIContextSnapshot(to: &session, sport: analysis.sport, stopDate: stopDate)
        stages.mark("classify+context")
        await attachTrainingSnapshot(to: &session, stopDate: stopDate)
        stages.mark("trainingLoad")
    }

    /// Finalize stages 2–11 — every metadata mutation between the base
    /// metadata and session classification, in dependency order.
    private func buildFinalizeMetadata(
        _ metadata: inout WorkoutMetadata,
        analysis: FinalizeAnalysis,
        rrPoints: [RRPoint],
        startDate: Date,
        stopDate: Date,
        hrrSamples: [HRRSample]
    ) async {
        applyElevationMetrics(to: &metadata)
        attachSensorTrace(to: &metadata, sport: analysis.sport, startDate: startDate, stopDate: stopDate)
        applyAnalyzerMetrics(to: &metadata, computed: analysis.computed, hrrSamples: hrrSamples)
        await backfillHRAndAttachSamples(metadata: &metadata, startDate: startDate, stopDate: stopDate)
        metadata.pauseSpans = WorkoutPauseSpan.spans(of: recording.pauseTimeline)
        applyPowerAggregates(to: &metadata, sport: analysis.sport, startDate: startDate, stopDate: stopDate)
        applyRouteTRIMPEstimate(to: &metadata, sport: analysis.sport)
        applyRowingTelemetry(to: &metadata, sport: analysis.sport)
        attachWeatherSnapshot(to: &metadata, sport: analysis.sport, weather: services.weatherService)
        attachAnalysisSnapshot(
            to: &metadata, sport: analysis.sport, rrPoints: rrPoints,
            startDate: startDate, stopDate: stopDate, userMaxHR: analysis.userMaxHR
        )
        // The snapshot and the AI snapshot's max heart rate are built from
        // these settings; the METs load from the rows as saved.
        metadata.recordProfileFigures(of: settings)
        metadata.storeMETLoad()
    }

    /// Carries the analyzer-stage outputs into the later finalize stages.
    private struct FinalizeAnalysis {
        let series: RRSeries?
        let sport: Sport
        let userMaxHR: Int
        let computed: WorkoutMetadata
    }

    /// Finalize stage 1 — RR series construction + WorkoutAnalyzer pass.
    ///
    /// Runs WorkoutAnalyzer against the captured inputs to produce metrics.
    /// The user's physiological max HR is passed so TRIMP / hrTSS normalise
    /// against the true ceiling rather than session peak — otherwise a hot /
    /// fast walk inflates %HRmax fractions and scores like an interval set.
    private func analyzeWorkoutForFinalize(rrPoints: [RRPoint], session: HRVSession, startDate: Date) -> FinalizeAnalysis {
        let series = rrPoints.isEmpty
            ? nil
            : RRSeries(points: rrPoints, sessionId: session.id, startDate: startDate)
        let sport = session.sport ?? .run
        let settings = settings
        let userMaxHR = settings.effectiveMaxHR
        let computed = WorkoutAnalyzer.analyze(
            sport: sport,
            rrPoints: rrPoints,
            startDate: startDate,
            track: recording.location?.track ?? [],
            userMaxHR: userMaxHR,
            userRestingHR: settings.effectiveRestingHR,
            userLTHR: settings.effectiveLTHR,
            sex: WorkoutAnalyzer.BanisterSex(settings.biologicalSex),
            splitDistanceMeters: Self.splitDistanceMeters(),
            pauses: recording.location?.trackPauses ?? WorkoutAnalyzer.TrackPauses()
        )
        return FinalizeAnalysis(series: series, sport: sport, userMaxHR: userMaxHR, computed: computed)
    }

    /// Split bucket size follows the user's unit preference: imperial users
    /// want mile splits, metric users want kilometre splits. Emitting km
    /// splits unconditionally gets them mislabelled as "mi" on imperial —
    /// a 6.35 km walk shows "mi 1..mi 6" for a 3.95 mi walk.
    private static func splitDistanceMeters() -> Double {
        UnitsPreferenceStore.current.resolved == .imperial ? UnitConstants.metersPerMile : 1000.0
    }

    /// Finalize stage 2 — base metadata + the session's distance and the
    /// sensor it came from.
    private func makeBaseMetadata(session: HRVSession, sport: Sport, computed: WorkoutMetadata) -> WorkoutMetadata {
        // Merge computed metrics with any pre-existing metadata (sport came in
        // at start). HRR samples are tacked on from the capture service.
        var metadata = session.workoutMetadata ?? WorkoutMetadata(sport: sport)
        let distance = finalDistance(sport: sport, computed: computed)
        metadata.distanceMeters = distance.meters
        metadata.distanceSource = distance.source
        return metadata
    }

    /// Race a value-returning async operation against a timeout.
    /// Returns the operation's result if it completes in time, or
    /// nil if the timeout fires first. The caller stops waiting at the
    /// timeout; the operation runs on unawaited (Swift can't cancel a
    /// HealthKit query). Not a task group, which waits for every child
    /// before it returns and so would hold the End button for the full
    /// HealthKit cold start. Used to bound `finalizeSession`.
    static func runWithTimeout<T: Sendable>(
        seconds: TimeInterval,
        _ operation: @Sendable @escaping () async -> T
    ) async -> T? {
        await Emuqu.runWithTimeout(seconds: seconds, operation: operation)
    }
}

// MARK: - File-scope helpers
//
// Each names no member of `WorkoutFinalizer` and calls nothing on it, so
// none needs to be inside the type.

@MainActor
/// Finalize stage — persist the live weather snapshot for the
/// heat-acclimatization model. The weather is already in memory
/// (`WeatherService.current`, refreshed each ~30 min during the
/// workout); this is purely wiring it into the archived record before
/// it evaporates. Outdoor sports only — indoor sessions carry no heat
/// stimulus and would otherwise capture stale ambient weather.
private func attachWeatherSnapshot(to metadata: inout WorkoutMetadata, sport: Sport, weather: WeatherService) {
    guard sport.usesGPS, let live = weather.current else { return }
    metadata.weatherSnapshot = WorkoutWeatherSnapshot(
        temperatureC: live.temperatureC,
        apparentTemperatureC: live.apparentTemperatureC,
        relativeHumidityPercent: live.humidityPercent,
        windKMH: live.windKMH,
        conditions: live.conditions,
        observedAt: live.observedAt,
        backfilled: false
    )
}

/// How long each finalize stage took, logged once per stop, so the debug log
/// shows which stage holds up the Stop screen.
struct FinalizeStageTimes {
    private var last = Date()
    private var parts: [String] = []

    mutating func mark(_ stage: String) {
        let now = Date()
        parts.append("\(stage)=\(String(format: "%.2f", now.timeIntervalSince(last)))s")
        last = now
    }

    var summary: String { parts.joined(separator: " ") }
}

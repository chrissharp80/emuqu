import CoreLocation
import Foundation

/// Reconstructs a complete `HRVSession` for an interrupted workout from
/// the on-disk backups (`RawRRBackup` for HR + `WorkoutTrackBackup` for
/// GPS / per-tick samples / barometer) so the user doesn't lose the
/// minutes of motion they captured before a crash, force-quit, or
/// strap battery death.
///
/// The non-recovery path of this work lives in
/// `WorkoutRecorder.finalizeSession` — that function is the authoritative
/// source for "given live session inputs, produce a `WorkoutMetadata`."
/// Keeping the recovery path in a separate service means one bug-fix in
/// the analyzer flow has to land in two places, but the alternative —
/// re-instantiating the entire `WorkoutRecorder` graph just to re-run
/// finalize — is far worse: it would auto-start sensors, request
/// HealthKit auth, allocate background-audio sessions, etc. just to
/// finish a recording that's already over.
///
/// The split is therefore: live-recorder owns the live path; this
/// service owns the cold-recovery path; both call into `WorkoutAnalyzer`
/// (the pure-value engine) so the actual metric math is shared.
@MainActor
enum WorkoutRecoveryService {
    /// Outcome of a recovery attempt. The `session` is what the caller
    /// surfaces. `wasArchived` is false when the local archive write threw:
    /// nothing was saved and no iCloud upload was started, and the backups
    /// are kept so the workout can still be recovered from Lost Sessions.
    struct Outcome {
        let session: HRVSession
        let wasArchived: Bool
        /// User-facing reason copy, suitable for the launch alert
        /// success message ("Recovered 24 min, 1.28 mi at TRIMP 87.").
        let summaryLine: String
        /// The exact beats the trailing-rest trim cut from the beats the
        /// rebuild worked from (`resolvedRR`), on the workout's clock; empty
        /// when it cut none. Not in `session`: a caller that marks a strap
        /// recording saved keeps these first.
        let droppedTail: [RRPoint]
    }

    /// Run the same analyzer the live path uses. It's pure-value, so
    /// the result is identical to what would have come out of
    /// `WorkoutRecorder.finalizeSession` if the user had tapped Stop
    /// at the moment of interruption.
    nonisolated private static func runAnalyzer(
        sport: Sport,
        rrPoints: [RRPoint],
        startDate: Date,
        track: [CLLocation],
        settings: UserSettings,
        unitsPreference: UnitsPreference,
        pauses: WorkoutAnalyzer.TrackPauses = WorkoutAnalyzer.TrackPauses()
    ) -> WorkoutMetadata {
        let banisterSex = WorkoutAnalyzer.BanisterSex(settings.biologicalSex)
        return WorkoutAnalyzer.analyze(
            sport: sport,
            rrPoints: rrPoints,
            startDate: startDate,
            track: track,
            userMaxHR: settings.effectiveMaxHR,
            userRestingHR: settings.effectiveRestingHR,
            userLTHR: settings.effectiveLTHR,
            sex: banisterSex,
            splitDistanceMeters: unitsPreference == .imperial ? UnitConstants.metersPerMile : 1000.0,
            pauses: pauses
        )
    }

    /// The on-disk raw-RR backup for a session, or nil when it cannot be
    /// read. A missing or unreadable backup is a normal recovery outcome —
    /// the strap or override points may still carry the workout — so this
    /// logs and degrades rather than propagating.
    nonisolated private static func loadRRBackup(
        _ rawBackup: RawRRBackup,
        sessionId: UUID
    ) -> RawRRBackup.BackupEntry? {
        do {
            return try rawBackup.retrieve(sessionId)
        } catch {
            debugLog("[WorkoutRecovery] RR backup retrieve failed for \(sessionId.uuidString.prefix(8)): \(error)")
            return nil
        }
    }

    /// Assembles the recovered `HRVSession` from the rebuilt beat series and
    /// metadata.
    ///
    /// Note: `HRVSession.sport` is a computed property derived from
    /// `workoutMetadata.sport`, so the sport choice flows through metadata —
    /// there is no separate `session.sport = ...` assignment to make.
    private static func buildRecoveredSession(
        sessionId: UUID,
        startDate: Date,
        endDate: Date,
        rrPoints: [RRPoint],
        metadata: WorkoutMetadata
    ) -> HRVSession {
        let series: RRSeries? = rrPoints.isEmpty
            ? nil
            : RRSeries(points: rrPoints, sessionId: sessionId, startDate: startDate)

        var session = HRVSession(
            id: sessionId,
            startDate: startDate,
            endDate: endDate,
            // Recovered sessions surface as complete so they reach the
            // dashboard + iCloud. The `partialDataReason` flag tells the UI
            // to render the "Estimated" badge.
            state: .complete,
            sessionType: .workout,
            rrSeries: series,
            analysisResult: nil,
            artifactFlags: nil
        )
        session.workoutMetadata = metadata
        return session
    }

    /// Saved-route TRIMP extrapolation. Same path the live finalize uses —
    /// `RouteTRIMPEstimator` covers crash-recovery and live-strap-dropout
    /// cases identically. A recovered recording stopped when the app did, so
    /// its distance may fall short of the route the user finished
    /// (`distanceMayBeTruncated`).
    private static func attachRouteExtrapolation(
        to metadata: inout WorkoutMetadata,
        track: [CLLocation],
        sport: Sport,
        archive: SessionArchive,
        savedRouteStore: SavedRouteStore
    ) {
        guard let extrap = RouteTRIMPEstimator.estimate(
            track: track,
            sport: sport,
            recordedTRIMP: metadata.luciaTRIMP,
            recordedDistance: metadata.distanceMeters,
            distanceMayBeTruncated: true,
            archive: archive,
            savedRouteStore: savedRouteStore
        ) else { return }
        metadata.extrapolatedTRIMP = extrap.estimatedTRIMP
        metadata.extrapolationConfidence = extrap.confidence
        metadata.extrapolationRouteName = extrap.routeName
        metadata.extrapolationRouteFromAppleHealth = extrap.routeMayBeFromAppleHealth
    }

    /// Builds the analysis snapshot the post-summary expects, so recovered
    /// workouts open the same way as live-finalized ones, notes which of its
    /// figures rest on a profile value Apple Health filled in, and stores the
    /// METs load of the rows as they now stand.
    private static func attachAnalysisSnapshot(
        to metadata: inout WorkoutMetadata,
        sport: Sport,
        durationSec: TimeInterval,
        rrPoints: [RRPoint],
        settings: UserSettings
    ) {
        let snapshotInputs = WorkoutAnalysisSnapshotBuilder.Inputs(
            sport: sport,
            durationSec: durationSec,
            distanceMeters: metadata.distanceMeters,
            elevationGainMeters: metadata.elevationGainMeters,
            elevationLossMeters: metadata.elevationLossMeters,
            meanHR: Self.plausibleMeanHeartRate(rrPoints),
            userMaxHR: settings.effectiveMaxHR,
            bodyWeightKg: settings.effectiveBodyWeightKg,
            activeKilocalories: metadata.activeKilocalories,
            samples: metadata.samples ?? [],
            splits: metadata.splits ?? [],
            load: metadata.preferredTrainingLoad(ftp: .current(settings), heartRate: WorkoutLoadRestingHR.anchors)?.value,
            decouplingPercent: metadata.decouplingPercent
        )
        metadata.analysisSnapshot = WorkoutAnalysisSnapshotBuilder.build(snapshotInputs)
        metadata.noteProfileFiguresRebuilt(with: CloudSessionPayload.ProfileFromAppleHealth(settings))
        metadata.storeMETLoad()
    }

    /// The sensor trace, and the elevation measured along the GPS track when
    /// no barometer reading was kept.
    private static func attachSensorTraceAndElevation(to metadata: inout WorkoutMetadata, prepared: Prepared, recovered: RecoveredWorkout) {
        attachSensorTrace(to: &metadata, prepared: prepared, recovered: recovered)
        guard recovered.baroSamples.isEmpty else { return }
        applyGPSElevation(to: &metadata, track: recovered.track, starts: recovered.trackSegmentStarts)
    }

    /// Recover an interrupted workout. Returns `nil` if there's nothing
    /// usable on disk for the session (no RR backup AND no track
    /// backup, or no source says when it started) — the caller can then fall through to the existing
    /// HRV-style `recoverFromBackup` path.
    ///
    /// The stores come from the caller: the archive and backups it reads
    /// and writes, the saved routes a recovered route is matched against, and
    /// the settings the analysis is run with.
    static func recover(
        sessionId: UUID,
        reason: PartialDataReason,
        archive: SessionArchive,
        rawBackup: RawRRBackup,
        cloudSyncManager: CloudKitSyncManager,
        workoutTrackBackup: WorkoutTrackBackup,
        savedRouteStore: SavedRouteStore,
        settingsManager: SettingsManager,
        unitsPreference: UnitsPreference? = nil,
        strapRRPoints: [RRPoint]? = nil,
        /// When set, rebuild from EXACTLY these RR points (already merged +
        /// clipped by the caller) instead of re-merging disk + strap. Used by
        /// the review/trim flow to re-finalize a recovered workout at a
        /// user-chosen end without pulling the strap's recording again (the
        /// merged beats are already in the archived session).
        overrideRRPoints: [RRPoint]? = nil,
        /// Whether to DELETE the on-disk GPS/track backup after archiving.
        /// Default false: an unreviewed recovery KEEPS its backups so the
        /// session is always re-recoverable until the user accepts it. The
        /// review's Save passes true (the user confirmed — safe to clean up).
        discardBackupsOnAccept: Bool = false,
        /// When set, use THIS GPS track instead of the on-disk one — the path
        /// for recovering a route from the Apple Watch (HealthKit) when the
        /// phone's GPS died mid-workout. Distance/splits recompute from it,
        /// and nothing is taken across a join between its segments.
        overrideTrack: SegmentedTrack? = nil,
        /// Apply the trailing-rest auto-trim to `overrideRRPoints` too. Used by
        /// the strap-augment path (the merged strap recording still has the
        /// post-workout tail). The manual trim/Save passes false — the user
        /// already chose the exact end.
        autoTrimOverride: Bool = false,
        /// Force the workout distance (meters) instead of computing it from the
        /// track — used to recover a crash-shortened distance from HealthKit's
        /// passive walking/running total (Watch/iPhone log it without GPS).
        overrideDistanceMeters: Double? = nil,
        /// The end the user chose on the review or trim card, seconds from
        /// the start on the wall clock. The rebuild ends there whatever the
        /// beats, track and samples say: with `overrideRRPoints` alone the
        /// end was the last kept beat, which after a strap dropout or a dead
        /// strap is earlier than the end the user saw and saved.
        overrideEndSec: Double? = nil
    ) async -> Outcome? {
        let deps = Dependencies(
            archive: archive, rawBackup: rawBackup, cloudSyncManager: cloudSyncManager,
            workoutTrackBackup: workoutTrackBackup, savedRouteStore: savedRouteStore,
            settingsManager: settingsManager,
            unitsPreference: unitsPreference ?? UnitsPreferenceStore.current.resolved
        )
        let overrides = Overrides(
            strapRRPoints: strapRRPoints, rrPoints: overrideRRPoints, track: overrideTrack,
            autoTrim: autoTrimOverride, distanceMeters: overrideDistanceMeters,
            discardBackupsOnAccept: discardBackupsOnAccept, endSec: overrideEndSec
        )
        guard let prepared = await Self.prepare(sessionId: sessionId, reason: reason, deps: deps, overrides: overrides) else {
            return nil
        }
        return await Self.rebuild(sessionId: sessionId, reason: reason, prepared: prepared, overrides: overrides, deps: deps)
    }

    /// The stores one recovery reads and writes.
    struct Dependencies {
        let archive: SessionArchive
        let rawBackup: RawRRBackup
        let cloudSyncManager: CloudKitSyncManager
        let workoutTrackBackup: WorkoutTrackBackup
        let savedRouteStore: SavedRouteStore
        let settingsManager: SettingsManager
        let unitsPreference: UnitsPreference
    }

    /// The caller-supplied steering for a re-finalize, grouped so the
    /// rebuild stages can pass them along as one value.
    struct Overrides {
        let strapRRPoints: [RRPoint]?
        let rrPoints: [RRPoint]?
        let track: SegmentedTrack?
        let autoTrim: Bool
        let distanceMeters: Double?
        let discardBackupsOnAccept: Bool
        /// The user-chosen end, seconds from the start (`overrideEndSec`).
        let endSec: Double?
    }

    /// What was found on disk for this session.
    struct Prepared {
        let workoutRecord: WorkoutTrackBackup.Recovered?
        let rrEntry: RawRRBackup.BackupEntry?
        let existingSession: HRVSession?
    }

    /// Pull the workout-side artefacts and the RR data. Both are file reads
    /// and decodes with no dependency on each other; for a long workout they
    /// are every GPS fix and every beat, so they run off the main actor,
    /// which recovery holds from the launch alert and from launch
    /// auto-recovery. Nil means nothing is recoverable — the caller falls
    /// back to the HRV path.
    ///
    /// When re-finalizing an already-recovered session (the trim/Save path),
    /// its on-disk GPS backup may already be gone — the archived session is
    /// loaded as a fallback so a trim never loses sport/start/distance.
    private static func prepare(
        sessionId: UUID, reason: PartialDataReason, deps: Dependencies, overrides: Overrides
    ) async -> Prepared? {
        let trackBackup = deps.workoutTrackBackup
        let rawBackup = deps.rawBackup
        let (workoutRecord, rrEntry) = await Task.detached(priority: .userInitiated) {
            (trackBackup.retrieve(sessionId), Self.loadRRBackup(rawBackup, sessionId: sessionId))
        }.value
        debugLog("[WorkoutRecovery] start sessionId=\(sessionId.uuidString.prefix(8)) reason=\(reason.rawValue) hasTrack=\(workoutRecord != nil) hasRR=\(rrEntry != nil) trackPoints=\(workoutRecord?.track.count ?? 0) rrPoints=\(rrEntry?.points.count ?? 0)")
        // Both empty AND no strap recording = nothing to recover. A rebuild of
        // an archived copy (`overrides.rrPoints`, even none for a workout with
        // no heart rate) works from that copy's own streams.
        if workoutRecord == nil, rrEntry == nil,
           overrides.strapRRPoints?.isEmpty ?? true, overrides.rrPoints == nil {
            debugLog("[WorkoutRecovery] aborting — no on-disk backup or strap recording for session", level: .warning)
            return nil
        }
        return Prepared(
            workoutRecord: workoutRecord,
            rrEntry: rrEntry,
            existingSession: overrides.rrPoints != nil ? deps.archive.retrieveOrLog(sessionId) : nil
        )
    }

    private static func rebuild(
        sessionId: UUID, reason: PartialDataReason, prepared: Prepared,
        overrides: Overrides, deps: Dependencies
    ) async -> Outcome? {
        guard let startDate = Self.knownStartDate(prepared) else {
            debugLog("[WorkoutRecovery] aborting — no backup or archived copy says when the workout started", level: .warning)
            return nil
        }
        let recovered = Self.resolveRecovered(sessionId: sessionId, startDate: startDate, prepared: prepared, overrides: overrides)
        guard Self.hasRecoverableData(recovered) else {
            debugLog("[WorkoutRecovery] aborting — the backup holds no beats, track points or samples past the start", level: .warning)
            return nil
        }
        let metadata = await Self.assembleMetadata(
            recovered: recovered, reason: reason, overrides: overrides, prepared: prepared, deps: deps
        )
        var session = Self.buildRecoveredSession(
            sessionId: sessionId, startDate: recovered.startDate, endDate: recovered.endDate,
            rrPoints: recovered.rrPoints, metadata: metadata
        )
        Self.carryArchived(into: &session, recovered: recovered, deps: deps)
        return Self.persist(session, metadata: session.workoutMetadata ?? metadata, recovered: recovered, overrides: overrides, deps: deps)
    }

    /// When the workout started: the track header, else the archived copy,
    /// else the RR backup's capture date. Nil when none of them is there —
    /// strap or override beats are timed from the start, so anchoring them
    /// to the moment of recovery would date the workout wrongly.
    private static func knownStartDate(_ prepared: Prepared) -> Date? {
        prepared.workoutRecord?.header.startDate ?? prepared.existingSession?.startDate ?? prepared.rrEntry?.captureDate
    }

    /// What the rebuild cannot recompute, from the archived copy it replaces.
    /// That can bring the per-second samples back (a saved workout's track
    /// backup is gone), so the analysis snapshot, built from the rebuild's own
    /// samples, is built again over the samples the session now holds. When
    /// the archived copy was in Apple Health, its export stamp is dropped
    /// (`carryForward`) and the next backfill is told to look again, so the
    /// rebuild replaces the copy there.
    private static func carryArchived(into session: inout HRVSession, recovered: RecoveredWorkout, deps: Dependencies) {
        guard deps.archive.store.exists(session.id), let archived = deps.archive.retrieveOrLog(session.id) else { return }
        Self.carryForward(from: archived, into: &session)
        if Self.wasExportedByEmuqu(archived) { HealthKitBackfill.requestBackfillRescan() }
        guard var metadata = session.workoutMetadata else { return }
        Self.applyKeptSampleFields(to: &metadata, recovered: recovered, archived: archived, settings: deps.settingsManager.settings)
        Self.attachAnalysisSnapshot(
            to: &metadata, sport: recovered.sport, durationSec: recovered.durationSec,
            rrPoints: recovered.rrPoints, settings: deps.settingsManager.settings
        )
        session.workoutMetadata = metadata
    }

    /// Something to save: a crash seconds into a workout leaves a header with
    /// no beats, track points or samples, and saving it made a completed
    /// 0-minute workout.
    private static func hasRecoverableData(_ recovered: RecoveredWorkout) -> Bool {
        let hasData = !recovered.rrPoints.isEmpty || !recovered.track.isEmpty || !recovered.liveSamples.isEmpty
        return hasData && recovered.endDate > recovered.startDate
    }

    /// The timeline and sample streams the rebuild works from.
    /// `durationSec` is the active time, the pauses left out, as a finished
    /// workout counts it.
    struct RecoveredWorkout {
        let sport: Sport
        let startDate: Date
        let endDate: Date
        let durationSec: TimeInterval
        /// The pauses the crash backup holds, ended at `endDate`.
        let pauses: PauseTimeline
        let rrPoints: [RRPoint]
        /// The beats the trailing-rest trim cut (`ResolvedRR.droppedTail`).
        let droppedTail: [RRPoint]
        let track: [CLLocation]
        /// The fixes of `track` that begin a new recorded segment
        /// (`TrackSegments`); empty for the phone's own continuous track.
        let trackSegmentStarts: [Int]
        /// Offsets the source marked as rows whose heart rate came from Apple
        /// Health, including rows past a trimmed end.
        let backupHealthKitHROffsets: [Int]
        /// Offsets the source marked as rows whose distance or pace the
        /// pedometer measured; nil when it did not mark them.
        let backupPedometerOffsets: [Int]?
        let liveSamples: [WorkoutSample]
        let baroSamples: [WorkoutTrackBackup.PersistedBaro]
    }

    /// A trim moves the end in; the per-tick and barometer streams are cut to
    /// it like the beats and the track, so charts and elevation stop there.
    /// The end is placed on the wall clock (`resolveEndDate`), the pauses the
    /// backup holds are closed at it, and the active time leaves them out.
    /// The streams are the backup's, or the archived copy's own once its
    /// backups are gone (`sourceStreams`), so every figure is recomputed from
    /// what the trim keeps.
    private static func resolveRecovered(
        sessionId: UUID, startDate: Date, prepared: Prepared, overrides: Overrides
    ) -> RecoveredWorkout {
        let streams = Self.sourceStreams(prepared, overrideTrack: overrides.track)
        let (rawTrack, liveSamples, baroSamples) = (streams.track, streams.samples, streams.baroSamples)
        let rr = Self.resolvedRR(
            diskPoints: prepared.rrEntry?.points ?? [], strapPoints: overrides.strapRRPoints, overridePoints: overrides.rrPoints,
            autoTrimOverride: overrides.autoTrim, sessionId: sessionId, startDate: startDate)
        let pauseEvents = Self.pauseEvents(prepared, startDate: startDate)
        let endDate = overrides.endSec.map { startDate.addingTimeInterval($0) } ?? Self.resolveEndDate(
            startDate: startDate, rrPoints: rr.points, track: rawTrack, liveSamples: liveSamples, baroSamples: baroSamples,
            rrEndIsFinal: rr.endIsFinal, pauses: .restored(from: pauseEvents, endingAt: .distantFuture))
        let pauses = PauseTimeline.restored(from: pauseEvents, endingAt: endDate)
        let durationSec = max(1, Double(pauses.activeSeconds(sessionStart: startDate, now: endDate)))
        return RecoveredWorkout(
            sport: Self.recoveredSport(prepared), startDate: startDate, endDate: endDate,
            durationSec: durationSec, pauses: pauses, rrPoints: rr.points, droppedTail: rr.droppedTail,
            track: Self.clipTrack(rawTrack, isOverride: overrides.track != nil, endDate: endDate), trackSegmentStarts: streams.trackSegmentStarts,
            backupHealthKitHROffsets: streams.healthKitHROffsets, backupPedometerOffsets: streams.pedometerOffsets,
            liveSamples: liveSamples.filter { Double($0.offsetSec) <= durationSec },
            baroSamples: baroSamples.filter { $0.timestamp <= endDate }
        )
    }

    private static func recoveredSport(_ prepared: Prepared) -> Sport {
        prepared.workoutRecord?.header.sport ?? prepared.existingSession?.workoutMetadata?.sport ?? .run
    }

    /// `runAnalyzer` over the recovered beats and track, on a background task.
    /// The track steps laid down while paused are left out of the distance
    /// and time (`trackPauses(of:windows:)`), as the live recorder does.
    private static func analyzedOffMain(
        _ recovered: RecoveredWorkout, settings: UserSettings, unitsPreference: UnitsPreference
    ) async -> WorkoutMetadata {
        let (sport, rrPoints, startDate, track) = (recovered.sport, recovered.rrPoints, recovered.startDate, recovered.track)
        var pauses = Self.trackPauses(of: track, windows: recovered.pauses.pauseWindows(now: recovered.endDate))
        pauses.breaks = Set(TrackSegments.starts(recovered.trackSegmentStarts, count: track.count))
        return await Task.detached(priority: .userInitiated) {
            Self.runAnalyzer(
                sport: sport, rrPoints: rrPoints, startDate: startDate,
                track: track, settings: settings, unitsPreference: unitsPreference, pauses: pauses
            )
        }.value
    }

    /// A distance measured along the rebuild's track is Apple Health's when
    /// the track is: a route read from an Apple Watch workout
    /// (`Overrides.track`), or the stored route of a workout whose distance
    /// or route already was Apple Health's, which may be one.
    static func markAppleHealthTrackDistance(in metadata: inout WorkoutMetadata, overrides: Overrides, archived: HRVSession?) {
        let archivedMetadata = archived?.workoutMetadata
        let trackIsAppleHealths = overrides.track != nil || archivedMetadata?.distanceSource == .appleHealth
            || archivedMetadata?.routeMayBeFromAppleHealth == true
        guard metadata.distanceSource == .gps, trackIsAppleHealths else { return }
        metadata.distanceSource = .appleHealth
    }

    /// What the rebuild took from Apple Health, marked so the iCloud upload
    /// and a provider that may train on its input leave it out: the distance
    /// (`markAppleHealthTrackDistance`), and a route read from Apple Health
    /// (`trackIsFromAppleHealth`) with the elevation measured along it when no
    /// barometer reading was kept (`applyGPSElevation`). Both marks are
    /// written on every rebuild, false when the phone measured them or there
    /// is no route, so an unmarked rebuilt workout is one saved before the
    /// marks were kept (`WorkoutMetadata.routeMayBeFromAppleHealth`).
    static func markAppleHealthReadings(
        in metadata: inout WorkoutMetadata, recovered: RecoveredWorkout, overrides: Overrides, prepared: Prepared
    ) {
        markAppleHealthTrackDistance(in: &metadata, overrides: overrides, archived: prepared.existingSession)
        let fromAppleHealth = metadata.gpsPolyline != nil && trackIsFromAppleHealth(overrides: overrides, prepared: prepared)
        metadata.routeFromAppleHealth = fromAppleHealth
        metadata.elevationFromAppleHealth = fromAppleHealth && recovered.baroSamples.isEmpty
    }

    /// Whether the rebuild's track was read from Apple Health: an Apple Watch
    /// workout's route (`Overrides.track`), or, with no crash backup to take
    /// the phone's own track from, the stored route of a workout whose route
    /// was one (`sourceStreams`).
    static func trackIsFromAppleHealth(overrides: Overrides, prepared: Prepared) -> Bool {
        if overrides.track != nil { return true }
        return prepared.workoutRecord == nil && prepared.existingSession?.workoutMetadata?.routeMayBeFromAppleHealth == true
    }

    /// The figures recomputed from the kept samples (`applySampleDerivedFields`)
    /// over the rebuild's active time, at the FTP the workout was scored
    /// with, else the user's for the sport, and each split's mean α1 as the
    /// live finalize gives it.
    private static func applyKeptSampleFields(
        to metadata: inout WorkoutMetadata, recovered: RecoveredWorkout, archived: HRVSession?, settings: UserSettings
    ) {
        let ftp = archived?.workoutMetadata?.ftpAtTimeOfSession ?? WorkoutAIContextBuilder.sportFTP(for: recovered.sport, settings: settings)
        Self.applySampleDerivedFields(to: &metadata, activeSeconds: recovered.durationSec, ftp: ftp)
        if let splits = metadata.splits, let samples = metadata.samples {
            metadata.splits = WorkoutAnalyzer.enrichSplitsWithAlpha1(
                splits: splits, samples: samples, startDate: recovered.startDate, track: recovered.track
            )
        }
    }

    /// The marked offsets that name a kept row, sorted, or nil when none do:
    /// a trim drops the markers of the rows it cuts.
    static func healthKitHROffsets(_ offsets: [Int], in samples: [WorkoutSample]) -> [Int]? {
        let kept = Set(samples.map(\.offsetSec)).intersection(offsets)
        return kept.isEmpty ? nil : kept.sorted()
    }

    /// Run the analyzer and dress the result up as stored metadata.
    ///
    /// The rows the crash backup marked as heart rate from Apple Health keep
    /// their markers, so the iCloud upload leaves that heart rate out, and
    /// the rows it marked as the pedometer's keep theirs.
    ///
    /// Re-finalizing with the GPS backup already gone (a trim of a saved
    /// workout) works from the archived copy's stored track and samples
    /// (`sourceStreams`), so distance, route, splits and elevation are those
    /// of the kept part.
    ///
    /// The analyzer pass walks every beat and GPS fix of the workout, so it
    /// runs off the main actor.
    private static func assembleMetadata(
        recovered: RecoveredWorkout, reason: PartialDataReason, overrides: Overrides,
        prepared: Prepared, deps: Dependencies
    ) async -> WorkoutMetadata {
        let settings = deps.settingsManager.settings
        let computed = await Self.analyzedOffMain(recovered, settings: settings, unitsPreference: deps.unitsPreference)
        var metadata = Self.buildMetadata(
            sport: recovered.sport, computed: computed, baroSamples: recovered.baroSamples,
            liveSamples: recovered.liveSamples, reason: reason,
            overrideDistanceMeters: overrides.distanceMeters
        )
        Self.markAppleHealthReadings(in: &metadata, recovered: recovered, overrides: overrides, prepared: prepared)
        metadata.healthKitHROffsets = Self.healthKitHROffsets(recovered.backupHealthKitHROffsets, in: recovered.liveSamples)
        metadata.pedometerOffsets = WorkoutMetadata.pedometerOffsets(recovered.backupPedometerOffsets, in: recovered.liveSamples)
        metadata.pauseSpans = WorkoutPauseSpan.spans(of: recovered.pauses)
        metadata.activeSeconds = recovered.durationSec
        Self.attachSensorTraceAndElevation(to: &metadata, prepared: prepared, recovered: recovered)
        Self.attachRouteExtrapolation(to: &metadata, track: recovered.track, sport: recovered.sport, archive: deps.archive, savedRouteStore: deps.savedRouteStore)
        Self.applyKeptSampleFields(to: &metadata, recovered: recovered, archived: prepared.existingSession, settings: settings)
        metadata.recordProfileFigures(of: settings)
        Self.attachAnalysisSnapshot(to: &metadata, sport: recovered.sport, durationSec: recovered.durationSec, rrPoints: recovered.rrPoints, settings: settings)
        return metadata
    }

    /// Archive synchronously so we know we succeeded before clearing the
    /// persisted-state guard. Best-effort iCloud upload runs detached.
    ///
    /// The GPS/track backup survives until the user ACCEPTS the recovered
    /// session (review Save). Discarding it here on an unreviewed recovery
    /// leaves a wrong/over-long recovery with nothing to re-recover from.
    ///
    /// Even on an accepted recovery the track backup goes only once the
    /// archived copy holds its rows up to the chosen end
    /// (`WorkoutTrackBackup.discard(_:ifCoveredBy:trackReplaced:)`); an Apple
    /// Watch route put in place of the recorded track is not counted against
    /// it.
    ///
    /// On archive failure the backups are NOT cleared — the data is the last
    /// thing we have — and the half-built session is surfaced so the user at
    /// least sees what was captured.
    private static func persist(
        _ session: HRVSession, metadata: WorkoutMetadata, recovered: RecoveredWorkout,
        overrides: Overrides, deps: Dependencies
    ) -> Outcome {
        let summary = summaryLine(
            for: metadata, durationSec: recovered.durationSec, unitsPreference: deps.unitsPreference
        )
        do {
            try deps.archive.archive(session, skipSameNightMerge: false, requestingReupload: true)
            deps.rawBackup.markAsArchived(session.id)
            if overrides.discardBackupsOnAccept {
                deps.workoutTrackBackup.discard(session.id, ifCoveredBy: session, trackReplaced: overrides.track != nil)
            }
            debugLog("[WorkoutRecovery] archived session \(session.id.uuidString.prefix(8)) sport=\(recovered.sport.rawValue) duration=\(Int(recovered.durationSec))s distance=\(Int(metadata.distanceMeters ?? 0))m TRIMP=\(Int(metadata.luciaTRIMP ?? 0))" + (metadata.extrapolatedTRIMP.map { " extrap=\(Int($0))" } ?? ""))
            let cloudSyncManager = deps.cloudSyncManager
            Task(priority: .utility) { await cloudSyncManager.uploadSession(session) }
            return Outcome(session: session, wasArchived: true, summaryLine: summary, droppedTail: recovered.droppedTail)
        } catch {
            debugLog("[WorkoutRecovery] Archive failed for \(session.id.uuidString.prefix(8)): \(error.localizedDescription)", level: .warning)
            return Outcome(session: session, wasArchived: false, summaryLine: summary, droppedTail: recovered.droppedTail)
        }
    }

    // MARK: - Metadata assembly

    /// Assemble `WorkoutMetadata` from the analyzer output.
    ///
    /// Pure apart from `Date()` for the
    /// recovery stamp, so the mapping from analyzer result to stored metadata
    /// can be checked directly.
    ///
    /// Two rules here are not obvious from the field names:
    ///
    ///   • `overrideDistanceMeters` beats the GPS-derived distance. It carries
    ///     HealthKit's passive walking/running total, which the Watch or phone
    ///     logs even when the app's own GPS track was cut short by the crash,
    ///     and is marked as Apple Health's (`distanceSource`). Guarded on
    ///     `> 0` so a zero never overwrites a real distance.
    ///   • Elevation comes from the barometer, not the track. A pressure
    ///     sensor keeps working when GPS does not, and it is the more accurate
    ///     source for gain/loss regardless.
    private static func applyBarometricElevation(
        to metadata: inout WorkoutMetadata, baroSamples: [WorkoutTrackBackup.PersistedBaro]
    ) {
        guard !baroSamples.isEmpty else { return }
        let tuples: [(timestamp: Date, altitudeMeters: Double)] =
            baroSamples.map { (timestamp: $0.timestamp, altitudeMeters: $0.altitudeMeters) }
        let processed = BarometricAltitudeProcessor.process(samples: tuples)
        metadata.elevationGainMeters = processed.gainMeters
        metadata.elevationLossMeters = processed.lossMeters
    }

    /// No barometer samples: gain and loss from the track's GPS altitude,
    /// with the same 5 m per-fix gate the live recorder's fallback uses
    /// (`WorkoutLocationManager.accumulateGPSElevationFallback`). Left nil
    /// without two fixes, so a trim can still keep the earlier figures.
    private static func applyGPSElevation(to metadata: inout WorkoutMetadata, track: [CLLocation], starts: [Int]) {
        guard track.count > 1 else { return }
        // No climb is taken across a join between segments (`TrackSegments`).
        // A fix with no altitude (a negative vertical accuracy, as a stored
        // polyline without one decodes) adds no climb.
        let deltas = TrackSegments.split(track, starts: starts).flatMap { segment in
            let withAltitude = segment.filter { $0.verticalAccuracy >= 0 }
            return zip(withAltitude, withAltitude.dropFirst()).map { pair in pair.1.altitude - pair.0.altitude }
        }.filter { abs($0) >= 5.0 }
        metadata.elevationGainMeters = deltas.filter { $0 > 0 }.reduce(0, +)
        metadata.elevationLossMeters = -deltas.filter { $0 < 0 }.reduce(0, +)
    }

    static func buildMetadata(
        sport: Sport,
        computed: WorkoutMetadata,
        baroSamples: [WorkoutTrackBackup.PersistedBaro],
        liveSamples: [WorkoutSample],
        reason: PartialDataReason,
        overrideDistanceMeters: Double?
    ) -> WorkoutMetadata {
        var metadata = WorkoutMetadata(sport: sport)
        metadata.distanceMeters = computed.distanceMeters
        metadata.distanceSource = (computed.distanceMeters ?? 0) > 0 ? .gps : nil
        if let forced = overrideDistanceMeters, forced > 0 {
            metadata.distanceMeters = forced
            metadata.distanceSource = .appleHealth
        }
        applyBarometricElevation(to: &metadata, baroSamples: baroSamples)
        metadata.gpsPolyline = computed.gpsPolyline
        metadata.gpsFixTimes = computed.gpsFixTimes
        metadata.gpsSegmentStarts = computed.gpsSegmentStarts
        metadata.splits = computed.splits
        metadata.luciaTRIMP = computed.luciaTRIMP
        metadata.hrTSS = computed.hrTSS
        metadata.decouplingPercent = computed.decouplingPercent
        metadata.efficiencyFactor = computed.efficiencyFactor
        metadata.samples = liveSamples.isEmpty ? nil : liveSamples
        metadata.partialDataReason = reason
        metadata.recoveredAt = Date()
        return metadata
    }

    /// Carry route fields forward from the archived copy when the rebuild
    /// covers the same time and could not recompute them (a distance from
    /// Apple Health's passive total, with no track): they still describe the
    /// workout. Never after a trim, where they describe time it no longer has
    /// (`carryForward`). Each field is filled only when the new value is
    /// absent — a real recomputed value always wins.
    static func backfillRouteFields(into metadata: inout WorkoutMetadata, from existing: WorkoutMetadata) {
        if (metadata.distanceMeters ?? 0) == 0 {
            metadata.distanceMeters = existing.distanceMeters
            metadata.distanceSource = existing.distanceSource
        }
        if metadata.splits?.isEmpty ?? true {
            metadata.splits = existing.splits
            if existing.routeMayBeFromAppleHealth { metadata.routeFromAppleHealth = true }
        }
        if metadata.gpsPolyline == nil {
            metadata.gpsPolyline = existing.gpsPolyline
            metadata.gpsFixTimes = existing.gpsFixTimes
            metadata.gpsSegmentStarts = existing.gpsSegmentStarts
            metadata.routeFromAppleHealth = existing.routeMayBeFromAppleHealth
        }
        backfillElevation(into: &metadata, from: existing)
    }

    /// The archived elevation where the rebuild has none, with its mark when
    /// it was measured along a route read from Apple Health.
    private static func backfillElevation(into metadata: inout WorkoutMetadata, from existing: WorkoutMetadata) {
        guard metadata.elevationGainMeters == nil || metadata.elevationLossMeters == nil else { return }
        if metadata.elevationGainMeters == nil { metadata.elevationGainMeters = existing.elevationGainMeters }
        if metadata.elevationLossMeters == nil { metadata.elevationLossMeters = existing.elevationLossMeters }
        if existing.elevationMayBeFromAppleHealth { metadata.elevationFromAppleHealth = true }
    }

    // MARK: - Pure resolution steps
    //
    // Each is a pure function of its inputs with no I/O, so the recovery
    // decisions are testable without a simulator, a strap, or a disk
    // backup. `recover` keeps the
    // orchestration; these hold the rules.

    static func resolveRRPoints(
        diskPoints: [RRPoint],
        strapPoints: [RRPoint]?,
        overridePoints: [RRPoint]?,
        autoTrimOverride: Bool,
        sessionId: UUID,
        startDate: Date
    ) -> [RRPoint] {
        resolvedRR(
            diskPoints: diskPoints, strapPoints: strapPoints, overridePoints: overridePoints,
            autoTrimOverride: autoTrimOverride, sessionId: sessionId, startDate: startDate
        ).points
    }

    /// Prefer the merged strap + disk series; when the selector can't judge
    /// them, the recovery tie-break decides (`SessionRecoveryMath.longerRecording`).
    private static func mergedPoints(
        diskPoints: [RRPoint], strapPoints: [RRPoint]?, sessionId: UUID, startDate: Date
    ) -> [RRPoint] {
        guard let strap = strapPoints, !strap.isEmpty else { return diskPoints }
        if diskPoints.isEmpty { return strap }
        if let selection = DataSourceSelector.selectBestSource(
            streamingPoints: diskPoints,
            internalPoints: strap,
            sessionId: sessionId,
            sessionStart: startDate
        ) {
            debugLog("[WorkoutRecovery] merged strap(\(strap.count)) + disk(\(diskPoints.count)) → \(selection.points.count) [\(selection.source.rawValue)]")
            return selection.points
        }
        return SessionRecoveryMath.longerRecording(existing: diskPoints, strapRR: strap)
    }

    // MARK: - User-facing copy

    private static func summaryLine(
        for metadata: WorkoutMetadata,
        durationSec: TimeInterval,
        unitsPreference: UnitsPreference
    ) -> String {
        let minutes = Int(durationSec / 60)
        var parts = [String(localized: "Recovered \(minutes) min", bundle: LanguageManager.appBundle)]
        if let m = metadata.distanceMeters, m > 0 {
            parts.append(CoachReportGenerator.formatDistance(m, units: unitsPreference))
        }
        if let t = metadata.luciaTRIMP, t > 0 {
            parts.append(String(localized: "TRIMP \(Int(t.rounded()))", bundle: LanguageManager.appBundle))
        }
        return listFormatter.string(from: parts) ?? parts.joined(separator: ", ")
    }

    /// Joins the summary in the app's language ("A, B and C", "A、B、C").
    private static var listFormatter: ListFormatter {
        let formatter = ListFormatter()
        formatter.locale = LanguageManager.appLocale
        return formatter
    }
}

// MARK: - The beats a rebuild keeps and cuts

extension WorkoutRecoveryService {
    /// The beats a rebuild keeps, the beats its trailing-rest trim cut, and
    /// whether the kept beats' end is the workout's end.
    struct ResolvedRR {
        let points: [RRPoint]
        /// Exactly the beats the trim removed, on the same clock as
        /// `points`; `points + droppedTail` is the series it trimmed.
        let droppedTail: [RRPoint]
        let endIsFinal: Bool
    }

    /// The beats, and whether their end is the workout's end: a user's trim
    /// (`overridePoints`), or a trailing rest cut off the strap's beats,
    /// says where the workout stopped, which outlasting GPS or samples
    /// (the phone left recording after it) must not move. A user's trim
    /// passed in as `overridePoints` was cut by its caller, so only the
    /// auto-trim's cut is returned as `droppedTail`.
    static func resolvedRR(
        diskPoints: [RRPoint],
        strapPoints: [RRPoint]?,
        overridePoints: [RRPoint]?,
        autoTrimOverride: Bool,
        sessionId: UUID,
        startDate: Date
    ) -> ResolvedRR {
        if let override = overridePoints {
            guard autoTrimOverride else { return ResolvedRR(points: override, droppedTail: [], endIsFinal: true) }
            let split = splitTrailingRest(override)
            return ResolvedRR(points: split.kept, droppedTail: split.dropped, endIsFinal: true)
        }
        let merged = mergedPoints(
            diskPoints: diskPoints, strapPoints: strapPoints,
            sessionId: sessionId, startDate: startDate
        )
        let split = splitTrailingRest(merged)
        if !split.dropped.isEmpty {
            debugLog("[WorkoutRecovery] trimmed \(split.dropped.count) trailing rest beats (\(merged.count) → \(split.kept.count))")
        }
        return ResolvedRR(points: split.kept, droppedTail: split.dropped, endIsFinal: !split.dropped.isEmpty)
    }

    /// `trimTrailingRest`, with the exact beats it cut: the trim keeps a
    /// prefix, so the cut is the rest of the series.
    static func splitTrailingRest(_ points: [RRPoint]) -> (kept: [RRPoint], dropped: [RRPoint]) {
        let kept = trimTrailingRest(points)
        return (kept, Array(points[kept.count...]))
    }

    // MARK: - Trailing-rest trim

    /// Rest vs working HR come from percentiles (robust to off-body noise and a
    /// few wild beats): the 10th percentile ≈ resting / strap-on-a-chair, the
    /// 90th ≈ working HR. "Clearly above rest" marks a window as active, and
    /// the line the HR drops below at the end of the workout is where the
    /// trailing rest begins.
    ///
    /// Only trims when the drop is SUSTAINED — matching "HR drops clearly for
    /// 1–2 minutes": the beats after the last active window must last
    /// `minimumTrailingRestMs` of real time (`BeatTimeline.spanMs`), not a
    /// beat count, which lasts less the higher the HR.
    static func trimTrailingRest(_ points: [RRPoint]) -> [RRPoint] {
        let windowBeats = 20
        guard points.count > windowBeats * 8 else { return points }
        let windows = windowedHeartRates(points, windowBeats: windowBeats)
        let valid = windows.filter { $0 > 0 }.sorted()
        guard valid.count > 8 else { return points }
        let restHR = valid[Int(Double(valid.count) * 0.10)]
        let peakHR = valid[min(valid.count - 1, Int(Double(valid.count) * 0.90))]
        guard peakHR - restHR >= 10 else { return points } // too flat to call
        let threshold = restHR + (peakHR - restHR) * 0.35
        var lastActiveWindow = -1
        for (idx, hr) in windows.enumerated() where hr >= threshold { lastActiveWindow = idx }
        guard lastActiveWindow >= 0, lastActiveWindow < windows.count - 1 else { return points }
        guard BeatTimeline.spanMs(Array(points[((lastActiveWindow + 1) * windowBeats)...])) >= minimumTrailingRestMs else { return points }
        let cutWindow = min(windows.count, lastActiveWindow + 1 + 2) // short cooldown
        return Array(points[0 ..< min(points.count, cutWindow * windowBeats)])
    }

    /// Shortest trailing rest that is trimmed: the lower end of "1–2 minutes".
    static let minimumTrailingRestMs: Int64 = 60_000

    /// Windowed HR across the whole recording.
    private static func windowedHeartRates(_ points: [RRPoint], windowBeats: Int) -> [Double] {
        var windows: [Double] = []
        var i = 0
        while i + windowBeats <= points.count {
            windows.append(meanHeartRate(points[i ..< i + windowBeats]))
            i += windowBeats
        }
        return windows
    }

    /// Mean heart rate over the beats inside 300–2000 ms, or nil when there
    /// are none: dropout gaps and artifact beats would otherwise pull the
    /// snapshot's mean far from what the user's heart did.
    private static func plausibleMeanHeartRate(_ points: [RRPoint]) -> Double? {
        let mean = meanHeartRate(points[...])
        return mean > 0 ? mean : nil
    }

    private static func meanHeartRate(_ slice: ArraySlice<RRPoint>) -> Double {
        let valid = slice.map { Double($0.rr_ms) }.filter { $0 >= 300 && $0 <= 2000 }
        guard !valid.isEmpty else { return 0 }
        let meanRR = valid.reduce(0, +) / Double(valid.count)
        return meanRR > 0 ? 60_000.0 / meanRR : 0
    }
}

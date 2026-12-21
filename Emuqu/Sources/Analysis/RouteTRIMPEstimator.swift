import CoreLocation
import Foundation

/// Shared estimator for "what would this workout's TRIMP
/// have been if the strap hadn't dropped?". Shared by
/// `WorkoutRecoveryService` (crash-recovery) and the live finalize path
/// (`WorkoutRecorder.finalizeSession`), so both surface the same number
/// when the strap dies mid-workout but the session otherwise completes
/// cleanly.
///
/// Research context:
///   • TRIMP (Banister's, which `WorkoutMetadata.luciaTRIMP` holds despite
///     its name, or Edwards' zones when no resting/max HR is known)
///     requires HR — there's no published HR-free formulation. The honest fallback when HR is missing is to
///     anchor on a different effort proxy.
///   • Power-based TSS (Coggan; Stryd RSS) is the most accurate
///     HR-free intensity proxy and outperforms hrTSS on variable
///     workouts. When a power meter is present we already compute
///     `powerTSS` directly in `WorkoutFinalizer+WorkoutMetrics`. This
///     estimator does NOT duplicate that — it's the route-history
///     path for runners without power.
///   • For runners without power, the best HR-free estimate is to
///     use the user's own history on the same route: their prior
///     TRIMP-per-meter is far better than any generic GAP→TRIMP
///     conversion (no published validated formula exists for the
///     latter without HR).
///
/// Algorithm (three cases):
///   1. Recorded TRIMP looks healthy (≥ 70 % of prior route average
///      per meter): no extrapolation — measured value stands.
///   2. Recorded TRIMP exists but is suspiciously low for the route
///      (< 70 % of prior ratio): blend prior 60 % / recorded 40 %.
///   3. Recorded TRIMP is missing or essentially zero AND we have
///      ≥ 1 prior session on this route: use the prior route
///      average directly.
///
/// With no priors, today's own TRIMP-per-metre is scaled up only when the
/// estimate covers more than was recorded (the whole route after a
/// truncated recording); scaled to the recorded distance it would be the
/// recorded TRIMP again, so no estimate is made.
///
/// Every case scales TRIMP-per-metre to today's recorded distance (the
/// whole route only when the recording itself may have stopped early; see
/// `targetDistance`).
///
/// Priors are earlier runs of THIS saved route: same sport, ended before
/// the workout being estimated starts (so a backfilled session never
/// counts itself), whose own shape matches the route, and whose own HR
/// load was not itself a dropout — the most recent `maxPriors` of them
/// within `priorLookbackDays`. Ratios under half the median prior ratio
/// are dropped as outliers.
///
/// Confidence: floor 0.4 (no priors, today-only ratio), scales to
/// 0.85 cap with sample size. Never claims gospel — the UI always
/// renders this alongside the recorded value. It feeds CTL/ATL through
/// `WorkoutMetadata.preferredTrainingLoad`: ahead of every HR-derived
/// figure when it rests on prior runs and the recorded TRIMP is a dropout
/// fraction of it (`routeEstimateReplacesHRLoad` — the "TRIMP 2" case this
/// was built for), and otherwise only when nothing else exists.
@MainActor
enum RouteTRIMPEstimator {
    struct Estimate {
        let estimatedTRIMP: Double
        let confidence: Double
        let routeName: String
        /// Whether that saved route may be one read from an Apple Watch
        /// workout in Apple Health (`SavedRoute.mayBeFromAppleHealth`).
        let routeMayBeFromAppleHealth: Bool
        /// True when the recorded TRIMP was so low (or nil) that the
        /// estimate is dominated by route history, not the recorded
        /// session. Lets the UI say "based on N prior runs" rather
        /// than "estimated for the full route."
        let priorDominant: Bool

        /// The estimate `scaled` gives along `route`.
        init(_ scaled: (trimp: Double, confidence: Double, priorDominant: Bool), along route: SavedRoute) {
            estimatedTRIMP = scaled.trimp
            confidence = scaled.confidence
            routeName = route.name
            routeMayBeFromAppleHealth = route.mayBeFromAppleHealth
            priorDominant = scaled.priorDominant
        }
    }

    /// Compute the route-extrapolated TRIMP for a workout.
    ///
    /// - Parameters:
    ///   - track: GPS samples for the just-finished workout. Used by
    ///     `RouteLibrary` to match a saved route shape; if the user
    ///     started from a saved route this is still required because
    ///     we score the actual recorded shape, not just the binding.
    ///   - sport: filters prior sessions to the same sport.
    ///   - recordedTRIMP: the workout's recorded TRIMP
    ///     (`WorkoutMetadata.luciaTRIMP`, the Banister/Edwards load every
    ///     prior is read from too) as computed from whatever HR the strap
    ///     delivered. May be `nil` or
    ///     near-zero when the strap dropped entirely.
    ///   - recordedDistance: how far the user actually moved in the
    ///     recording. The estimate is scaled to it (see `targetDistance`).
    ///   - distanceMayBeTruncated: true when the recording itself stopped
    ///     early (crash recovery), so the user may have run further than
    ///     `recordedDistance`; see `recordingMayBeTruncated`.
    ///   - archive: source of prior workouts on the same route.
    ///   - savedRouteStore: the user's saved-route library.
    /// - Returns: an estimate, or `nil` if there's not enough data
    ///   (no route match, no priors and no recordedTRIMP, no priors and
    ///   nothing to scale beyond the recorded distance, or the recorded
    ///   TRIMP already looks healthy).
    static func estimate(
        track: [CLLocation],
        sport: Sport,
        recordedTRIMP: Double?,
        recordedDistance: Double?,
        distanceMayBeTruncated: Bool = false,
        archive: SessionArchive,
        savedRouteStore: SavedRouteStore
    ) -> Estimate? {
        let recording = Recording(
            track: track, sport: sport, recordedTRIMP: recordedTRIMP,
            recordedDistance: recordedDistance, distanceMayBeTruncated: distanceMayBeTruncated
        )
        return estimate(recording, savedRouteStore: savedRouteStore) { route, workoutStart in
            priorsOnRoute(archivedRuns(archive: archive, before: workoutStart), route: route, before: workoutStart)
        }
    }

    /// `estimate(... archive: ...)` with the priors drawn from `priorRuns`,
    /// read from the archive once (`priorRuns(archive:from:to:)`) by a caller
    /// that estimates many workouts in a row (`WorkoutLoadBackfill`), so the
    /// year of workouts is decoded once rather than once per workout, and off
    /// the main actor. The same filter picks the priors from them.
    static func estimate(
        track: [CLLocation],
        sport: Sport,
        recordedTRIMP: Double?,
        recordedDistance: Double?,
        distanceMayBeTruncated: Bool = false,
        priorRuns: [PriorRun],
        savedRouteStore: SavedRouteStore
    ) -> Estimate? {
        let recording = Recording(
            track: track, sport: sport, recordedTRIMP: recordedTRIMP,
            recordedDistance: recordedDistance, distanceMayBeTruncated: distanceMayBeTruncated
        )
        return estimate(recording, savedRouteStore: savedRouteStore) { route, workoutStart in
            priorsOnRoute(priorRuns, route: route, before: workoutStart)
        }
    }

    /// The workout being estimated, as the recording gives it.
    private struct Recording {
        let track: [CLLocation]
        let sport: Sport
        let recordedTRIMP: Double?
        let recordedDistance: Double?
        let distanceMayBeTruncated: Bool
    }

    /// The estimate for `recording`, with `priors` giving the prior runs of
    /// the matched route that ended before the workout started.
    private static func estimate(
        _ recording: Recording,
        savedRouteStore: SavedRouteStore,
        priors: (PriorRoute, Date) -> [PriorRun]
    ) -> Estimate? {
        let (track, sport, recordedDistance) = (recording.track, recording.sport, recording.recordedDistance)
        guard let match = RouteLibrary.findMatch(currentTrack: track, sport: sport, store: savedRouteStore),
              let workoutStart = track.first?.timestamp else { return nil }
        let route = PriorRoute(savedRoute: match.savedRoute, sport: sport, store: savedRouteStore)
        let ratios = withoutOutliers(priors(route, workoutStart).compactMap(\.trimpPerMetre))
        let priorAvgRatio = ratios.isEmpty ? nil : ratios.reduce(0, +) / Double(ratios.count)
        let recordedRatio = trimpPerMetre(trimp: recording.recordedTRIMP, distance: recordedDistance)
        // Case 1: nothing to do — the measured value already tracks the route.
        if let priorAvgRatio, let recordedRatio, recordedRatio >= 0.7 * priorAvgRatio { return nil }
        let target = targetDistance(
            recordedDistance: recordedDistance, savedDistance: match.savedRoute.totalDistanceMeters,
            distanceMayBeTruncated: recording.distanceMayBeTruncated
        )
        if priorAvgRatio == nil, target == recordedDistance { return nil }
        guard let scaled = scaledEstimate(
            priorAvgRatio: priorAvgRatio, recordedRatio: recordedRatio, priorCount: ratios.count, targetDistance: target
        ) else { return nil }
        return Estimate(scaled, along: match.savedRoute)
    }

    /// The saved route the priors must have run, with what matching needs.
    private struct PriorRoute {
        let savedRoute: SavedRoute
        let sport: Sport
        let store: SavedRouteStore
    }

    /// What one archived workout contributes as a possible prior, read once
    /// from its session: when it ran, its sport, whether its HR load can be
    /// trusted, its Lucia TRIMP and distance, and its GPS polyline. Small, so
    /// a year of them can be held for a whole backfill.
    struct PriorRun: Sendable {
        let sessionId: UUID
        let start: Date
        let end: Date
        let sport: Sport
        /// Not a recovered partial, and not a dropout whose own load was
        /// replaced by a route estimate (`isCleanPrior`).
        let hasTrustworthyLoad: Bool
        let luciaTRIMP: Double?
        let distanceMeters: Double?
        let gpsPolyline: Data?

        /// Nil for a session that is not a workout.
        init?(session: HRVSession) {
            guard let meta = session.workoutMetadata else { return nil }
            sessionId = session.id
            start = session.startDate
            end = session.endDate ?? session.startDate
            sport = meta.sport
            hasTrustworthyLoad = meta.partialDataReason == nil && !meta.routeEstimateReplacesHRLoad
            luciaTRIMP = meta.luciaTRIMP
            distanceMeters = meta.distanceMeters
            gpsPolyline = meta.gpsPolyline
        }

        /// TRIMP per metre — the shape-independent intensity the estimate
        /// extrapolates from.
        var trimpPerMetre: Double? { RouteTRIMPEstimator.trimpPerMetre(trimp: luciaTRIMP, distance: distanceMeters) }
    }

    /// The archived workouts that may be priors of any workout started
    /// between `earliest` and `latest`, most recent first: every workout
    /// entry from `priorLookbackDays` before `earliest` to `latest`, decoded
    /// lightweight once. `complete` is false when an entry could not be read
    /// for a reason that may clear (`ArchiveAccessFailure.mayClear`), so the
    /// caller knows its estimates may lack a prior and tries again; an entry
    /// that can never be read as it is leaves it true. Nonisolated: the
    /// caller runs it off the main actor.
    nonisolated static func priorRuns(
        archive: SessionArchive, from earliest: Date, to latest: Date
    ) -> (runs: [PriorRun], complete: Bool) {
        let cutoff = earliest.addingTimeInterval(-Double(priorLookbackDays) * 86_400)
        let entries = archive.store.entries
            .filter { $0.sessionType == .workout && $0.date >= cutoff && $0.date <= latest }
            .sorted { $0.date > $1.date }
        var runs: [PriorRun] = []
        var complete = true
        for entry in entries {
            let outcome = readRun(entry, archive: archive)
            complete = complete && outcome.read
            if let run = outcome.run { runs.append(run) }
        }
        return (runs, complete)
    }

    /// One entry's run (nil for a session that is not a workout), and
    /// whether the read gave a lasting answer: a read that throws is logged
    /// and returns nil, with `read` false only when the failure may clear
    /// (`ArchiveAccessFailure.mayClear`).
    nonisolated private static func readRun(_ entry: SessionArchiveEntry, archive: SessionArchive) -> (run: PriorRun?, read: Bool) {
        do {
            return (try archive.retrieveLightweight(entry.sessionId).flatMap(PriorRun.init(session:)), true)
        } catch {
            debugLog("[RouteTRIMPEstimator] prior \(entry.sessionId.uuidString.prefix(8)) could not be read: \(error)", level: .warning)
            return (nil, !ArchiveAccessFailure.mayClear(error))
        }
    }

    /// Drops prior ratios under half the median — a run whose strap dropped
    /// without the app noticing (TRIMP ≈ 2) would otherwise drag the average
    /// toward the very dropout this estimator corrects.
    static func withoutOutliers(_ ratios: [Double]) -> [Double] {
        guard ratios.count > 1 else { return ratios }
        let sorted = ratios.sorted()
        let mid = sorted.count / 2
        let median = sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
        return ratios.filter { $0 >= 0.5 * median }
    }

    /// `internal` rather than `private` so the estimation maths can be tested
    /// directly. This decides the estimated training load shown when the
    /// strap dropped mid-workout, and it can become the load that feeds
    /// CTL/ATL (see the type doc). Nonisolated so `PriorRun` can read it off
    /// the main actor.
    nonisolated static func trimpPerMetre(trimp: Double?, distance: Double?) -> Double? {
        guard let trimp, trimp > 0, let distance, distance > 0 else { return nil }
        return trimp / distance
    }

    /// The distance the estimate represents: the distance actually covered.
    /// The route's full distance stands in when the user appears to have run
    /// the whole loop (within 10 % either way), when no distance was recorded,
    /// or when the recording stopped early (`distanceMayBeTruncated`) and fell
    /// short of the route. A live recording keeps measuring GPS after the
    /// strap drops, so a short distance there is a run cut short or a partial
    /// run of the route, and crediting the whole route would inflate the load
    /// that feeds CTL/ATL. A run past the saved route is credited in full.
    static func targetDistance(
        recordedDistance: Double?,
        savedDistance savedDist: Double,
        distanceMayBeTruncated: Bool = false
    ) -> Double {
        guard let recordedDistance, recordedDistance > 0 else { return savedDist }
        let isWholeLoop = recordedDistance >= savedDist * 0.9
            && recordedDistance <= savedDist * 1.1
        if isWholeLoop { return savedDist }
        if recordedDistance < savedDist, distanceMayBeTruncated { return savedDist }
        return recordedDistance
    }

    /// Whether the recording stopped before the workout did: the app crashed,
    /// or the user saved an interrupted recording as it was.
    static func recordingMayBeTruncated(_ meta: WorkoutMetadata) -> Bool {
        meta.partialDataReason == .appCrashed || meta.partialDataReason == .userInterrupted
    }

    /// Which of the three estimation cases applies, and the number it produces.
    static func scaledEstimate(
        priorAvgRatio: Double?,
        recordedRatio: Double?,
        priorCount: Int,
        targetDistance: Double
    ) -> (trimp: Double, confidence: Double, priorDominant: Bool)? {
        let floor = WorkoutMetadata.routeEstimateNoPriorConfidence
        let priorConfidence = min(0.85, floor + 0.15 * Double(priorCount))
        switch (priorAvgRatio, recordedRatio) {
        case let (.some(prior), .some(today)):
            // Case 2: recorded data exists but is suspiciously low. Blend,
            // biased toward prior (60/40).
            return ((prior * 0.6 + today * 0.4) * targetDistance, priorConfidence, false)
        case let (.some(prior), nil):
            // Case 3a: no usable recorded TRIMP, but we have prior runs of
            // this route. Use the prior average directly.
            return (prior * targetDistance, priorConfidence, true)
        case let (nil, .some(today)):
            // Case 3b: no priors, but some recorded TRIMP. Scale today's ratio
            // to the target distance, at low confidence — we've never run it before.
            return (today * targetDistance, floor, false)
        case (nil, nil):
            // No basis for any estimate.
            return nil
        }
    }

    /// How far back a prior run may be. Bounds the sessions decoded at every
    /// finalize and backfill, and keeps the estimate on the user's recent
    /// fitness.
    nonisolated static let priorLookbackDays = 365

    /// The most recent priors used. Confidence is already at its cap by
    /// three; more only cost decoding time.
    static let maxPriors = 20

    /// The archived workouts that may be priors of a workout starting at
    /// `workoutStart`, most recent first, decoded one at a time as the filter
    /// asks for them. The archive index rules out later sessions and sessions
    /// older than `priorLookbackDays` before anything is decoded.
    private static func archivedRuns(archive: SessionArchive, before workoutStart: Date) -> some Sequence<PriorRun> {
        let cutoff = workoutStart.addingTimeInterval(-Double(priorLookbackDays) * 86_400)
        return archive.store.entries
            .filter { $0.sessionType == .workout && ($0.endDate ?? $0.date) <= workoutStart && $0.date >= cutoff }
            .sorted { $0.date > $1.date }
            .lazy
            .compactMap { archive.retrieveLightweightOrLog($0.sessionId, caller: "RouteTRIMPEstimator").flatMap(PriorRun.init(session:)) }
    }

    /// The runs among `runs` (most recent first) that ran the same saved route
    /// before this workout: clean priors (`isCleanPrior`) from the last
    /// `priorLookbackDays`, stopping at `maxPriors` matches. The start check
    /// (either end of the route, within `RouteLibrary.startGateMeters`) is a
    /// cheap pre-filter, and the shape match then ties each prior to THIS
    /// route rather than to any run from the same door. Each prior's polyline
    /// is decoded once for both.
    private static func priorsOnRoute(
        _ runs: some Sequence<PriorRun>,
        route: PriorRoute,
        before workoutStart: Date
    ) -> [PriorRun] {
        let anchors = endAnchors(of: route.savedRoute)
        guard !anchors.isEmpty else { return [] }
        let cutoff = workoutStart.addingTimeInterval(-Double(priorLookbackDays) * 86_400)
        let priors = runs.lazy
            .filter { $0.start >= cutoff && isCleanPrior($0, sport: route.sport, before: workoutStart) }
            .filter { run in
                let path = track(of: run)
                return startsNear(anchors, track: path) && ranRoute(route, track: path)
            }
            .prefix(maxPriors)
        return Array(priors)
    }

    /// The saved route's first and last points. A prior can run the route in
    /// either direction (matching is direction-agnostic), so it may start at
    /// either end.
    private static func endAnchors(of savedRoute: SavedRoute) -> [CLLocation] {
        let track = GPXExporter.decode(polyline: savedRoute.encodedPolyline, startDate: savedRoute.createdAt)
        return [track.first, track.last].compactMap { point in
            point.map { CLLocation(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) }
        }
    }

    /// A prior must be the same sport, have ENDED before the workout being
    /// estimated began (so a backfilled session is never its own prior), and
    /// carry a trustworthy HR load: not a recovered partial, and not a
    /// dropout whose own load was replaced by a route estimate.
    static func isCleanPrior(_ session: HRVSession, sport: Sport, before workoutStart: Date) -> Bool {
        PriorRun(session: session).map { isCleanPrior($0, sport: sport, before: workoutStart) } ?? false
    }

    /// `isCleanPrior(_:sport:before:)` for a run already read from its session.
    private static func isCleanPrior(_ run: PriorRun, sport: Sport, before workoutStart: Date) -> Bool {
        run.sport == sport && run.end <= workoutStart && run.hasTrustworthyLoad
    }

    /// Whether the track's first GPS fix sits within the start gate of either
    /// end of the route.
    private static func startsNear(_ anchors: [CLLocation], track: [CLLocation]) -> Bool {
        guard let first = track.first else { return false }
        let firstLoc = CLLocation(latitude: first.coordinate.latitude, longitude: first.coordinate.longitude)
        return anchors.contains { firstLoc.distance(from: $0) <= RouteLibrary.startGateMeters }
    }

    /// Whether the whole track is recognised as this saved route.
    private static func ranRoute(_ route: PriorRoute, track: [CLLocation]) -> Bool {
        RouteLibrary.findMatch(currentTrack: track, sport: route.sport, store: route.store)?
            .savedRoute.id == route.savedRoute.id
    }

    private static func track(of run: PriorRun) -> [CLLocation] {
        guard let polyline = run.gpsPolyline else { return [] }
        return GPXExporter.decode(polyline: polyline, startDate: run.start)
    }
}

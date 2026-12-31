// Recovering a crash-shortened workout's route from Apple Watch, or its distance
// from Apple Health's passive distance when no route exists.

import CoreLocation
import Foundation

extension SessionRecoveryCoordinator {
    enum WatchRouteRecoveryResult: Equatable {
        case recovered(distanceMeters: Double) // full GPS route from a Watch workout
        case distanceOnly(distanceMeters: Double) // distance from HealthKit, no route
        case noRoute
        /// A route or distance read failed or timed out: nothing was changed.
        case healthUnanswered
        case failed
    }

    /// Recover a crash-shortened workout's distance/route from Apple Health.
    /// Two paths, best-first:
    ///   1. If the Apple Watch recorded the walk as a workout, pull its full
    ///      GPS route → restores route AND distance.
    ///   2. Otherwise fall back to HealthKit's passive walking/running distance
    ///      over the workout window (the Watch/iPhone log distance continuously,
    ///      no GPS or workout needed) → restores the DISTANCE number even when
    ///      no route exists. This is the "the app knows my steps" path.
    /// A read Apple Health did not answer changes nothing and reports
    /// `.healthUnanswered`: the distance path never runs in place of a route
    /// that could not be read. Either rebuild that is not archived reports
    /// `.failed`; a found route that could not be saved does not fall back to
    /// the distance path. `training` reads the Watch's route and Health's
    /// passive distance.
    func recoverRouteFromAppleWatch(sessionId: UUID, training: TrainingHealthQueries) async -> WatchRouteRecoveryResult {
        guard let session = archive.retrieveOrLog(sessionId), let series = session.rrSeries else { return .failed }
        let end = session.endDate ?? session.startDate
        switch await training.fetchWorkoutRoute(from: session.startDate, to: end) {
        case .unanswered:
            return .healthUnanswered
        case let .route(route) where route.fixes.count >= Self.minimumRecoveredRouteFixes:
            return await recoverWithRoute(route, sessionId: sessionId, points: series.points)
        case .route, .noRoute:
            let hkDistance = await training.fetchPassiveDistanceMeters(from: session.startDate, to: end)
            let step = Self.passiveDistanceStep(hkDistance, recorded: session.workoutMetadata?.distanceMeters)
            return await recoverDistanceOnly(step, sessionId: sessionId, points: series.points)
        }
    }

    /// Fewer fixes than this draw no route.
    private static let minimumRecoveredRouteFixes = 2

    /// Meters by which Health's passive distance must beat the recorded
    /// distance before the workout is rewritten with it.
    nonisolated static let passiveDistanceMarginMeters: Double = 50

    private func recoverWithRoute(_ route: SegmentedTrack, sessionId: UUID, points: [RRPoint]) async -> WatchRouteRecoveryResult {
        guard let rebuilt = await recoverWorkout(sessionId: sessionId, points: points, track: route) else { return .failed }
        await MainActor.run { archiveSignal.notifyChanged() }
        return .recovered(distanceMeters: rebuilt.workoutMetadata?.distanceMeters ?? 0)
    }

    /// What Health's passive distance allows: a rewrite only when it
    /// meaningfully beats what was recorded (`passiveDistanceMarginMeters`).
    enum PassiveDistanceStep: Equatable {
        case rewrite(meters: Double)
        case notBetter
        case unanswered
    }

    nonisolated static func passiveDistanceStep(_ hkDistance: Double?, recorded: Double?) -> PassiveDistanceStep {
        guard let hkDistance else { return .unanswered }
        return hkDistance > (recorded ?? 0) + passiveDistanceMarginMeters ? .rewrite(meters: hkDistance) : .notBetter
    }

    private func recoverDistanceOnly(_ step: PassiveDistanceStep, sessionId: UUID, points: [RRPoint]) async -> WatchRouteRecoveryResult {
        guard case let .rewrite(meters) = step else { return step == .unanswered ? .healthUnanswered : .noRoute }
        guard let rebuilt = await recoverWorkout(sessionId: sessionId, points: points, distanceMeters: meters) else { return .failed }
        await MainActor.run { archiveSignal.notifyChanged() }
        return .distanceOnly(distanceMeters: rebuilt.workoutMetadata?.distanceMeters ?? meters)
    }

    /// Rebuild the workout with whichever override we recovered. `track` also
    /// discards the on-disk backups, since a full route supersedes them.
    /// Returns the rebuilt session only once it is archived; nil when nothing
    /// could be rebuilt or the archive write failed.
    private func recoverWorkout(
        sessionId: UUID,
        points: [RRPoint],
        track: SegmentedTrack? = nil,
        distanceMeters: Double? = nil
    ) async -> HRVSession? {
        let outcome = await WorkoutRecoveryService.recover(
            sessionId: sessionId,
            reason: .appCrashed,
            archive: archive,
            rawBackup: rawBackup,
            cloudSyncManager: cloudSyncManager,
            workoutTrackBackup: services.workoutTrackBackup, savedRouteStore: services.savedRouteStore, settingsManager: settingsManager,
            overrideRRPoints: points,
            discardBackupsOnAccept: track != nil,
            overrideTrack: track,
            overrideDistanceMeters: distanceMeters
        )
        guard let outcome, outcome.wasArchived else { return nil }
        return outcome.session
    }
}

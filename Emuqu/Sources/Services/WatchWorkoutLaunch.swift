import HealthKit

/// Opens the Emuqu Watch app for a workout the iPhone starts, so the Watch
/// runs its own workout session (the keep-alive and the wrist heart-rate
/// fallback) whether or not its app was open. watchOS hands the
/// configuration to the Watch app's `WatchAppDelegate.handle(_:)`, and the
/// Watch starts at most one session however many starts reach it (this, its
/// live state, and in legacy mode the start message).
///
/// Apple: after `startWatchApp`, "the system calls the handle method on the
/// watchOS app's delegate and passes the provided workout configuration".
@MainActor
struct WatchWorkoutLaunch {
    enum Outcome: Equatable { case skipped, launched, failed }

    /// A paired Watch with Emuqu installed, on an activated session.
    let watchAppReady: @MainActor () -> Bool
    /// Opens the Watch app with the configuration for `sport`
    /// (`HKHealthStore.startWatchApp(toHandle:)`).
    let startWatchApp: @MainActor (Sport) async throws -> Void

    static func live(store: HKHealthStore, bridge: WatchConnectivityBridge) -> WatchWorkoutLaunch {
        WatchWorkoutLaunch(
            watchAppReady: { bridge.isWatchAppReady },
            startWatchApp: { sport in
                let configuration = workoutConfiguration(for: sport)
                try await store.startWatchApp(toHandle: configuration)
            }
        )
    }

    /// Opens the Watch app for `sport`, or says why it did not. Never throws:
    /// the iPhone's workout records either way, and the Watch's live state
    /// still starts its session once the Watch app runs.
    func launch(for sport: Sport) async -> Outcome {
        guard watchAppReady() else {
            debugLog("[WatchLaunch] skipped: no activated session with a paired Watch running Emuqu", level: .info)
            return .skipped
        }
        do {
            try await startWatchApp(sport)
            debugLog("[WatchLaunch] startWatchApp succeeded sport=\(sport.rawValue)", level: .info)
            return .launched
        } catch {
            debugLog("[WatchLaunch] startWatchApp failed: \(error.localizedDescription)", level: .warning)
            return .failed
        }
    }

    /// The configuration the Watch app is opened with: the activity and
    /// location watchOS shows for `sport`.
    nonisolated static func workoutConfiguration(for sport: Sport) -> HKWorkoutConfiguration {
        let configuration = HKWorkoutConfiguration()
        let (activity, location) = activityAndLocation(for: sport)
        configuration.activityType = activity
        configuration.locationType = location
        return configuration
    }

    /// The Watch builds its own configuration from the sport's raw value
    /// (`WatchMessageDecoding.workoutActivityAndLocation`, in the Watch
    /// target, which this app target does not compile); the two tables are
    /// held equal by `WatchWorkoutLaunchTests`.
    nonisolated static func activityAndLocation(
        for sport: Sport
    ) -> (HKWorkoutActivityType, HKWorkoutSessionLocationType) {
        switch sport {
        case .run, .trailRun: (.running, .outdoor)
        case .treadmill: (.running, .indoor)
        case .walk: (.walking, .outdoor)
        case .hike: (.hiking, .outdoor)
        case .bike: (.cycling, .outdoor)
        case .indoorBike, .airBike: (.cycling, .indoor)
        case .row: (.rowing, .indoor)
        case .crossFit: (.crossTraining, .indoor)
        }
    }
}

import Foundation

/// When a launch starts the Apple Health observers and when it asks for access.
///
/// The observers start before the first scene, from
/// `application(_:didFinishLaunchingWithOptions:)` (`LaunchRegistration`),
/// background launches included, so a Watch sync bumps the sleep and vitals
/// versions whether or not a permission sheet can show, and HealthKit finds
/// the sleep observer it wakes the app for. The access request needs a
/// foreground scene: it runs only once the scene is active and the launch
/// data is loaded, from whichever of the two comes last. It is made every
/// launch, so a returning user gets `authorizationRequested` and the granted
/// probe; HealthKit returns without a sheet when there is nothing to ask.
///
/// No sleep and no retry. A failed request is logged, and the next activation
/// asks again because `hasRequested` is still false. Two triggers that land
/// together join one request (`HealthKitAuthorization.runCoalescedAuthorization`).
@MainActor
struct HealthAccessLaunchFlow {
    /// Onboarding is done, the user did not skip access, and HealthKit exists.
    let mayUseHealth: @MainActor () -> Bool
    /// This process has already asked (`authorizationRequested`).
    let hasRequested: @MainActor () -> Bool
    /// Starts the sleep and vitals observers.
    let startObservers: @MainActor () -> Void
    /// Asks HealthKit for access.
    let requestAuthorization: @MainActor () async throws -> Void

    /// Starts the observers when Health may be used, and says why not when
    /// it may not.
    func startObserversAtLaunch() {
        guard mayUseHealth() else {
            debugLog("[App][hk] observers not started: onboarding open, access skipped or Health unavailable", level: .info)
            return
        }
        startObservers()
    }

    /// Asks for access when the scene is visible and the data is loaded,
    /// then restarts the observers so they pick up what the sheet granted.
    func requestWhenVisible(sceneIsActive: Bool, dataLoaded: Bool) async {
        guard sceneIsActive, dataLoaded, mayUseHealth(), !hasRequested() else { return }
        do {
            try await requestAuthorization()
            debugLog("[App][hk] authorization request returned", level: .info)
            startObservers()
        } catch {
            debugLog("[App][hk] authorization request failed; the next activation asks again: \(error)", level: .warning)
        }
    }
}

extension HealthAccessLaunchFlow {
    /// The app's flow over its Health manager and settings.
    ///
    /// The observers start whenever the flow says Health may be used. When a
    /// release adds read types, the request waits for a sheet a background
    /// launch cannot show; sleep read access granted earlier is unaffected by
    /// the new types, and the restart after a successful request picks up
    /// what the sheet grants. The vitals observer starts with the sleep one:
    /// the Watch writes a night's vitals hours after wake.
    static func app(
        healthKit: HealthKitManager,
        settingsManager: SettingsManager,
        morningNotifications: @escaping @MainActor () -> MorningNotificationScheduler
    ) -> HealthAccessLaunchFlow {
        let authorization = healthKit.authorization
        return HealthAccessLaunchFlow(
            mayUseHealth: {
                settingsManager.settings.hasCompletedOnboarding
                    && !authorization.isAccessSkipped && authorization.isHealthKitAvailable
            },
            hasRequested: { authorization.authorizationRequested },
            startObservers: {
                healthKit.writes.startObservingSleepData(morningNotifications: morningNotifications())
                healthKit.vitals.startObservingVitalsData()
                debugLog("[App][hk] sleep and vitals observers started", level: .info)
            },
            requestAuthorization: { try await authorization.requestAuthorization() }
        )
    }
}

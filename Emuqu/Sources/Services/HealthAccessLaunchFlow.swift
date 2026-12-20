import Foundation

/// When a launch starts the Apple Health observers and when it asks for access.
///
/// The observers start as soon as the launch data is loaded, background
/// launches included, so a Watch sync bumps the sleep and vitals versions
/// whether or not a permission sheet can show. The access request needs a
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

    /// The launch data is loaded: start the observers.
    func startObserversAtLaunch() {
        guard mayUseHealth() else { return }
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

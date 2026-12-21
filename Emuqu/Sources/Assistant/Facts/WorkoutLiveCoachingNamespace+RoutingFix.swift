import CoreLocation
import Foundation

// The routing origin for `directions.routeTo`: the cached fix, else a cold
// GPS fix, and what the model hears when neither came back in time.

extension WorkoutLiveCoachingNamespace {
    /// What the model hears when no fix came back in time. A status still
    /// `.notDetermined` means the system permission prompt is waiting for the
    /// user; the lookup keeps waiting for that answer after this turn ends.
    static func noRoutingFixValue(status: CLAuthorizationStatus) -> FactValue {
        guard status != .notDetermined else {
            return .missing(reason: .notRecorded, detail: "waiting for your location permission answer — ask again once you've chosen")
        }
        return .missing(reason: .notRecorded, detail: "couldn't get a current location fix to route from — open the app foreground or start a workout to warm up the GPS pipeline")
    }

    // Fast-path the cache. Workout running
    // with phone locked = AmbientLocationService /
    // WorkoutLocationManager have been keeping fresh fixes
    // in `services.roadGeocodingService.current` and
    // `services.ambientLocationService.latestLocation`. No
    // reason to cold-fetch.
    @MainActor func routingUserLocation() async -> CLLocation? {
        if let cached = services.ambientLocationService.cachedLocation(maxAgeSec: 60) {
            return cached
        }
        return await coldGPSFix()
    }

    // Cold-GPS fix as a suspending timeout race (no
    // semaphore bridge). Budgets:
    // 7 s outer ceiling around LocationFinder's own 5 s
    // fix timeout. On nil the caller reads the authorization
    // status: still undetermined gives the "waiting for your
    // permission answer" wording, anything else "couldn't get
    // a fix". Fix only: routing needs no address, so no
    // reverse geocode is spent here.
    @MainActor private func coldGPSFix() async -> CLLocation? {
        await FactResolveTimeout.withTimeout(seconds: 7) {
            do {
                return try await LocationFinder.detachedFirstUsableLocation(timeoutSec: 5)
            } catch {
                debugLog("[directions.routeTo] cold GPS fix failed: \(error.localizedDescription)")
                return nil
            }
        }
    }
}

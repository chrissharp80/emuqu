import Foundation
#if canImport(PolarBleSdk)
    import PolarBleSdk
#endif

/// Builds the Polar SDK handle with the feature set this app actually uses.
///
/// Its own type because the feature list is a statement about which straps
/// are supported and how, worth reading on its own rather than mid-way through
/// an initializer.
enum PolarSDKFactory {
    /// The identifier Core Bluetooth restores the strap's central under.
    /// Apple: "the UID must be identical across executions of the app", so it
    /// never changes between releases. The SDK builds its central with it
    /// (`CBCentralManagerOptionRestoreIdentifierKey`), which lets iOS relaunch
    /// the app for the strap after ending it; `StrapRestoration` decides what
    /// such a launch does.
    static let restoreIdentifier = "com.chrissharp.flowrecovery.strap-central"

    #if canImport(PolarBleSdk)
        /// `polarFilter(true)` restricts discovery to Polar devices; without it
        /// a scan returns every BLE peripheral in range.
        static func makeApi(queue: DispatchQueue) -> PolarBleApi {
            let api = PolarBleApiDefaultImpl.polarImplementation(queue, features: [
                .feature_hr,
                .feature_battery_info,
                .feature_device_info,
                .feature_polar_h10_exercise_recording, // H10: internal RR storage
                .feature_polar_offline_recording, // Verity Sense: offline PPI recording
                .feature_polar_online_streaming // Verity Sense: PPI streaming
            ], restoreIdentifier: restoreIdentifier)
            api.polarFilter(true)
            return api
        }
    #endif
}

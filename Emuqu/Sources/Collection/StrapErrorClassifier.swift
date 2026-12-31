import Foundation
#if canImport(PolarBleSdk)
    import PolarBleSdk
#endif

/// Which strap errors mean "not ready yet" rather than "failed".
///
/// The SDK refuses a call that needs a feature whose notifications are not
/// enabled yet, and it does so locally, before any radio traffic:
/// `notificationNotEnabled` from a readiness check, or `gattDisconnected` from
/// a stream opened before the service's transport exists. The app refuses an
/// arming the same way while a download is using the strap
/// (`strapBusyWithTransfer`). All are safe to retry on the same link.
/// Everything else is a real outcome of the call.
enum StrapErrorClassifier {
    /// The SDK's `listExercises` rethrows any error as
    /// `deviceError(description: "\(error)")` (PolarBleApiImpl.swift
    /// 1629-1632), and `PolarErrors` has no custom description, so its text is
    /// the SDK's only not-ready signal there. Pinned by
    /// `StrapArmingTests.testTheSDKsWrappedNotReadyRefusalReadsAsNotReady`.
    static func isNotReadyYet(_ error: Error) -> Bool {
        if case PolarManager.PolarError.featureNotReady = error { return true }
        if case PolarManager.PolarError.strapBusyWithTransfer = error { return true }
        #if canImport(PolarBleSdk)
            if let polar = error as? PolarErrors {
                switch polar {
                case .notificationNotEnabled: return true
                case let .deviceError(description): return description.contains("notificationNotEnabled")
                default: return false
                }
            }
            if let gatt = error as? BleGattException {
                if case .gattDisconnected = gatt { return true }
                return false
            }
        #endif
        return false
    }

    /// The SDK's typed answer that the strap does not offer the call
    /// (`PolarErrors.operationNotSupported`).
    static func isNotSupported(_ error: Error) -> Bool {
        #if canImport(PolarBleSdk)
            if case PolarErrors.operationNotSupported = error { return true }
        #endif
        return false
    }
}

// Why the phone refused a Watch control message, and its wording on the phone.

import Foundation
import os
import WatchConnectivity

/// Why the phone refused a Watch control message.
///
/// The reply carries the raw value as `errorCode`, and the Watch words it in
/// its own language from the shared catalogue, so a Watch set to another
/// language than the phone's app language shows one language. The reply's
/// `error` carries `phoneText` too, for Watch builds that predate the code.
enum WatchControlRefusal: String, Sendable {
    /// No handler is wired yet: the phone app is still launching.
    case phoneNotReady
    /// A message type this phone build doesn't know.
    case unknownMessage
    /// A sport this phone build doesn't know.
    case unknownSport
    /// The paywall would stop this user on the phone.
    case needsUnlock
    /// The strap is recording on its own (an overnight session, or one
    /// started on the device), and a workout would preempt it.
    case strapBusy
    /// A workout is already recording (or being saved) on the phone.
    case workoutInProgress

    /// The refusal in the phone's app language. `sport` is the Watch's
    /// `Sport` raw value, quoted by `unknownSport`.
    func phoneText(sport: String?) -> String {
        let bundle = LanguageManager.appBundle
        switch self {
        case .phoneNotReady: return String(localized: "Phone not ready", bundle: bundle)
        case .unknownMessage: return String(localized: "Unknown message", bundle: bundle)
        case .unknownSport: return String(localized: "Unknown sport: \(sport ?? "")", bundle: bundle)
        case .needsUnlock: return String(localized: "Open Emuqu on your iPhone to subscribe or unlock it.", bundle: bundle)
        case .strapBusy: return String(localized: "The strap is currently used by another session. Stop it first.", bundle: bundle)
        case .workoutInProgress: return String(localized: "A workout is already recording on your iPhone.", bundle: bundle)
        }
    }
}

// Context that only some providers may be given.

import Foundation

/// Context that only some providers may be given, and so only some may see in
/// a reply produced with it (`ChatTurn.sensitivity`).
enum TurnSensitivity: String, Codable, Hashable, Sendable {
    /// The street, area and heading of the user outside an active workout.
    /// Apple's on-device render carries it at any time; ProviderConsentSheet
    /// tells the user a cloud provider gets the street name during a workout
    /// only.
    case ambientLocation
    /// Data read from Apple Health or the iPhone's motion sensor. A provider
    /// that may train on what it receives is never given it
    /// (`HealthDataSharing`), so a reply written with it in front of the
    /// model never reaches one either.
    case appleHealth

    /// Whether `provider` may be given this context.
    func allows(_ provider: ProviderID) -> Bool {
        switch self {
        case .ambientLocation: provider == .apple
        case .appleHealth: provider.dataUse == .notUsedForTraining
        }
    }

    /// Of two marks, the one fewer providers may see; nil when neither is
    /// set. Apple alone may see an ambient-location mark, which every
    /// provider allowed to see Apple Health data includes.
    static func strictest(_ lhs: TurnSensitivity?, _ rhs: TurnSensitivity?) -> TurnSensitivity? {
        if lhs == .ambientLocation || rhs == .ambientLocation { return .ambientLocation }
        return lhs ?? rhs
    }
}

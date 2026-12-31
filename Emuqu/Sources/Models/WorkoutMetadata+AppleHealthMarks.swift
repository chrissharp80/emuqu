// Whether a workout's figures worked out from the user's profile, and the
// saved-route names it keeps, rest on Apple Health: recorded as they are
// worked out, so the iCloud upload and a provider that may train on its input
// judge an old workout by what it was saved with, not by today's settings.

import Foundation

extension WorkoutMetadata {
    /// Records which figures worked out from `settings` rest on a profile
    /// value Apple Health filled in (`CloudSessionPayload.ProfileFromAppleHealth`):
    /// at save, where the AI snapshot's max heart rate, the zone times and
    /// the snapshot's calories are all worked out from the same settings.
    mutating func recordProfileFigures(of settings: UserSettings) {
        let profile = CloudSessionPayload.ProfileFromAppleHealth(settings)
        maxHeartRateFromAppleHealth = profile.maxHeartRate
        bodyWeightFromAppleHealth = profile.bodyWeight
    }

    /// After the analysis snapshot was built again with settings whose
    /// profile figures rest on Apple Health as `profile` says: its zone times
    /// rest on the max heart rate, and its calories on the settings weight
    /// unless the workout keeps its saved energy (`activeKilocalories`). A
    /// mark already set stays set, since the AI snapshot's max heart rate is
    /// the one saved at Stop; a workout saved without the record stays
    /// without it.
    mutating func noteProfileFiguresRebuilt(with profile: CloudSessionPayload.ProfileFromAppleHealth) {
        let caloriesAtSettingsWeight = activeKilocalories == nil && profile.bodyWeight
        maxHeartRateFromAppleHealth = maxHeartRateFromAppleHealth.map { $0 || profile.maxHeartRate }
        bodyWeightFromAppleHealth = bodyWeightFromAppleHealth.map { $0 || caloriesAtSettingsWeight }
    }

    /// Records whether the energy just saved (`WorkoutEnergyWriteBack`) was
    /// worked out at a weight resting on Apple Health. It sets the snapshot's
    /// calories too, so it replaces the mark.
    mutating func recordEnergyWeight(fromAppleHealth: Bool) {
        bodyWeightFromAppleHealth = fromAppleHealth
    }

    /// Takes in the marks of `old`, whose AI snapshot, energy or route names
    /// a rebuild carried over (`WorkoutRecoveryService.carryForward`): a
    /// figure rests on Apple Health when it did on either, and is unknown
    /// when either did not record it.
    mutating func carryProfileMarks(from old: WorkoutMetadata) {
        maxHeartRateFromAppleHealth = Self.eitherMark(maxHeartRateFromAppleHealth, old.maxHeartRateFromAppleHealth)
        bodyWeightFromAppleHealth = Self.eitherMark(bodyWeightFromAppleHealth, old.bodyWeightFromAppleHealth)
    }

    /// Whether `recognizedRouteName` may name a route read from an Apple
    /// Watch workout in Apple Health: marked so, or saved before the mark
    /// was recorded. Every reader that keeps the name from iCloud or from a
    /// provider that may train on its input asks this, never the mark alone.
    var recognizedRouteNameMayBeFromAppleHealth: Bool {
        recognizedRouteName != nil && recognizedRouteFromAppleHealth != false
    }

    /// The same for `extrapolationRouteName`.
    var extrapolationNameMayBeFromAppleHealth: Bool {
        extrapolationRouteName != nil && extrapolationRouteFromAppleHealth != false
    }

    /// True when either mark is; nil when either is unknown.
    private static func eitherMark(_ first: Bool?, _ second: Bool?) -> Bool? {
        guard let first, let second else { return nil }
        return first || second
    }
}

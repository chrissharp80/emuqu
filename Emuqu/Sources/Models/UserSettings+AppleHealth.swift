// Whether a reading may be written to Apple Health, and keeping or dropping the
// profile fields filled from it.

import Foundation

extension UserSettings {
    /// Whether anything new may be written to Apple Health now: the export
    /// switch. Workouts, with their distance, energy and route, have no switch
    /// of their own, so this alone gates them. Removing what Emuqu already
    /// wrote is not a new write and is not gated.
    var exportsToAppleHealth: Bool { enableHealthKitExport }

    /// Whether one kind of reading (`\.exportSDNN`, `\.exportHeartRate`,
    /// `\.exportRestingHeartRate`, `\.exportSleepData`) may be written now:
    /// the export switch and that reading's own switch.
    func exportsReading(_ reading: KeyPath<UserSettings, Bool>) -> Bool {
        exportsToAppleHealth && self[keyPath: reading]
    }

    /// Whether Settings filled the body weight from Apple Health.
    var bodyWeightIsFromHealth: Bool {
        profileFieldsFromHealth.contains(.bodyWeight)
    }

    /// These settings without the profile values filled from Apple Health, for
    /// the iCloud backup and a provider that may train on its input: the
    /// birthday, sex and weight, and each weight the VO2max estimate dated
    /// that may be Apple Health's (`VO2SettingsWeight.mayBeFromAppleHealth`).
    /// The markers stay.
    func withoutHealthFilledProfile() -> UserSettings {
        var copy = self
        let filled = profileFieldsFromHealth
        if filled.contains(.birthday) { copy.birthday = nil }
        if filled.contains(.biologicalSex) { copy.biologicalSex = nil }
        if filled.contains(.bodyWeight) { copy.bodyWeightKg = nil }
        copy.profileFieldsFromHealth = filled
        copy.vo2MaxEstimate.typedWeights.removeAll(where: \.mayBeFromAppleHealth)
        return copy
    }

    /// Settings restored from the iCloud backup, with this device's own values
    /// for the fields the backup left out because they came from Apple Health.
    /// A field keeps its marker only when this device's value came from Apple
    /// Health too. This device's dated weights that may be Apple Health's go
    /// back among the restored ones, in date order.
    func keepingHealthFilledProfile(of local: UserSettings) -> UserSettings {
        var copy = self
        let filled = profileFieldsFromHealth
        if filled.contains(.birthday) { copy.birthday = local.birthday }
        if filled.contains(.biologicalSex) { copy.biologicalSex = local.biologicalSex }
        if filled.contains(.bodyWeight) { copy.bodyWeightKg = local.bodyWeightKg }
        copy.profileFieldsFromHealth = filled.intersection(local.profileFieldsFromHealth)
        let held = local.vo2MaxEstimate.typedWeights.filter(\.mayBeFromAppleHealth)
        let restored = copy.vo2MaxEstimate.typedWeights.filter { weight in
            !held.contains { $0.date == weight.date && $0.value == weight.value }
        }
        copy.vo2MaxEstimate.typedWeights = (restored + held).sorted { $0.date < $1.date }
        return copy
    }
}

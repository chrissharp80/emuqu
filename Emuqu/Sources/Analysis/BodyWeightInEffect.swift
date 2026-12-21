import Foundation

/// The body weight a workout's calories are saved at: the weight in effect on
/// the workout's date. The Settings weights when the user set one (dated as
/// the VO2max estimate dates them, `VO2MaxCoordinator.dateTypedWeight`);
/// otherwise Apple Health's body-mass history. On either list the weight on a
/// day is `VO2WeightSchedule.stableWeight`: the median of the 14 days of
/// readings up to it, else the latest reading before it.
enum BodyWeightInEffect {
    /// The weight calories fall back to with no reading in Settings or Apple
    /// Health, kg.
    nonisolated static let populationBaselineKg = 75.0

    /// The weight a workout is saved at, and whether it rests on Apple
    /// Health: a Settings weight that may be filled from it
    /// (`VO2SettingsWeight.mayBeFromAppleHealth`) is among those it is taken
    /// from, or it is taken from Apple Health's history. The population
    /// baseline rests on neither.
    struct SavedWeight: Equatable, Sendable {
        let kg: Double
        let restsOnAppleHealth: Bool
    }

    /// The weight a workout starting on `date` is saved at. `appleHealth` is
    /// Apple Health's answer, nil when the read went unanswered; it is read
    /// only without Settings weights. Nil when Apple Health was needed and
    /// did not answer; the population baseline when no list has a reading.
    static func savedWeight(on date: Date, settings: [VO2SettingsWeight], appleHealth: [VO2DatedValue]?) -> SavedWeight? {
        guard settings.isEmpty else {
            let inEffect = VO2WeightSchedule.readingsInEffect(settings, on: date, dated: \.date)
            let kg = VO2WeightSchedule.stableWeight(settings.map(\.dated), on: date) ?? populationBaselineKg
            return SavedWeight(kg: kg, restsOnAppleHealth: inEffect.contains(where: \.mayBeFromAppleHealth))
        }
        guard let appleHealth else { return nil }
        let kg = VO2WeightSchedule.stableWeight(appleHealth, on: date)
        return SavedWeight(kg: kg ?? populationBaselineKg, restsOnAppleHealth: kg != nil)
    }
}

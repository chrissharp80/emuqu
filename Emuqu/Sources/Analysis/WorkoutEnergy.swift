import Foundation

/// The energy a workout burned above rest, from its METs: the one rule every
/// calorie figure the app shows or stores uses, and the Active Energy it
/// writes to Apple Health, so one workout reads one kcal everywhere.
///
/// Active (net) energy is what Apple Fitness and Strava report for a workout:
/// gross Compendium METs less the 1 MET of resting metabolism, which Apple
/// Watch already writes as basal energy. kcal/min = METs x 3.5 x kg / 200
/// (ACSM; Ainsworth et al. 2011, Compendium of Physical Activities).
///
/// The Compendium's walking and running METs are for level ground, so a
/// workout saved with its energy (`WorkoutMetadata.activeKilocalories`) also
/// counts the climb: the ACSM metabolic equations' vertical component, the
/// oxygen cost of each meter of measured elevation gain.
enum WorkoutEnergy {
    /// Oxygen uptake of one MET, ml/kg/min.
    static let mlOxygenPerKgPerMET = 3.5
    /// Oxygen per kcal, ml (5 kcal per litre).
    static let mlOxygenPerKcal = 200.0
    /// Resting metabolism, by the definition of the MET.
    static let restingMETs = 1.0
    /// Oxygen cost of raising the body one meter on foot at walking speed,
    /// ml/kg: the vertical component of the ACSM walking equation,
    /// 1.8 x speed (m/min) x fractional grade, where speed x grade is the
    /// meters climbed per minute. ACSM walking equation, VO2 = 0.1 x speed +
    /// 1.8 x speed x fractional grade + 3.5 ml/kg/min, as given in Table 1 of
    /// J Clin Med 2020;9(6):1889, doi:10.3390/jcm9061889.
    static let mlOxygenPerKgPerMeterClimbedWalking = 1.8
    /// The same for running: the ACSM running equation's vertical component,
    /// VO2 = 0.2 x speed + 0.9 x speed x fractional grade + 3.5 (same table).
    static let mlOxygenPerKgPerMeterClimbedRunning = 0.9

    /// The METs above rest: gross Compendium METs less the 1 MET of resting
    /// metabolism, never below zero.
    nonisolated static func netMETs(_ grossMETs: Double) -> Double {
        max(0, grossMETs - restingMETs)
    }

    /// Active kcal of `minutes` at `grossMETs` for a body of `bodyWeightKg`.
    nonisolated static func activeKilocalories(grossMETs: Double, minutes: Double, bodyWeightKg: Double) -> Double {
        netMETs(grossMETs) * mlOxygenPerKgPerMET * bodyWeightKg * minutes / mlOxygenPerKcal
    }

    /// Active kcal over `samples`: each tick's METs over the seconds since the
    /// tick before it in time order (the first since the start, at least one
    /// second), as `HealthKitWorkoutExport.activeEnergySamples` writes them.
    /// Nil when no sample carries METs.
    nonisolated static func activeKilocalories(samples: [WorkoutSample], bodyWeightKg: Double) -> Double? {
        var total: Double?
        var previous = 0
        for sample in samples.sorted(by: { $0.offsetSec < $1.offsetSec }) {
            defer { previous = sample.offsetSec }
            guard let mets = sample.mets, mets > 0, mets.isFinite else { continue }
            let minutes = Double(max(1, sample.offsetSec - previous)) / 60.0
            total = (total ?? 0) + activeKilocalories(grossMETs: mets, minutes: minutes, bodyWeightKg: bodyWeightKg)
        }
        return total
    }

    /// The oxygen cost of one meter climbed for `sport`, ml/kg: the ACSM
    /// walking term for walks and hikes, the running term for outdoor runs.
    /// Nil for the treadmill, whose incline is never measured, and for sports
    /// the ACSM equations give no climbing term (cycling, rowing, mixed
    /// training).
    nonisolated static func mlOxygenPerKgPerMeterClimbed(_ sport: Sport) -> Double? {
        switch sport {
        case .walk, .hike: mlOxygenPerKgPerMeterClimbedWalking
        case .run, .trailRun: mlOxygenPerKgPerMeterClimbedRunning
        case .treadmill, .bike, .indoorBike, .airBike, .row, .crossFit: nil
        }
    }

    /// Active kcal of climbing `elevationGainMeters` for a body of
    /// `bodyWeightKg`. Zero without a measured gain or a climbing term for
    /// the sport.
    nonisolated static func climbKilocalories(sport: Sport, elevationGainMeters: Double?, bodyWeightKg: Double) -> Double {
        guard let gain = elevationGainMeters, gain > 0, gain.isFinite,
              let perMeter = mlOxygenPerKgPerMeterClimbed(sport) else { return 0 }
        return perMeter * bodyWeightKg * gain / mlOxygenPerKcal
    }

    /// The active energy a workout is saved with: the per-tick METs plus the
    /// climb, at `bodyWeightKg`, the weight in effect on the workout's date
    /// (`BodyWeightInEffect`). Nil when no sample carries METs.
    nonisolated static func savedKilocalories(of metadata: WorkoutMetadata, bodyWeightKg: Double) -> Double? {
        guard let level = activeKilocalories(samples: metadata.samples ?? [], bodyWeightKg: bodyWeightKg) else { return nil }
        return level + climbKilocalories(sport: metadata.sport, elevationGainMeters: metadata.elevationGainMeters, bodyWeightKg: bodyWeightKg)
    }

    /// The workout's active energy: the figure it was saved with, else, for a
    /// workout saved without one, the per-tick METs at `settingsWeightKg`
    /// with no climb. Nil when neither exists.
    nonisolated static func activeKilocalories(of metadata: WorkoutMetadata?, settingsWeightKg: Double) -> Double? {
        guard let metadata else { return nil }
        return metadata.activeKilocalories
            ?? activeKilocalories(samples: metadata.samples ?? [], bodyWeightKg: settingsWeightKg)
    }

    /// The kg Apple Health's per-tick Active Energy is worked out at, so the
    /// ticks add up to the workout's active energy (`activeKilocalories(of:)`):
    /// energy is linear in weight, so the saved figure over the per-kg tick
    /// total spreads the climb over the moving ticks in proportion to their
    /// net METs. `settingsWeightKg` for a workout saved without its energy.
    nonisolated static func perTickScaleKg(for metadata: WorkoutMetadata?, settingsWeightKg: Double) -> Double {
        guard let saved = metadata?.activeKilocalories,
              let perKg = activeKilocalories(samples: metadata?.samples ?? [], bodyWeightKg: 1), perKg > 0
        else { return settingsWeightKg }
        return saved / perKg
    }
}

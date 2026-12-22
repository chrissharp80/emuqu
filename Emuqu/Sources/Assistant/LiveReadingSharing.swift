import Foundation

/// A live workout reading, or a figure worked out from one, that a provider
/// which may train on its input (`HealthDataSharing.withoutAppleHealth`) is
/// given only while Emuqu measured it itself: which sensor measured it at a
/// given moment decides (`LiveReadingSources.withheld`). A spoken coach cue
/// names the readings it is built from (`WorkoutTriggerEngine.Rule.reads`),
/// and so does a user threshold's breach count (`WorkoutThreshold.Metric.readings`).
enum LiveReading: Hashable, Sendable, CaseIterable {
    /// The current heart rate.
    case heartRate
    /// A figure over the workout's heart-rate rows: the drift, the recent
    /// slope, the heart-rate half of the aerobic decoupling, or how long a
    /// heart rate has stayed past a line.
    case heartRateHistory
    /// The max heart rate and threshold heart rate, and anything measured
    /// against them, such as a zone.
    case heartRateProfile
    /// The current pace and speed.
    case pace
    /// The distance covered.
    case distance
    /// A figure over the workout's paces: the split paces, the reverse split,
    /// the pace half of the aerobic decoupling, or how long a pace has stayed
    /// past a line.
    case paceHistory
    /// The current cadence.
    case cadence
    /// A figure over the workout's cadence, which mixes the pedometer's with
    /// a foot pod's.
    case cadenceHistory
    /// The climbs and topology ahead along the bound route.
    case routeAhead
    /// The figures computed from past workouts: the climb ahead from past
    /// passes, and the race predictions.
    case pastWorkouts
    /// Whether the Apple Watch's wrist heart rate is arriving.
    case watchHeartRate
}

/// Where the live readings came from at one moment of a workout, as far as
/// a provider that may train on its input is concerned: the same sources
/// `WorkoutAIContext.limited` and `LiveWorkoutFeed` shape the workout by.
struct LiveReadingSources: Equatable, Sendable {
    let heartRate: LiveHeartRateSources
    let distance: LiveDistanceSources
    /// A foot pod measures the cadence (otherwise it is the pedometer's).
    let cadenceFromFootPod: Bool
    /// The max heart rate or threshold heart rate would be another without
    /// the profile values Apple Health filled in.
    let heartRateProfileFromAppleHealth: Bool
    /// `routeFromAppleHealth` of the bound route; nil with none bound or
    /// when it does not say.
    let routeFromAppleHealth: Bool?
    /// The past figures would be other ones computed from the past workouts
    /// without Apple Health, or none were.
    let pastFiguresFromAppleHealth: Bool

    /// The readings such a provider is not given: each one whose source at
    /// this moment was Apple Health or the iPhone's motion sensor, or does
    /// not say. The cadence drift and whether the Watch's heart rate is
    /// arriving never are.
    var withheld: Set<LiveReading> {
        let sourced: [(LiveReading, Bool)] = [
            (.heartRate, heartRate.currentFromWatch), (.heartRateHistory, heartRate.averageIncludesWatch),
            (.heartRateProfile, heartRateProfileFromAppleHealth), (.pace, distance.paceFromPedometer),
            (.distance, distance.distanceFromPedometer), (.paceHistory, distance.rowsIncludePedometer),
            (.cadence, !cadenceFromFootPod), (.routeAhead, routeFromAppleHealth != false),
            (.pastWorkouts, pastFiguresFromAppleHealth)
        ]
        return Set(sourced.filter { $0.1 }.map { $0.0 }).union([.cadenceHistory, .watchHeartRate])
    }
}

extension WorkoutThreshold.Metric {
    /// The readings a breach count on this metric is built from. The count
    /// runs over the seconds the reading stayed past the line, so it reads
    /// the rows as well as the current value.
    var readings: Set<LiveReading> {
        switch self {
        case .heartRateBPM: [.heartRate, .heartRateHistory]
        case .heartRateZone: [.heartRate, .heartRateHistory, .heartRateProfile]
        case .paceSecPerKm: [.pace, .paceHistory]
        case .cadenceSPM: [.cadence, .cadenceHistory]
        case .distanceMeters: [.distance]
        case .powerWatts, .powerPercentFTP, .alpha1, .elapsedSec, .elevationGainMeters, .gradePercent, .naturalLanguage: []
        }
    }
}

extension WorkoutAIContext {
    /// Where this context's readings came from: the heart rate and distance
    /// by `heartRate` and `distance`, the max and threshold heart rate by
    /// `settings` with and without the profile values Apple Health filled,
    /// and the past figures by `historyWithoutAppleHealth`.
    func readingSources(heartRate: LiveHeartRateSources, distance: LiveDistanceSources, settings: UserSettings) -> LiveReadingSources {
        let shaped = HealthDataShaping.settings(settings, sharing: .withoutAppleHealth)
        return LiveReadingSources(
            heartRate: heartRate, distance: distance, cadenceFromFootPod: footPodActive,
            heartRateProfileFromAppleHealth: shaped.effectiveMaxHR != settings.effectiveMaxHR || shaped.effectiveLTHR != settings.effectiveLTHR,
            routeFromAppleHealth: routeFromAppleHealth, pastFiguresFromAppleHealth: !pastFiguresMatch(historyWithoutAppleHealth)
        )
    }

    /// Whether the past figures this context carries are the ones computed
    /// without Apple Health.
    private func pastFiguresMatch(_ history: LiveHistoryFigures?) -> Bool {
        guard let history else { return false }
        return historyClimbAhead == history.climbAhead
            && predictedRaceTime5KSec == history.raceTime5KSec && predictedRaceTime10KSec == history.raceTime10KSec
            && predictedRaceTimeHalfSec == history.raceTimeHalfSec && predictedRaceTimeMarathonSec == history.raceTimeMarathonSec
            && historicalSportAvgPaceSecPerKm == history.sportAvgPaceSecPerKm && historicalSportAvgHR == history.sportAvgHR
    }
}

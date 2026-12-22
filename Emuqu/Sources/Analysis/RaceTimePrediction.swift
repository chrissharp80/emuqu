// Riegel race-time predictions from the user's own efforts.

import Foundation

/// Riegel race-time predictions. Given one of the user's efforts at
/// one distance, predict their time at another using
/// `T2 = T1 × (D2 / D1)^1.06`. The 1.06 exponent is the commonly-used
/// "fatigue factor" for trained runners; pure flat extrapolation (1.00)
/// is too optimistic past the original distance.
///
/// Each target distance gets its own basis. Only sport-matched efforts of
/// at least `minimumBasisMeters` count. Efforts from the last
/// `recentWindowDays` days are preferred over older ones; within that pool,
/// efforts within ±20 % of the target distance are preferred over the rest.
/// The basis is the effort in the chosen pool that predicts the fastest
/// time. Returns an empty map when no effort qualifies.
enum RaceTimePrediction {
    /// Distances the predictor produces. Fixed at the canonical race
    /// ladder so the AI's tool catalog can describe them up-front.
    static let standardDistancesMeters: [Double] = [
        5_000,      // 5K
        10_000,     // 10K
        21_097.5,   // half marathon
        42_195      // marathon
    ]

    /// Shortest effort used as a basis. A 1 km sprint extrapolated to a
    /// marathon wildly overstates endurance.
    static let minimumBasisMeters: Double = 3_000
    static let recentWindowDays: Double = 90
    /// Share of the target distance an effort may differ by and still count
    /// as "comparable" (±20 %).
    static let comparableDistanceTolerance = 0.20
    /// Riegel's endurance exponent.
    static let exponent = 1.06

    /// The effort a prediction was extrapolated from.
    struct Basis: Equatable, Sendable {
        let distanceMeters: Double
        let durationSec: Double
        let date: Date
    }

    struct Prediction: Equatable, Sendable {
        let totalSec: Double
        let basis: Basis
    }

    /// Predicted total seconds per standard distance (meters).
    static func predict(
        from sessions: [HRVSession],
        sport: Sport,
        now: Date = Date()
    ) -> [Double: Double] {
        predictWithBasis(from: sessions, sport: sport, now: now).mapValues(\.totalSec)
    }

    /// Predictions per standard distance, each with the effort it came from.
    static func predictWithBasis(
        from sessions: [HRVSession],
        sport: Sport,
        now: Date = Date()
    ) -> [Double: Prediction] {
        let pool = candidatePool(from: sessions, sport: sport, now: now)
        guard !pool.isEmpty else { return [:] }
        var out: [Double: Prediction] = [:]
        for target in standardDistancesMeters {
            let comparable = pool.filter {
                abs($0.distanceMeters - target) <= target * comparableDistanceTolerance
            }
            let predictions = (comparable.isEmpty ? pool : comparable).map { basis in
                Prediction(totalSec: riegel(basis, to: target), basis: basis)
            }
            out[target] = predictions.min { $0.totalSec < $1.totalSec }
        }
        return out
    }

    private static func riegel(_ basis: Basis, to target: Double) -> Double {
        basis.durationSec * pow(target / basis.distanceMeters, exponent)
    }

    /// Qualifying efforts from the recent window, or from all history when
    /// the window has none.
    private static func candidatePool(from sessions: [HRVSession], sport: Sport, now: Date) -> [Basis] {
        let all: [Basis] = sessions.compactMap { s in
            guard s.workoutMetadata?.sport == sport,
                  let dur = s.activeWorkoutSeconds, dur > 0,
                  let dist = s.workoutMetadata?.distanceMeters, dist >= minimumBasisMeters
            else { return nil }
            return Basis(distanceMeters: dist, durationSec: dur, date: s.startDate)
        }
        let cutoff = now.addingTimeInterval(-recentWindowDays * 86_400)
        let recent = all.filter { $0.date >= cutoff }
        return recent.isEmpty ? all : recent
    }
}

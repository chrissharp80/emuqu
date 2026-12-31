// The per-second record a workout stores, Codable with older payloads still
// decoding.

import Foundation

// MARK: - Per-tick Sample
//
// Captured once per UI tick (~1 Hz) during recording so the post-summary can
// draw actual charts (HR over time, pace over time, cadence over time) instead
// of relying on aggregates. We keep it simple: sparse optional fields, one
// row per second. A 60-minute workout is 3600 rows — a few hundred KB at
// most after zlib compression, well worth the explainability.
struct WorkoutSample: Codable, Equatable {
    /// Seconds since session start.
    let offsetSec: Int
    /// Smoothed HR (bpm). Nil when the strap was silent at this tick.
    let heartRate: Int?
    /// Cumulative distance in meters at this tick. Reflects max(GPS,
    /// pedometer, foot-pod) so indoor sports without GPS still get a curve.
    let distanceMeters: Double?
    /// Instantaneous pace in seconds per kilometer. Nil when speed too low
    /// to be meaningful (we'd get 40-minute-mile artifacts otherwise).
    let paceSecPerKm: Double?
    /// Live cadence. Foot-pod reading if connected, else pedometer. Nil for
    /// bike sports.
    let cadenceStepsPerMin: Double?
    /// Altitude in meters (if GPS was contributing).
    let altitudeMeters: Double?
    /// DFA α1 at this tick — informative for post-session physiology charts.
    let alpha1: Double?
    /// METs at this tick — derived from speed + grade + sport as a rough
    /// energy-expenditure proxy. "Rough" because we don't have a treadmill
    /// integration or power meter input; METs from heart rate alone would
    /// require a user VO2max and is less reliable.
    let mets: Double?
    /// Instantaneous power in watts from a connected foot-pod / running
    /// power meter (Stryd). Nil when no power-capable pod is active.
    let powerWatts: Int?

    /// A copy with α1 replaced. Used by the post-session re-analyzer, which
    /// recomputes α1 from the raw RR series and leaves every other field alone.
    func withAlpha1(_ alpha1: Double?) -> WorkoutSample {
        WorkoutSample(
            offsetSec: offsetSec,
            heartRate: heartRate,
            distanceMeters: distanceMeters,
            paceSecPerKm: paceSecPerKm,
            cadenceStepsPerMin: cadenceStepsPerMin,
            altitudeMeters: altitudeMeters,
            alpha1: alpha1,
            mets: mets,
            powerWatts: powerWatts
        )
    }

    /// A copy with `heartRate` replaced. Used by the finalize-time wrist-HR
    /// backfill, which splices Apple Watch HR into ticks where the strap was
    /// silent and leaves every other field alone.
    func withHeartRate(_ heartRate: Int?) -> WorkoutSample {
        WorkoutSample(
            offsetSec: offsetSec,
            heartRate: heartRate,
            distanceMeters: distanceMeters,
            paceSecPerKm: paceSecPerKm,
            cadenceStepsPerMin: cadenceStepsPerMin,
            altitudeMeters: altitudeMeters,
            alpha1: alpha1,
            mets: mets,
            powerWatts: powerWatts
        )
    }

    // Custom decode so older sessions (before powerWatts existed) don't fail
    // to deserialize. Every other field is required from day one.
    enum CodingKeys: String, CodingKey {
        case offsetSec, heartRate, distanceMeters, paceSecPerKm
        case cadenceStepsPerMin, altitudeMeters, alpha1, mets, powerWatts
    }

    init(
        offsetSec: Int,
        heartRate: Int? = nil,
        distanceMeters: Double? = nil,
        paceSecPerKm: Double? = nil,
        cadenceStepsPerMin: Double? = nil,
        altitudeMeters: Double? = nil,
        alpha1: Double? = nil,
        mets: Double? = nil,
        powerWatts: Int? = nil
    ) {
        self.offsetSec = offsetSec
        self.heartRate = heartRate
        self.distanceMeters = distanceMeters
        self.paceSecPerKm = paceSecPerKm
        self.cadenceStepsPerMin = cadenceStepsPerMin
        self.altitudeMeters = altitudeMeters
        self.alpha1 = alpha1
        self.mets = mets
        self.powerWatts = powerWatts
    }

    // spec:long-function A Codable decoder cannot be decomposed in Swift:
    // every stored property must be initialized before any method on `self`
    // may be called, so a `private mutating func decodeX(...)` helper is
    // rejected outright, and `let` properties can only be assigned by `init`.
    // The alternatives are defaulting every property in its declaration (which
    // turns a missing assignment from a compile error into a silent nil) or
    // restructuring the on-disk JSON (a data migration, for a formatting rule).
    // Body is one assignment per field, in the same order as the encoder.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        offsetSec = try c.decode(Int.self, forKey: .offsetSec)
        heartRate = try c.decodeIfPresent(Int.self, forKey: .heartRate)
        distanceMeters = try c.decodeIfPresent(Double.self, forKey: .distanceMeters)
        paceSecPerKm = try c.decodeIfPresent(Double.self, forKey: .paceSecPerKm)
        cadenceStepsPerMin = try c.decodeIfPresent(Double.self, forKey: .cadenceStepsPerMin)
        altitudeMeters = try c.decodeIfPresent(Double.self, forKey: .altitudeMeters)
        alpha1 = try c.decodeIfPresent(Double.self, forKey: .alpha1)
        mets = try c.decodeIfPresent(Double.self, forKey: .mets)
        powerWatts = try c.decodeIfPresent(Int.self, forKey: .powerWatts)
    }
}

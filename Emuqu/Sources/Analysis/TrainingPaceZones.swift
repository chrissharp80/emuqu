// Training pace zones from a benchmark race time.

import Foundation

/// Training pace zones derived from a benchmark race
/// time, à la Jack Daniels' VDOT system. Returns sec/km per zone:
///   • easy — long-run / aerobic base (60–79 % vVO2max)
///   • marathon — half / marathon goal pace (~84 %)
///   • threshold — tempo / cruise intervals (~88 %)
///   • interval — VO2max efforts (~98–100 %)
///   • repetition — speed work (~105 %)
///
/// Derived from a 5K basis: easy = 5K_pace × 1.30, marathon = ×1.15,
/// threshold = ×1.06, interval = ×1.00, repetition = ×0.93. Daniels'
/// T pace sits about 5–7 % slower than 5K pace across VDOT 35–55, hence
/// ×1.06. The fixed ratios track his tables to within roughly 5–10
/// sec/km (closest at threshold and marathon) — close enough for
/// AI-readable training-pace recommendations without a full VDOT lookup
/// table.
struct TrainingPaceZones: Equatable {
    let easySecPerKm: Double
    let marathonSecPerKm: Double
    let thresholdSecPerKm: Double
    let intervalSecPerKm: Double
    let repetitionSecPerKm: Double

    /// Build zones from a 5K race-pace basis (sec/km).
    static func from5KPace(secPerKm: Double) -> TrainingPaceZones? {
        guard secPerKm > 0 else { return nil }
        return TrainingPaceZones(
            easySecPerKm: secPerKm * 1.30,
            marathonSecPerKm: secPerKm * 1.15,
            thresholdSecPerKm: secPerKm * 1.06,
            intervalSecPerKm: secPerKm * 1.00,
            repetitionSecPerKm: secPerKm * 0.93
        )
    }

    /// Build zones from a Riegel race-prediction map (5K key in
    /// meters). Returns nil when the 5K prediction is missing.
    static func from(racePredictions: [Double: Double]) -> TrainingPaceZones? {
        guard let totalSec = racePredictions[5_000] else { return nil }
        return from5KPace(secPerKm: totalSec / 5.0)
    }
}

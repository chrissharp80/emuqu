// Physical-unit conversion factors.

import Foundation

/// Canonical physical-unit conversion factors. Single source of truth so the
/// same conversion cannot drift between call sites.
enum UnitConstants {
    /// Metres per international mile (exact).
    static let metersPerMile: Double = 1609.344
    /// Feet per metre (exact: 1 / 0.3048 = 3.280839895…).
    static let feetPerMeter: Double = 3.280_84
    /// Yards per metre (exact: 1 / 0.9144 = 1.093613…).
    static let yardsPerMeter: Double = 1.093_613
    /// Miles per hour per metre-per-second (exact: 3600 / 1609.344 = 2.236936…).
    static let mphPerMetersPerSecond: Double = 2.236_936
    /// Metres per degree of latitude (mean; 1° latitude ≈ 111.32 km).
    static let metersPerDegreeLatitude: Double = 111_320
    /// Seconds in a calendar day of 24 hours.
    static let secondsPerDay: TimeInterval = 86_400
}

// Hours of recovery needed, from the training-load projection.

import Foundation

/// Garmin-style "hours of recovery needed" estimate derived from the
/// user's training load: the whole days of complete rest until TSB is back
/// to ≥ 0 under the Banister projection, expressed in hours.
enum RecoveryTimeEstimate {
    /// Hours of recovery needed before TSB returns to ≥ 0 at zero
    /// added load. nil when already fresh, when an input is missing, or
    /// when freshness is more than 30 days away.
    static func hoursFromTrainingLoad(atl: Double?, ctl: Double?) -> Double? {
        guard let atl, let ctl, atl > ctl else { return nil }
        // Days-until-fresh from the projection model is exact for the
        // EWMA decay; whole days converted to hours.
        guard let days = TrainingLoadProjection.daysUntilFresh(currentATL: atl, currentCTL: ctl) else {
            return nil
        }
        return Double(days) * 24.0
    }
}

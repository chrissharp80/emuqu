// The highest sustained HRV window of a recording and its figures.

import Foundation

/// Peak autonomic capacity metrics - highest sustained HRV values observed
/// These represent physiological capacity, NOT readiness for training
/// "Sustained" = ≥4 min contiguous, artifact-clean, not an isolated spike
struct PeakCapacity: Codable {
    /// Highest sustained RMSSD observed (ms)
    let peakRMSSD: Double
    /// SDNN at the peak RMSSD window (ms)
    let peakSDNN: Double
    /// Total spectral power at the peak window (ms²), if available
    let peakTotalPower: Double?
    /// Duration of the peak window in minutes
    let windowDurationMinutes: Double
    /// Relative position of peak window within sleep (0.0-1.0)
    let windowRelativePosition: Double?
    /// Mean HR during the peak window (bpm)
    let windowMeanHR: Double?
}

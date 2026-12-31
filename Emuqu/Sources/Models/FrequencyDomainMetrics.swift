// The frequency-domain HRV metrics of an analysis window (VLF, LF, HF power
// and their ratios).

import Foundation

/// Frequency-domain HRV metrics
struct FrequencyDomainMetrics: Codable {
    /// Very low frequency power (ms²) - nil if window < 10 min
    let vlf: Double?
    /// Low frequency power (ms²) - 0.04-0.15 Hz
    let lf: Double
    /// High frequency power (ms²) - 0.15-0.4 Hz
    let hf: Double
    /// LF/HF ratio - nil if HF is 0
    let lfHfRatio: Double?
    /// Total power (VLF + LF + HF)
    let totalPower: Double

    /// LF in normalized units (LF / (LF + HF) * 100)
    var lfNu: Double? {
        let sum = lf + hf
        guard sum > 0 else { return nil }
        return lf / sum * 100
    }

    /// HF in normalized units (HF / (LF + HF) * 100)
    var hfNu: Double? {
        let sum = lf + hf
        guard sum > 0 else { return nil }
        return hf / sum * 100
    }
}

// The time-domain HRV metrics of an analysis window (mean RR, SDNN, RMSSD,
// pNN50, heart rate range), Codable with older payloads still decoding.

import Foundation

/// Time-domain HRV metrics
struct TimeDomainMetrics: Codable {
    static let currentSchemaVersion = 1

    /// Mean RR interval (ms)
    let meanRR: Double
    /// Standard deviation of RR intervals (ms)
    let sdnn: Double
    /// Root mean square of successive differences (ms)
    let rmssd: Double
    /// Percentage of successive RR differences > 50ms
    let pnn50: Double
    /// Standard deviation of successive differences (ms)
    let sdsd: Double
    /// Mean heart rate (bpm)
    let meanHR: Double
    /// Standard deviation of heart rate (bpm)
    let sdHR: Double
    /// Minimum heart rate (bpm)
    let minHR: Double
    /// Maximum heart rate (bpm)
    let maxHR: Double
    /// HRV Triangular Index (N / max histogram bin)
    let triangularIndex: Double?
    /// True when `minHR`/`maxHR` are mean ± SD stand-ins rather than
    /// measured: a result saved before they were stored, or one built with
    /// the fixture initializer. Encoded only when true, so the marker
    /// survives a re-save.
    let hrRangeIsApproximate: Bool

    /// Convenience initializer for fixtures: min/max HR are approximated as
    /// mean ± SD, not measured (`hrRangeIsApproximate`). Production analysis
    /// passes measured values through the full initializer below.
    init(
        meanRR: Double,
        sdnn: Double,
        rmssd: Double,
        pnn50: Double,
        sdsd: Double,
        meanHR: Double,
        sdHR: Double,
        triangularIndex: Double?
    ) {
        self.meanRR = meanRR
        self.sdnn = sdnn
        self.rmssd = rmssd
        self.pnn50 = pnn50
        self.sdsd = sdsd
        self.meanHR = meanHR
        self.sdHR = sdHR
        minHR = meanHR - sdHR // Approximate from SD
        maxHR = meanHR + sdHR
        self.triangularIndex = triangularIndex
        hrRangeIsApproximate = true
    }

    /// Full initializer with min/max HR
    init(
        meanRR: Double,
        sdnn: Double,
        rmssd: Double,
        pnn50: Double,
        sdsd: Double,
        meanHR: Double,
        sdHR: Double,
        minHR: Double,
        maxHR: Double,
        triangularIndex: Double?
    ) {
        self.meanRR = meanRR
        self.sdnn = sdnn
        self.rmssd = rmssd
        self.pnn50 = pnn50
        self.sdsd = sdsd
        self.meanHR = meanHR
        self.sdHR = sdHR
        self.minHR = minHR
        self.maxHR = maxHR
        self.triangularIndex = triangularIndex
        hrRangeIsApproximate = false
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case meanRR, sdnn, rmssd, pnn50, sdsd, meanHR, sdHR, minHR, maxHR, triangularIndex
        case hrRangeIsApproximate
    }

    /// Codable with defaults for missing fields
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Schema version: absent in legacy data → defaults to 0
        _ = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
        meanRR = try container.decode(Double.self, forKey: .meanRR)
        sdnn = try container.decode(Double.self, forKey: .sdnn)
        rmssd = try container.decode(Double.self, forKey: .rmssd)
        pnn50 = try container.decode(Double.self, forKey: .pnn50)
        sdsd = try container.decode(Double.self, forKey: .sdsd)
        meanHR = try container.decode(Double.self, forKey: .meanHR)
        sdHR = try container.decode(Double.self, forKey: .sdHR)
        triangularIndex = try container.decodeIfPresent(Double.self, forKey: .triangularIndex)
        // Default min/max from SD if not present (backwards compatibility),
        // and say so.
        let storedMin = try container.decodeIfPresent(Double.self, forKey: .minHR)
        let storedMax = try container.decodeIfPresent(Double.self, forKey: .maxHR)
        minHR = storedMin ?? (meanHR - sdHR)
        maxHR = storedMax ?? (meanHR + sdHR)
        hrRangeIsApproximate = try container.decodeIfPresent(Bool.self, forKey: .hrRangeIsApproximate)
            ?? (storedMin == nil || storedMax == nil)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentSchemaVersion, forKey: .schemaVersion)
        try container.encode(meanRR, forKey: .meanRR)
        try container.encode(sdnn, forKey: .sdnn)
        try container.encode(rmssd, forKey: .rmssd)
        try container.encode(pnn50, forKey: .pnn50)
        try container.encode(sdsd, forKey: .sdsd)
        try container.encode(meanHR, forKey: .meanHR)
        try container.encode(sdHR, forKey: .sdHR)
        try container.encode(minHR, forKey: .minHR)
        try container.encode(maxHR, forKey: .maxHR)
        try container.encodeIfPresent(triangularIndex, forKey: .triangularIndex)
        if hrRangeIsApproximate { try container.encode(true, forKey: .hrRangeIsApproximate) }
    }
}

// The autonomic indices of an analysis window: stress, PNS and SNS indices,
// readiness, respiration and the nocturnal heart rate figures.

import Foundation

/// ANS Indexes (Autonomic Nervous System)
struct ANSMetrics: Codable {
    /// Baevsky's Stress Index (SI)
    let stressIndex: Double?
    /// Parasympathetic Nervous System Index (-3 to +3 typical)
    let pnsIndex: Double?
    /// Sympathetic Nervous System Index (-3 to +3 typical)
    let snsIndex: Double?
    /// HRV-only readiness score (1-10 scale) from the analysis pipeline.
    /// This is the *input* to RecoveryScoreCalculator, which combines it with
    /// sleep quality and vitals (v3.oct2026 architecture) to produce the
    /// composite `HRVSession.recoveryScore`.
    let readinessScore: Double?
    /// Estimated respiration rate (breaths/min)
    let respirationRate: Double?
    /// Nocturnal HR dip percentage: (daytimeHR - sleepHR) / daytimeHR * 100
    /// Normal range: 10-20%. <10% = blunted (cardiovascular risk), >20% = exaggerated
    let nocturnalHRDip: Double?
    /// Daytime resting HR used for dip calculation (bpm)
    let daytimeRestingHR: Double?
    /// Nocturnal median HR used for dip calculation (bpm)
    let nocturnalMedianHR: Double?
}

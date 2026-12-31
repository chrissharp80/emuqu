// The nonlinear HRV metrics of an analysis window (Poincare, entropy, DFA).

import Foundation

/// Nonlinear HRV metrics (Poincaré plot, entropy, DFA)
struct NonlinearMetrics: Codable {
    /// Short-term variability (perpendicular to line of identity)
    let sd1: Double
    /// Long-term variability (along line of identity)
    let sd2: Double
    /// SD1/SD2 ratio
    let sd1Sd2Ratio: Double
    /// Sample entropy (complexity measure)
    let sampleEntropy: Double?
    /// Approximate entropy
    let approxEntropy: Double?
    /// DFA α1 (short-term fractal scaling, 4-16 beats)
    let dfaAlpha1: Double?
    /// DFA α2 (long-term fractal scaling, 16-64 beats)
    let dfaAlpha2: Double?
    /// R² fit quality for α1
    let dfaAlpha1R2: Double?
}

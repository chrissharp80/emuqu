// The metrics an importer can fill without a measurement.

import Foundation

/// A metric an importer had to fill without a measurement. `TimeDomainMetrics`
/// and `NonlinearMetrics` hold these as plain numbers, so the result's
/// `estimatedMetrics` says which ones are stand-ins: display marks them as
/// estimates, and baselines, trends, cause rules, AI context and Apple Health
/// leave them out.
enum EstimatedMetric: String, CaseIterable, Sendable {
    case sdnn, pnn50, sdsd, sdHR, hrRange, sd1, sd2, sd1Sd2Ratio
    /// The beat count is unknown: `cleanBeatCount` holds 0 in its place.
    case beatCount
    /// Mean RR and mean HR worked out from the RR extremes, not stated.
    case meanRR, meanHR
    /// The session's length (its end date) worked out, not stated.
    case duration
}

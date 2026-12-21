// How the trend rows read a change against an average (display only).

import Foundation

/// How the trend rows read a change against an average. Display only: no
/// score reads these. The recovery score's own HRV band
/// (`RecoveryScoreCalculator.hrvBaselineBand`) decides HRV against the
/// baseline wherever one exists.
enum TrendBands {
    /// A delta within ±this percent is coloured neutral: inside day-to-day
    /// noise for any metric shown with a delta.
    static let neutralDeltaPercent: Double = 5
    /// A worsening beyond this percent is coloured as a warning rather than
    /// a caution.
    static let warningDeltaPercent: Double = 15
    /// Before a baseline exists, RMSSD within ±this percent of the recent
    /// average reads as consistent with it.
    static let hrvConsistentPercent: Double = 10
    /// Before or with a baseline, an RMSSD change beyond this percent is
    /// worded as strong.
    static let hrvStrongChangePercent: Double = 20
}

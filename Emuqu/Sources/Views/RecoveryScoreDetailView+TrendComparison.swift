// The recovery-score detail screen's trend comparison card.

import Charts
import SwiftUI

extension RecoveryScoreDetailView {
    /// The "Trend Analysis" comparison card (current
    /// vs recent-average vs personal baseline for RMSSD / RHR / Stress /
    /// Readiness). Fed from this view's `result` + `recentSessions`.
    @ViewBuilder
    var trendComparisonSection: some View {
        if recentSessions.count >= 2 {
            TrendComparisonCard(
                result: result, session: session, recentSessions: recentSessions, baselineStats: baselineStats,
                hrvReplacedByBaseline: hrvReplacedByBaseline
            )
        }
    }
}

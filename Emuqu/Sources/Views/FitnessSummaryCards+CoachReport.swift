// The Coach Report card: the on-demand button that renders the report and
// stages its email draft.

import Charts
import CoreLocation
import MapKit
import MessageUI
import SwiftUI

extension FitnessSummaryCards {
    /// On-demand Coach Report button. Generates a
    /// fresh comprehensive report from the current session and stages
    /// the email composer (app-root sheet picks it up). Always
    /// available regardless of the auto-toggle in Settings — the
    /// toggle controls AUTO behavior; the manual button is forever-on.
    @ViewBuilder
    var coachReportCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(String(localized: "Coach Report", bundle: LanguageManager.appBundle), systemImage: "doc.text.magnifyingglass")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            Text(String(localized: "Comprehensive coach-style breakdown of this workout — every metric, comparisons against your history, and recommendations for tomorrow. Built from this session's data, so it stays current if you re-tag or fix anything.", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundStyle(AppTheme.textTertiary)
            CoachReportButton(session: session, progress: $reportShare.coachReport)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

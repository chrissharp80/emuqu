// The Physiology card: Pa:Hr decoupling and efficiency factor, or why
// they could not be computed.

import Charts
import CoreLocation
import MapKit
import MessageUI
import SwiftUI

extension FitnessSummaryCards {
    /// Pa:Hr decoupling + EF, a secondary "Physiology" group. HRR has its
    /// own card.
    var physiologyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Physiology", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            decouplingRow
            efficiencyFactorRow
            // Nothing to show? A one-line note says why, under the header.
            physiologyEmptyNote
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private var physiologyEmptyNote: some View {
        if session.workoutMetadata?.decouplingPercent == nil,
           session.workoutMetadata?.efficiencyFactor == nil {
            Text(String(localized: "Needs more time + distance to compute drift metrics.", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    @ViewBuilder
    private var efficiencyFactorRow: some View {
        if let ef = session.workoutMetadata?.efficiencyFactor {
            headlineRow(
                String(localized: "Efficiency Factor", bundle: LanguageManager.appBundle),
                value: String(format: "%.2f", locale: LanguageManager.appLocale, ef),
                caption: String(localized: "normalized pace ÷ avg HR", bundle: LanguageManager.appBundle)
            )
        }
    }

    @ViewBuilder
    private var decouplingRow: some View {
        if let decoupling = session.workoutMetadata?.decouplingPercent {
            headlineRow(
                String(localized: "Pa:Hr Decoupling", bundle: LanguageManager.appBundle),
                value: String(format: "%+.1f%%", locale: LanguageManager.appLocale, decoupling),
                caption: decoupling < 5 ? String(localized: "strong aerobic efficiency", bundle: LanguageManager.appBundle) : String(localized: "efficiency drifted", bundle: LanguageManager.appBundle)
            )
        }
    }
}

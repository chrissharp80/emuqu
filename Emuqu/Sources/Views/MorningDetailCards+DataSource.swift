// The data-source card: where the beats came from, the streamed, device and
// analyzed beat counts, and how often the strap reconnected.

import Charts
import SwiftUI

extension MorningDetailCards {
    func dataSourceSummaryCard(_ summary: HRVSession.DataSourceSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            dataSourceHeader(summary)
            Text(summary.description)
                .font(.subheadline)
                .foregroundColor(AppTheme.textPrimary)
            beatBreakdown(summary)
            reconnectNote(summary)
        }
        .padding()
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
    }

    /// Streamed / device / analyzed beat counts side by side. The device column
    /// only appears when a post-hoc device fetch contributed anything.
    private func beatBreakdown(_ summary: HRVSession.DataSourceSummary) -> some View {
        HStack(spacing: 0) {
            beatColumn(summary.streamingBeats, label: String(localized: "Streamed", bundle: LanguageManager.appBundle))
            if let db = summary.deviceBeats {
                beatColumn(db, label: String(localized: "Device", bundle: LanguageManager.appBundle))
            }
            beatColumn(
                summary.totalBeats,
                label: String(localized: "Analyzed", bundle: LanguageManager.appBundle),
                color: AppTheme.sage
            )
        }
    }

    private func beatColumn(_ count: Int, label: String, color: Color? = nil) -> some View {
        VStack(spacing: 2) {
            Text(Self.beatFormatter.string(from: NSNumber(value: count)) ?? "\(count)")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundColor(color ?? AppTheme.textPrimary)
            Text(label)
                .font(.caption2)
                .foregroundColor(AppTheme.textTertiary)
        }
        .frame(maxWidth: .infinity)
    }

    /// Number formatter for beat counts, in the app language.
    private static var beatFormatter: NumberFormatter {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = LanguageManager.appLocale
        return f
    }
}

@MainActor
private func dataSourceHeader(_ summary: HRVSession.DataSourceSummary) -> some View {
    HStack(spacing: 6) {
        Image(systemName: "externaldrive.fill.badge.checkmark")
            .foregroundColor(AppTheme.primary)
        Text(String(localized: "DATA SOURCE", bundle: LanguageManager.appBundle))
            .font(.caption.weight(.semibold))
            .foregroundColor(AppTheme.textTertiary)
            .tracking(1)
        Spacer()
        Text(AppTheme.dataSourceLabel(summary.source))
            .font(.caption2.weight(.medium))
            .foregroundColor(AppTheme.dataSourceColor(summary.source))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(AppTheme.dataSourceColor(summary.source).opacity(0.15))
            .cornerRadius(6)
    }
}

@ViewBuilder
@MainActor
private func reconnectNote(_ summary: HRVSession.DataSourceSummary) -> some View {
    if summary.reconnectCount > 0 {
        HStack(spacing: 4) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.caption2)
                .foregroundColor(AppTheme.softGold)
            Text(String(localized: "\(summary.reconnectCount) reconnections during recording", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundColor(AppTheme.textTertiary)
            Spacer()
        }
    }
}

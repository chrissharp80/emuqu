// The HRV metric card: the night's RMSSD and its tier against the scoring baseline.

import Charts
import SwiftUI

extension MorningDetailCards {
    var hrvMetricCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            hrvSection
            hrvReadout
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .accessibilityElement(children: .combine)
        .padding()
        .frame(maxWidth: .infinity)
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
    }

    private var hrvReadout: some View {
        VStack(spacing: 4) {
            hrvValue
            // Against the scoring baseline on the score's own bands, as "What
            // This Means" words it; a reading the score replaced with the
            // baseline is named as not used rather than graded.
            Text(hrvTierLabel)
                .font(.caption)
                .foregroundColor(hrvTierTextColor)
        }
    }

    private var hrvReplacedByBaseline: HRVReadingSetAside? {
        HRVReadingSetAside.replacedByBaseline(vm.displaySession.hrvDataQuality, baselineKnown: vm.baselineStats != nil)
    }

    private var hrvTierLabel: String {
        guard hrvReplacedByBaseline == nil else { return ScoreBreakdownCopy.setAsideLabel }
        return AppTheme.hrvLabel(vm.displayResult.timeDomain.rmssd, baselineStats: vm.baselineStats, settings: settingsManager.settings)
    }

    private var hrvTierTextColor: Color {
        guard hrvReplacedByBaseline == nil else { return AppTheme.textSecondary }
        return AppTheme.hrvTextColor(vm.displayResult.timeDomain.rmssd, baselineStats: vm.baselineStats, settings: settingsManager.settings)
    }

    private var hrvValue: some View {
        HStack(alignment: .lastTextBaseline, spacing: 2) {
            Text(String(format: "%.0f", locale: LanguageManager.appLocale, vm.displayResult.timeDomain.rmssd))
                // Dynamic Type via @ScaledMetric.
                .font(.system(size: metricValueFontSize, weight: .bold))
            Text(String(localized: "ms", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.textTertiary)
        }
    }

    private var hrvSection: some View {
        HStack {
            Image(systemName: "waveform.path.ecg")
                .foregroundColor(AppTheme.primary)
            Text(String(localized: "HRV", bundle: LanguageManager.appBundle))
                .font(.caption.weight(.semibold))
                .foregroundColor(AppTheme.textTertiary)
                .tracking(1)
        }
    }
}

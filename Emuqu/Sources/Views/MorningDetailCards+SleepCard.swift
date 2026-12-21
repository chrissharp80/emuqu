// The compact sleep card: the night's sleep hours, its verdict on the
// recovery score's sleep scale, a credited nap, and the waiting states.

import Charts
import SwiftUI

extension MorningDetailCards {
    var sleepMetricCardCompact: some View {
        VStack(alignment: .leading, spacing: 8) {
            sleepSection

            sleepDurationValue
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
    }

    private var sleepSection: some View {
        HStack {
            Image(systemName: "moon.fill")
                .foregroundColor(AppTheme.primary)
            Text(String(localized: "SLEEP", bundle: LanguageManager.appBundle))
                .font(.caption.weight(.semibold))
                .foregroundColor(AppTheme.textTertiary)
                .tracking(1)
        }
    }

    @ViewBuilder
    private var sleepDurationValue: some View {
        if let sleep = vm.healthKitSleep {
            sleepDurationReadout(sleep)
        } else {
            sleepPlaceholder(vm.sleepCardState)
        }
    }

    @ViewBuilder
    private func sleepPlaceholder(_ state: SleepCardState) -> some View {
        switch state {
        case .loading:
            loadingSection
        case .waitingForHealthSleep:
            Text(String(localized: "No sleep in Apple Health yet. It fills in when it arrives.", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
        case .loaded, .unanswered:
            Text(String(localized: "--", bundle: LanguageManager.appBundle))
                .font(.system(size: metricValueFontSize, weight: .bold))
                .foregroundColor(AppTheme.textTertiary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func sleepDurationReadout(_ sleep: SleepData) -> some View {
        VStack(spacing: 4) {
            HStack(alignment: .lastTextBaseline, spacing: 2) {
                // The night alone; a nap is named under the verdict.
                Text(String(format: "%.1f", locale: LanguageManager.appLocale, Double(sleep.nightSleepMinutes) / 60.0))
                    // Dynamic Type via @ScaledMetric.
                    .font(.system(size: metricValueFontSize, weight: .bold))
                Text(String(localized: "hrs", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .foregroundColor(AppTheme.textTertiary)
            }
            Text(sleepVerdict(sleep).localizedWord)
                .font(.caption.weight(.medium))
                .foregroundColor(sleepVerdict(sleep).color)
            if let nap = sleep.napShortLine { napCaption(nap) }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    /// A credited nap, named apart from the night with its times and source.
    private func napCaption(_ line: String) -> some View {
        Text(verbatim: line)
            .font(.caption2)
            .foregroundColor(AppTheme.textTertiary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var loadingSection: some View {
        VStack(spacing: 6) {
            ProgressView()
                .scaleEffect(0.8)
            Text(String(localized: "Loading...", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.textTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    /// The `ScoreVerdict` ladder Sleep detail grades with, so the label and
    /// colour here match the screen this card opens.
    func sleepVerdict(_ sleep: SleepData) -> ScoreVerdict {
        ScoreVerdict(score: sleepScoreForLabel(sleep))
    }

    /// The same sleep score the recovery score uses
    /// (`RecoveryScoreCalculator.calculateSleepScore`), with the night's own
    /// age, so the label can't disagree with the score. Unrounded, as Sleep detail passes it:
    /// `ScoreVerdict` rounds, so truncating here read 74.6 as "Fair" on this
    /// card and "Good" on the screen it opens.
    func sleepScoreForLabel(_ sleep: SleepData) -> Double {
        let settings = settingsManager.settings
        let score = RecoveryScoreCalculator.calculateSleepScore(
            sleepData: sleep,
            typicalSleepHours: settings.typicalSleepHours,
            userAge: vm.scoringConfig(for: vm.displaySession).userAge
        )
        return score ?? 0
    }
}

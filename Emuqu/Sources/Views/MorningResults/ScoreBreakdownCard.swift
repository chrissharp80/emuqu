import SwiftUI

/// Visual breakdown of the composite recovery score showing each factor's
/// contribution (HRV, sleep, training, vitals) with bar charts and penalties.
struct ScoreBreakdownCard: View {
    @Environment(\.dependencies) private var dependencies
    let breakdown: RecoveryScoreCalculator.ScoreBreakdown

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            breakdownHeader

            factorRows

            penaltiesSection
        }
    }

    private var breakdownHeader: some View {
        HStack {
            Image(systemName: "chart.bar.fill")
                .foregroundColor(AppTheme.primary)
            Text(String(localized: "SCORE BREAKDOWN", bundle: LanguageManager.appBundle))
                .font(.caption.weight(.semibold))
                .foregroundColor(AppTheme.textTertiary)
                .tracking(1)
            Spacer()
        }
    }

    private var temperatureUnit: TemperatureUnit {
        dependencies.app.settingsManager.settings.temperatureUnit
    }

    private var factorRows: some View {
        ForEach(breakdown.factors) { factor in
            VStack(alignment: .leading, spacing: 6) {
                factorHeader(factor)
                factorBar(factor)
                Text(verbatim: factor.displayDetail(temperatureUnit: temperatureUnit))
                    .font(.caption)
                    .foregroundColor(AppTheme.textTertiary)
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(factorAccessibilityLabel(factor))
        }
    }

    /// The same label and detail the row shows.
    private func factorAccessibilityLabel(_ factor: RecoveryScoreCalculator.ScoreFactor) -> String {
        let label = RecoveryDetailCopy.factorName(factor.label)
        let score = Self.shownFactorScore(factor)
        let impact = switch factor.impact {
        case .positive: String(localized: "positive", bundle: LanguageManager.appBundle)
        case .neutral: String(localized: "neutral", bundle: LanguageManager.appBundle)
        case .negative: String(localized: "negative", bundle: LanguageManager.appBundle)
        }
        let weight = Self.weightPercent(factor)
        let detail = factor.displayDetail(temperatureUnit: temperatureUnit)
        return String(localized: "\(label): \(score) out of 100, \(impact) impact, weight \(weight) percent. \(detail)", bundle: LanguageManager.appBundle)
    }

    private func factorHeader(_ factor: RecoveryScoreCalculator.ScoreFactor) -> some View {
        HStack {
            HStack(spacing: 6) {
                Circle()
                    .fill(factorColor(factor.impact))
                    .frame(width: 8, height: 8)
                Text(verbatim: RecoveryDetailCopy.factorName(factor.label))
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(AppTheme.textPrimary)
            }
            Spacer()
            Text(verbatim: Self.shownFactorScore(factor))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundColor(factorColor(factor.impact))
            Text("\u{00D7} \(Self.weightPercent(factor))%")
                .font(.caption)
                .foregroundColor(AppTheme.textTertiary)
        }
    }

    /// A factor's weight as the whole percent shown on screen and read by
    /// VoiceOver: rounded, not truncated, the way the recovery-score detail
    /// screen rounds it, so one factor never shows two weights.
    /// The factor's 0–100 score as shown, "—" when it is not a finite number.
    static func shownFactorScore(_ factor: RecoveryScoreCalculator.ScoreFactor) -> String {
        ScoreVerdict.shownScore(factor.score).map { "\($0)" } ?? "—"
    }

    static func weightPercent(_ factor: RecoveryScoreCalculator.ScoreFactor) -> Int {
        Int((factor.weight * 100).rounded())
    }

    private func factorBar(_ factor: RecoveryScoreCalculator.ScoreFactor) -> some View {
        GeometryReader { geo in
            factorBarTrack(factor, width: geo.size.width)
        }
        .frame(height: 6)
    }

    private func factorBarTrack(_ factor: RecoveryScoreCalculator.ScoreFactor, width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 3)
                .fill(factorColor(factor.impact).opacity(0.15))
                .frame(height: 6)
            RoundedRectangle(cornerRadius: 3)
                .fill(factorColor(factor.impact))
                .frame(width: width * CGFloat(factor.score / 100), height: 6)
        }
    }

    private func penaltyRow(_ penalty: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundColor(AppTheme.terracotta)
            Text(verbatim: penalty)
                .font(.caption)
                .foregroundColor(AppTheme.textSecondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Penalty: \(penalty)", bundle: LanguageManager.appBundle))
    }

    @ViewBuilder
    private var penaltiesSection: some View {
        let penalties = breakdown.displayPenalties
        if !penalties.isEmpty {
            Divider()
                .padding(.vertical, 4)
            ForEach(penalties, id: \.self) { penaltyRow($0) }
        }
    }

    private func factorColor(_ impact: RecoveryScoreCalculator.ScoreFactor.Impact) -> Color {
        switch impact {
        case .positive: AppTheme.sage
        case .neutral: AppTheme.softGold
        case .negative: AppTheme.terracotta
        }
    }
}

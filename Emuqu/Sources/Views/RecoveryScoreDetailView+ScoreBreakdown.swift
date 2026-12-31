// The recovery-score detail screen's score breakdown: one row per factor with
// its bar, the scoring provenance footnote and the SpO2 penalty badge.

import Charts
import SwiftUI

extension RecoveryScoreDetailView {
    var scoreBreakdownSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading(String(localized: "Score breakdown", bundle: LanguageManager.appBundle))
            breakdownRows
            breakdownFootnote
            scoringProvenance
        }
    }

    /// Which algorithm produced this score, and how much of it is calibrated
    /// rather than validated.
    ///
    /// Two of the conditions for keeping unvalidated scoring heuristics in
    /// place rather than removing them are about this view. The unvalidated
    /// status has to be
    /// visible WHEREVER the composite is explained — not only on the
    /// methodology page a reader may never open — and a historical record has
    /// to show the version that produced it rather than being read as though
    /// today's algorithm made it.
    ///
    /// A score decoded from before versioning existed reads `unversioned`,
    /// which is the honest answer: the archive cannot tell v1 from v2.
    @ViewBuilder
    private var scoringProvenance: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(scoringVersionLine)
            Text(String(localized: "The inputs are research-informed; the weights and bands are calibrated, not outcome-validated. Tap How Emuqu Scores Recovery for which is which.", bundle: LanguageManager.appBundle))
        }
        .font(.system(size: dt12))
        .foregroundStyle(AppTheme.textTertiary)
        .padding(.top, 6)
    }

    /// A frozen score with no stored breakdown has no recorded version: the
    /// breakdown shown is today's recompute, whose version is not the one
    /// that produced the score.
    private var scoringVersionLine: String {
        let versionRecorded = session.recoveryScore == nil || session.scoreBreakdown != nil
        guard versionRecorded, breakdown.scoringVersion != ScoringVersion.unversioned else {
            return String(localized: "Scored before score versions were recorded", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Scored by \(breakdown.scoringVersion)", bundle: LanguageManager.appBundle)
    }

    private var breakdownRows: some View {
        VStack(spacing: 8) {
            ForEach(breakdown.factors) { factor in
                breakdownRow(factor: factor)
            }
        }
    }

    /// The weights come from this score's own factors (they differ by tier),
    /// so the footnote can't contradict the rows above it.
    private var breakdownFootnote: some View {
        let weights = breakdown.factors
            .map { "\(RecoveryDetailCopy.factorName($0.label)) \(Int(($0.weight * 100).rounded()))%" }
            .joined(separator: ", ")
        let prose = String(localized: "HRV is your core recovery signal. Sleep is the lever you can move tonight. Vitals add overnight heart rate, breathing rate and temperature, which can shift on nights when HRV does not.", bundle: LanguageManager.appBundle)
        return Text(String(localized: "Weights for this score: \(weights).", bundle: LanguageManager.appBundle) + " " + prose)
            .font(.system(size: dt12))
            .foregroundStyle(AppTheme.textTertiary)
            .padding(.top, 4)
    }

    func breakdownRow(factor: RecoveryScoreCalculator.ScoreFactor) -> some View {
        let isExpanded = expandedFactor == factor.label
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                expandedFactor = isExpanded ? nil : factor.label
            }
        } label: {
            breakdownRowLabel(factor: factor, isExpanded: isExpanded)
        }
        .buttonStyle(.plain)
    }

    func breakdownRowLabel(factor: RecoveryScoreCalculator.ScoreFactor, isExpanded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            breakdownHeader(factor: factor, color: factorColor(factor))
            breakdownBar(factor: factor, color: factorColor(factor))
            if isExpanded {
                // Written now from the factor's facts, so it follows the app
                // language and temperature unit rather than the night's.
                Text(verbatim: factor.displayDetail(temperatureUnit: settingsManager.settings.temperatureUnit))
                    .font(.system(size: dt13))
                    .foregroundStyle(AppTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(AppTheme.cardBackground)
        )
    }

    func breakdownHeader(factor: RecoveryScoreCalculator.ScoreFactor, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: RecoveryDetailCopy.factorName(factor.label))
                .font(.system(size: dt15, weight: .semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Spacer()
            Text(verbatim: ScoreVerdict.shownScore(factor.score).map { "\($0)" } ?? "—")
                .font(.system(size: dt17, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(color)
            Text(verbatim: "× \(Int((factor.weight * 100).rounded()))%")
                .font(.system(size: dt12))
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    func breakdownBar(factor: RecoveryScoreCalculator.ScoreFactor, color: Color) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(AppTheme.textTertiary.opacity(0.15))
                    .frame(height: 6)
                RoundedRectangle(cornerRadius: 4)
                    .fill(color)
                    .frame(width: geo.size.width * (factor.score / 100), height: 6)
            }
        }
        .frame(height: 6)
    }

    func factorColor(_ factor: RecoveryScoreCalculator.ScoreFactor) -> Color {
        switch factor.score {
        case 80...:  AppTheme.wongOptimal
        case 60..<80: AppTheme.wongGood
        case 45..<60: AppTheme.wongCaution
        default:      AppTheme.wongAttention
        }
    }

    @ViewBuilder
    var spo2PenaltyBadge: some View {
        HStack(spacing: 8) {
            Image(systemName: "minus.circle.fill")
                .foregroundStyle(AppTheme.wongAttention)
            Text(RecoveryDetailCopy.spo2PenaltyText(points: spo2Penalty.points, value: spo2Penalty.value))
                .font(.system(size: dt13))
                .foregroundStyle(AppTheme.textPrimary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(AppTheme.wongAttention.opacity(0.1))
        )
    }
}

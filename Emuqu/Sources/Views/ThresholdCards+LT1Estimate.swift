// The α1-estimated aerobic threshold (LT1) card: the HR at the session's
// first sustained downward α1 = 0.75 crossing.

import SwiftUI

// There is deliberately no LTHR update suggestion here.
//
// It invited the user to replace their configured LTHR with this session's
// α1-estimated LT1. Those are different anchors: LT1 is the aerobic threshold
// α1 ≈ 0.75 proxies, while LTHR follows Friel's much harder time-trial
// protocol and is the denominator `WorkoutAnalyzer` divides by for hrTSS.
// LT1 sits well below LTHR, so taking the advice shrank the denominator and
// inflated every later training-load figure. The estimate is still shown,
// correctly labelled; only the recommendation is gone. See docs/ARCHITECTURE.md.

extension ThresholdCards {
    /// Uses the first sustained downward α1 = 0.75 crossing to estimate
    /// the user's aerobic threshold (LT1 / VT1) in HR terms.
    ///
    /// Validity: Rogers & Gronwald 2021 found α1 crossing 0.75 lands within
    /// ~2 bpm of gas-exchange VT1 on average (15 men, ICC 0.96 for HR, limits
    /// −12 to +8 bpm). Later cohorts agree less tightly — about ±10 bpm for
    /// an individual, and not at all once fatigued (Van Hooren 2023). This
    /// card surfaces that information without
    /// injecting it into TRIMP / hrTSS (which use published, validated
    /// formulas anchored to the user's configured LTHR). LT1 is not LTHR, so
    /// the card shows the estimate without suggesting it replace the setting
    /// (see the note at the top of this file).
    ///
    /// Sources: Rogers & Gronwald 2021 (PMC7845545); Schaffarczyk 2022
    /// (PMC9894976); Van Hooren 2023 (PMID 37916488); Sempere-Ruiz 2024
    /// (10.3389/fphys.2024.1329360).
    ///
    /// The crossing is the α1 report's own first sustained AT1 crossing
    /// (`Alpha1ReportCards.alpha1BandTotals`), so this card, the report, the
    /// stored snapshot and the PDF name the same moment. Requires HR data at
    /// that moment; otherwise there is no bpm value to report.
    @ViewBuilder
    var alpha1LT1EstimateCard: some View {
        let samples = session.workoutMetadata?.samples ?? []
        let bands = Alpha1ReportCards.alpha1BandTotals(samples: samples, shadows: Alpha1ReportCards.ectopicShadows(in: samples))
        if let firstDown = bands.firstCrossing, let lt1HR = firstDown.1 {
            VStack(alignment: .leading, spacing: 8) {
                lt1CardHeader
                lt1Readout(lt1HR: lt1HR, offsetSec: firstDown.0)
                Text(String(localized: "HR at which your α1 crossed 0.75. In lab comparisons this lands within about ±10 bpm of the gas-exchange aerobic threshold (Rogers & Gronwald 2021; Schaffarczyk 2022; Van Hooren 2023).", bundle: LanguageManager.appBundle))
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private var lt1CardHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(String(localized: "α1-estimated aerobic threshold (LT1)", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            Spacer()
            Text(String(localized: "estimate", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }
}

@MainActor
private func lt1Readout(lt1HR: Int, offsetSec: Int) -> some View {
    HStack(alignment: .lastTextBaseline) {
        Text("\(lt1HR)")
            .scaledFont(size: 32, weight: .semibold)
            .foregroundStyle(AppTheme.sageText)
        Text(String(localized: "bpm", bundle: LanguageManager.appBundle))
            .font(.caption)
            .foregroundStyle(AppTheme.textSecondary)
        Spacer()
        Text(String(localized: "at \(offsetSec / 60):\(String(format: "%02d", offsetSec % 60))", bundle: LanguageManager.appBundle))
            .font(.caption.monospacedDigit())
            .foregroundStyle(AppTheme.textSecondary)
    }
}

// The inline physiology card: the live DFA alpha1 readout, its band badge,
// the indicator bar and the band captions.

import CoreLocation
import MapKit
import SwiftUI

extension FitnessRecordingView {
    var physiologyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            alpha1Readout
            alpha1IndicatorBar
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AppTheme.cardBackground))
    }

    private var alpha1Readout: some View {
        HStack(alignment: .top, spacing: 14) {
            alpha1Value
            Spacer()
            alpha1BandBadge
        }
    }

    private var alpha1BandBadge: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(displayedAlpha1Band.localizedLabel)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(AppTheme.dustyRose.opacity(0.2)))
                .foregroundStyle(AppTheme.dustyRose)
        }
    }

    private var alpha1Value: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(labels.dfaAlpha1)
                .font(.caption2.weight(.medium))
                .foregroundStyle(AppTheme.textSecondary)
            Text(alpha1Label)
                .scaledFont(size: 40, weight: .bold)
                .monospacedDigit()
            if let caption = alpha1Caption {
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textTertiary)
                    .lineLimit(2)
            }
        }
    }

    /// Live α1 indicator: horizontal bar with a moving dot
    /// showing the current zone (Hard → Threshold → Easy, left to right).
    /// Educational element. Domain: 0.0 → 1.5 (`alpha1BarMax`), with the dot
    /// riding to the user's current value. The colour bands and the labels
    /// under them sit on the cuts the badge and caption use
    /// (`LiveDFAAnalyzer.Band.display(alpha1:)`, Rogers/Gronwald 2021):
    ///   Hard (0.0–0.50)        — above the second threshold
    ///   Threshold (0.50–0.75)  — between the thresholds
    ///   Easy (0.75–1.5)        — below the aerobic threshold, shading
    ///                             toward recovery as the value climbs
    /// Each label is centred under its band, so the dot always sits over the
    /// label the badge shows.
    @ViewBuilder
    var alpha1IndicatorBar: some View {
        GeometryReader { geo in
            alpha1BarLayers(width: geo.size.width)
        }
        .frame(height: 14)
        .overlay(alignment: .bottom) {
            GeometryReader { geo in
                alpha1BandLabels(width: geo.size.width)
            }
            .offset(y: 14)
        }
        .padding(.bottom, 14) // make room for the labels
    }

    /// Right edge of the bar on the α1 axis.
    static let alpha1BarMax = 1.5

    /// Where the Hard/Threshold and Threshold/Easy cuts fall along the bar (0–1).
    static let alpha1HardCut = CGFloat(HRVConstants.DFA.alpha1AnaerobicThreshold / alpha1BarMax)

    static let alpha1EasyCut = CGFloat(HRVConstants.DFA.alpha1AerobicThreshold / alpha1BarMax)

    /// "Hard / Threshold / Easy", each centred under its band.
    private func alpha1BandLabels(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            alpha1BandLabel(String(localized: "Hard", bundle: LanguageManager.appBundle), width: width * Self.alpha1HardCut)
            alpha1BandLabel(String(localized: "Threshold", bundle: LanguageManager.appBundle), width: width * (Self.alpha1EasyCut - Self.alpha1HardCut))
            alpha1BandLabel(String(localized: "Easy", bundle: LanguageManager.appBundle), width: width * (1 - Self.alpha1EasyCut))
        }
        .scaledFont(size: 9)
        .foregroundStyle(AppTheme.textTertiary)
    }

    private func alpha1BandLabel(_ text: String, width: CGFloat) -> some View {
        Text(text)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(width: max(0, width))
    }

    private func alpha1BarLayers(width total: CGFloat) -> some View {
        let value = recorder.dfa.currentAlpha1.map { min(Self.alpha1BarMax, max(0, $0)) }
        let dotX: CGFloat? = value.map { CGFloat($0 / Self.alpha1BarMax) * total }
        return ZStack(alignment: .leading) {
            alpha1BandGradient
            alpha1Dot(dotX: dotX, total: total)
        }
        .frame(maxWidth: .infinity)
    }

    /// Solid Hard and Threshold bands with hard edges at the band cuts; the
    /// Easy band shades from aerobic to recovery.
    private var alpha1BandGradient: some View {
        LinearGradient(
            stops: [
                .init(color: AppTheme.wongAttention.opacity(0.7), location: 0),
                .init(color: AppTheme.wongAttention.opacity(0.7), location: Self.alpha1HardCut),
                .init(color: AppTheme.wongCaution.opacity(0.7), location: Self.alpha1HardCut),
                .init(color: AppTheme.wongCaution.opacity(0.7), location: Self.alpha1EasyCut),
                .init(color: AppTheme.wongGood.opacity(0.7), location: Self.alpha1EasyCut),
                .init(color: AppTheme.wongOptimal.opacity(0.7), location: 1)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(height: 8)
        .clipShape(Capsule())
    }

    @ViewBuilder
    private func alpha1Dot(dotX: CGFloat?, total: CGFloat) -> some View {
        if let dotX {
            Circle()
                .fill(.white)
                .overlay(Circle().stroke(AppTheme.textPrimary.opacity(0.4), lineWidth: 1))
                .frame(width: 14, height: 14)
                .shadow(radius: 1, y: 1)
                .offset(x: max(0, min(total - 14, dotX - 7)), y: 0)
                .animation(.easeOut(duration: 0.5), value: dotX)
                .accessibilityLabel(Text(String(localized: "Current α1 \(alpha1Label)", bundle: LanguageManager.appBundle)))
        }
    }

    var alpha1Label: String {
        guard let alpha1 = recorder.dfa.currentAlpha1 else { return "—" }
        return String(format: "%.2f", locale: LanguageManager.appLocale, alpha1)
    }

    /// Strap-less workouts have no RR feed, so DFA stays at
    /// warmup-0% forever and the caption would read "warming up — 0 % of
    /// 2-min window" indefinitely, misleading users into thinking they just
    /// have to wait. Short-circuit when there is no strap source and explain the
    /// requirement directly. Pairs with LiveDFAAnalyzer nulling α1
    /// when the strap goes silent.
    ///
    /// Everything else routes by the analyzer's own status, so the caption can
    /// never silently say "warming up" after 10 min of a silent strap — the
    /// user (and the AI coach) can see WHY the number is not there.
    var alpha1Caption: String? {
        if recorder.lifecycle.activeHRSource != .strap {
            return String(localized: "Connect a chest strap to enable α1", bundle: LanguageManager.appBundle)
        }
        switch recorder.dfa.status {
        case .warmup(let fraction):
            let pct = Int(fraction * 100)
            return String(localized: "warming up — \(pct) % of 2-min window", bundle: LanguageManager.appBundle)
        case .stalled(let silent):
            return String(localized: "strap silent for \(Int(silent)) s", bundle: LanguageManager.appBundle)
        case .fitFailed:
            return String(localized: "fit failed — HR too flat for this window", bundle: LanguageManager.appBundle)
        case .tooManyArtifacts(let fraction):
            let pct = Int((fraction * 100).rounded())
            return String(localized: "signal too noisy — \(pct) % of beats corrected", bundle: LanguageManager.appBundle)
        case .ok:
            return alpha1BandCaption
        }
    }

    /// The live α1 on the same bands the post-summary uses
    /// (`LiveDFAAnalyzer.Band.display(alpha1:)`).
    private var displayedAlpha1Band: LiveDFAAnalyzer.Band {
        recorder.dfa.currentAlpha1.map { .display(alpha1: $0) } ?? .unknown
    }

    private var alpha1BandCaption: String? {
        switch displayedAlpha1Band {
        case .belowAeT: return String(localized: "below aerobic threshold", bundle: LanguageManager.appBundle)
        case .nearAeT: return String(localized: "near aerobic threshold", bundle: LanguageManager.appBundle)
        case .aboveVT2: return String(localized: "very hard intensity", bundle: LanguageManager.appBundle)
        case .unknown: return nil
        }
    }
}

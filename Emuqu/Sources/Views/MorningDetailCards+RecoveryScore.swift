// The hero recovery-score card: caption and explainer button, the score
// ring, the date and artifact-quality line, and the split-night section under it.

import Charts
import SwiftUI

extension MorningDetailCards {
    /// `vm.compositeRecoveryScore` is finite and within [0,100] or nil
    /// (`ScoreVerdict.shownValue`), so `Int(score)` / `.trim(score/100)` cannot
    /// trap. A non-finite stored score (a short quick reading, or one archived
    /// by an old build) is nil and the card says "Score unavailable".
    ///
    /// The card carries no `accessibilityIdentifier`, deliberately. An
    /// identifier on a CONTAINER propagates to every leaf inside it and
    /// overrides the identifiers those leaves set for themselves: with one
    /// here, the score ring and the explainer button both report as
    /// "morning.scoreCard" and neither can be addressed by a UI test.
    /// Identify the parts, never the wrapper.
    func recoveryScoreCard(breakdownMessage: String) -> some View {
        VStack(spacing: 8) {
            scoreCaption
            recoveryRing
            Text(breakdownMessage)
                .font(.subheadline)
                .foregroundColor(AppTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            dateAndQualitySubtitle
            splitNightSection
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .background(AppTheme.cardBackground)
        .cornerRadius(20)
    }

    /// Caption + first-score explainer ⓘ. The info button opens
    /// the existing "Understanding Your Score" Help article so a new user can
    /// learn what the number means.
    private var scoreCaption: some View {
        HStack(spacing: 6) {
            Text(String(localized: "EMUQU\u{2122}", bundle: LanguageManager.appBundle))
                .font(.caption.weight(.semibold))
                .foregroundColor(AppTheme.textTertiary)
                .tracking(2)
            Button { showingScoreExplainer = true } label: {
                Image(systemName: "info.circle")
                    .font(.caption)
                    .foregroundColor(AppTheme.textTertiary)
                    .padding(10)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(String(localized: "What does this score mean?", bundle: LanguageManager.appBundle)))
            .accessibilityIdentifier("morning.scoreExplainer")
        }
    }

    /// The score's ring, or "Score unavailable" when the score is not a
    /// finite number.
    @ViewBuilder
    private var recoveryRing: some View {
        if let score = vm.compositeRecoveryScore {
            scoreRing(score: score, color: AppTheme.recoveryColor(score))
        } else {
            ScoreRing(state: .error(message: String(localized: "Score unavailable", bundle: LanguageManager.appBundle)), size: .card)
                .padding(.vertical, 8)
                .accessibilityIdentifier("morning.scoreRing")
        }
    }

    /// The hero ring: a dimmed track, the progress arc, and the number itself.
    /// `score` is finite and within [0,100].
    private func scoreRing(score: Double, color: Color) -> some View {
        ZStack {
            Circle().stroke(color.opacity(0.2), lineWidth: 16)
            Circle()
                .trim(from: 0, to: CGFloat(score) / 100)
                .stroke(
                    AngularGradient(colors: [color.opacity(0.6), color], center: .center),
                    style: StrokeStyle(lineWidth: 16, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
            scoreRingLabel(score: score, color: color)
        }
        .frame(width: scoreRingSize, height: scoreRingSize)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Recovery score: \(Int(score.rounded())) out of 100, \(ScoreVerdict(score: score).localizedWord)", bundle: LanguageManager.appBundle))
        // The ring is one accessibility element by design — VoiceOver reads a
        // sentence, not "72" then "Good" — so the number is inside this
        // element's label and nowhere else in the tree. A UI test checking the
        // score rendered has to address the ring itself.
        .accessibilityIdentifier("morning.scoreRing")
    }

    /// The number and its word, always shown as final.
    private func scoreRingLabel(score: Double, color: Color) -> some View {
        VStack(spacing: 4) {
            Text("\(Int(score.rounded()))")
                // Dynamic Type via @ScaledMetric.
                .font(.system(size: heroScoreFontSize, weight: .bold))
                .foregroundColor(color)
            // The dashboard's verdict scale, so a score reads the same word
            // here and on the dashboard.
            Text(verbatim: ScoreVerdict(score: score).localizedWord)
                .font(.subheadline.weight(.medium))
                .foregroundColor(AppTheme.textSecondary)
        }
    }

    /// Reads `displaySession`, like the quality badge beside it, so a reload
    /// after re-analysis or a sleep refresh is honoured.
    private var dateAndQualitySubtitle: some View {
        let shown = vm.displaySession
        return HStack(spacing: 8) {
            Text((shown.endDate ?? shown.startDate).formatted(Date.FormatStyle(date: .long, time: .omitted).locale(LanguageManager.appLocale)))
                .font(.caption)
                .foregroundColor(AppTheme.textTertiary)
            Text(String(localized: "\u{00B7}", bundle: LanguageManager.appBundle))
                .foregroundColor(AppTheme.textTertiary)
            qualityBadge
        }
        .padding(.top, 2)
    }

    /// Artifact rate as a one-word verdict, on the same 5 / 10 / 20% bands
    /// the Artifacts popover explains.
    private var qualityBadge: some View {
        let quality = Self.artifactQuality(vm.displayResult.artifactPercentage)
        return HStack(spacing: 3) {
            Image(systemName: quality.icon)
                .font(.caption2)
            Text(quality.word)
                .font(.caption)
        }
        .foregroundColor(quality.color)
    }

    private static func artifactQuality(_ percent: Double) -> (word: String, icon: String, color: Color) {
        switch percent {
        case ..<5: (String(localized: "Excellent", bundle: LanguageManager.appBundle), "checkmark.seal.fill", AppTheme.sage)
        case ..<10: (String(localized: "Good", bundle: LanguageManager.appBundle), "checkmark.seal", AppTheme.sage)
        case ..<20: (String(localized: "Fair", bundle: LanguageManager.appBundle), "exclamationmark.triangle.fill", AppTheme.softGold)
        default: (String(localized: "Poor", bundle: LanguageManager.appBundle), "exclamationmark.triangle.fill", AppTheme.terracotta)
        }
    }
}

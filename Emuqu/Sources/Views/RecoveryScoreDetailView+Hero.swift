// The recovery-score detail screen's hero: the score ring, its verdict line and
// the "What this means" narrative under it.

import Charts
import SwiftUI

extension RecoveryScoreDetailView {
    var heroSection: some View {
        VStack(spacing: 12) {
            heroRing
            heroVerdictText
        }
        .frame(maxWidth: .infinity)
    }

    private var heroRing: some View {
        ScoreRing(state: heroRingState, size: .card)
            .frame(width: 140, height: 140)
    }

    /// The score, or "Score unavailable" when the stored score is not a
    /// finite number (`ScoreVerdict.shownScore`).
    private var heroRingState: ScoreRing.DisplayState {
        guard let score = ScoreVerdict.shownScore(compositeScore) else {
            return .error(message: String(localized: "Score unavailable", bundle: LanguageManager.appBundle))
        }
        return .default(score: score, verdict: verdict)
    }

    /// The verdict word is left out when there is no score to name.
    private var heroVerdictText: some View {
        VStack(spacing: 4) {
            if ScoreVerdict.shownScore(compositeScore) != nil {
                Text(verbatim: verdict.localizedWord)
                    .font(.system(size: dt22, weight: .semibold))
                    .foregroundStyle(verdict.textColor)
            }
            if let deltaText {
                Text(verbatim: deltaText)
                    .font(.system(size: dt14))
                    .foregroundStyle(AppTheme.textSecondary)
            }
        }
    }

    var whatThisMeansSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading(String(localized: "What this means", bundle: LanguageManager.appBundle))
            NarrativeCard(text: ScoreBreakdownCopy.message(for: breakdown, advice: adviceLoad), accent: verdict.color)
        }
    }
}

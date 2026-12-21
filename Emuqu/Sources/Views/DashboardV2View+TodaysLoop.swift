// The dashboard's Today's Loop card and its line of text.

import SwiftUI

extension DashboardV2View {
    @ViewBuilder
    var todaysLoopSection: some View {
        if ScoreAppearancePolicy.showsScore(baselineNights: baselineNights), let verdict {
            mainLoopCard(accent: verdict.color)
        } else if daysCollected > 0 && !ScoreAppearancePolicy.showsScore(baselineNights: baselineNights) {
            NarrativeCard(
                text: String(localized: "Day \(baselineNights) of 14. Keep recording — your baseline is forming.", bundle: LanguageManager.appBundle),
                accent: AppTheme.wongGood
            )
        }
    }

    /// When the loop card is carrying a readiness drift story, make it tappable
    /// into the "why readiness is here" panel — that's the breakdown of the
    /// day's signals (morning recovery, today's training, acute fatigue, time
    /// of day). On ordinary days the card is just the verdict's stock
    /// subverdict and stays static so we don't promise depth that isn't there.
    @ViewBuilder
    private func mainLoopCard(accent: Color) -> some View {
        if liveReadiness?.loopCardText != nil {
            Button {
                navTarget = .readiness
            } label: {
                loopCard(accent: accent)
            }
            .buttonStyle(.plain)
            .accessibilityHint(String(localized: "Opens the readiness breakdown", bundle: LanguageManager.appBundle))
        } else {
            loopCard(accent: accent)
        }
    }

    private func loopCard(accent: Color) -> some View {
        NarrativeCard(text: todaysLoopText(), accent: accent)
    }

    func todaysLoopText() -> String {
        // When today has a story to tell — a workout that pulled readiness
        // down, fatigue that's lifting it through the day — prefer that
        // sentence. The verdict ladder's stock subverdicts are written for
        // the morning physiology check; once readiness has drifted, the
        // body's narrative is no longer "what your night gave you."
        if let contextual = liveReadiness?.loopCardText { return contextual }
        guard let v = verdict else { return "" }
        return ScoreAppearancePolicy.subverdict(v, baselineNights: baselineNights, pushAllowed: hardDayAllowed)
    }
}

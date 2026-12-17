import SwiftUI

// The readiness strip on the dashboard, above the chips: the Training
// Readiness card's number, word and color in one line, fed the live
// readiness the Today's Loop line and the readiness breakdown read, so the
// three never disagree.

extension DashboardV2View {
    /// Shown under the Load chip's rule (Fitness tab shown, training load not
    /// paused), once the score shows, for today's night only, as on the
    /// morning report: a past night's readiness says nothing about today.
    @ViewBuilder
    var trainingReadinessSection: some View {
        if !settingsManager.settings.hideFitnessTab, !TrainingLoadVisibility.isPaused(settingsManager.settings),
           let strip = readinessStrip {
            Button {
                navTarget = .readiness
            } label: {
                strip
            }
            .buttonStyle(.plain)
            .accessibilityHint(String(localized: "Opens the readiness breakdown", bundle: LanguageManager.appBundle))
            .accessibilityIdentifier("dashboard.trainingReadiness")
        }
    }

    /// The live readiness, the value the breakdown it opens shows (the
    /// morning score while training metrics are not in yet); the readiness
    /// frozen with the night only when there is no live value at all. Nil
    /// before today's night has a score.
    private var readinessStrip: ReadinessStrip? {
        guard ScoreAppearancePolicy.showsScore(baselineNights: baselineNights), let session = latestOvernightComplete,
              Calendar.current.isDate(session.endDate ?? session.startDate, inSameDayAs: currentDate()),
              let score01 = session.recoveryScore ?? session.readinessScore else { return nil }
        let recovery = ScoreVerdict.clampedDisplayScore(score01 * 10)
        let context = session.trainingSnapshot ?? session.analysisResult?.trainingContext
        let live = liveReadiness
        let preferred: TrainingAdviceGate.Load? = live?.adviceLoad ?? TrainingAdviceGate.Load.preferring(live: nil, frozen: context)
        let load = preferred.holding(for: session.scoreBreakdown)
        let readiness = TrainingReadinessCard.readiness(
            recoveryScore: recovery, trainingContext: context, frozenReadiness: live.map { $0.score / 10 } ?? session.frozenReadiness
        )
        return ReadinessStrip(
            readiness: readiness,
            word: ReadinessScoring.displayReadinessLabel(for: readiness, recoveryScore: recovery, load: load),
            tint: AppTheme.readinessColor(label: ReadinessScoring.readinessLabel(for: readiness, recoveryScore: recovery, load: load))
        )
    }
}

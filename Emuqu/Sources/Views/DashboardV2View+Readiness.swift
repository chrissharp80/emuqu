import SwiftUI

// The Training Readiness card on the dashboard: the morning report's card,
// fed the live readiness the Today's Loop line and the readiness breakdown
// read, so the three never disagree.

extension DashboardV2View {
    /// Shown once the score shows, for today's night only, as on the morning
    /// report: a past night's readiness says nothing about today.
    @ViewBuilder
    var trainingReadinessSection: some View {
        if ScoreAppearancePolicy.showsScore(baselineNights: baselineNights), let session = latestOvernightComplete,
           Calendar.current.isDate(session.endDate ?? session.startDate, inSameDayAs: currentDate()), let card = trainingReadinessCard(for: session) {
            Button {
                navTarget = .readiness
            } label: {
                AnyView(card)
            }
            .buttonStyle(.plain)
            .accessibilityHint(String(localized: "Opens the readiness breakdown", bundle: LanguageManager.appBundle))
            .accessibilityIdentifier("dashboard.trainingReadiness")
        }
    }

    /// The live readiness, the value the breakdown it opens shows (the
    /// morning score while training metrics are not in yet); the readiness
    /// frozen with the night only when there is no live value at all. Nil
    /// before the night has a score.
    private func trainingReadinessCard(for session: HRVSession) -> TrainingReadinessCard? {
        guard let score01 = session.recoveryScore ?? session.readinessScore else { return nil }
        let context = session.trainingSnapshot ?? session.analysisResult?.trainingContext
        let live = liveReadiness
        let load: TrainingAdviceGate.Load? = live?.adviceLoad ?? TrainingAdviceGate.Load.preferring(live: nil, frozen: context)
        return TrainingReadinessCard(
            recoveryScore: ScoreVerdict.clampedDisplayScore(score01 * 10),
            trainingContext: context,
            adviceLoad: load.holding(for: session.scoreBreakdown),
            frozenReadiness: live.map { $0.score / 10 } ?? session.frozenReadiness
        )
    }
}

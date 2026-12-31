import Charts
import SwiftUI

/// Every card on the morning results screen: the hero score ring, the metric
/// cards, the sleep and training cards, the split-night section, and the
/// technical-details block.
///
/// Wide initialiser: these cards genuinely read the whole morning result. A
/// narrower interface would mean either passing the view itself — which
/// reduces nothing — or a facade that hides the coupling without removing it.
///
/// Deliberately NOT a `View`: it returns view trees into the host view's
/// body, so SwiftUI view identity, animation and `@State` stay the host's.
/// The snapshot suite pins that.
@MainActor
struct MorningDetailCards {
    let vm: MorningResultsViewModel
    let settingsManager: SettingsManager
    /// The session, kept on the heap: held inline it is several kilobytes,
    /// copied into every Debug frame that builds one of these
    /// (`ViewSizeTests`).
    let sessionBox: HeapValue<HRVSession>
    var session: HRVSession { sessionBox.value }
    let result: HRVAnalysisResult
    let recentSessions: [HRVSession]
    let linkedSegments: [LinkedSegmentInfo]?
    let onUnlinkSegment: ((UUID) async -> Bool)?
    let onToggleTag: (ReadingTag) -> Void

    // Dynamic Type sizes resolve in the view (`@ScaledMetric` cannot live in an
    // extension) and arrive here already scaled.
    let scoreRingSize: CGFloat
    let heroScoreFontSize: CGFloat
    let metricValueFontSize: CGFloat

    /// `vm` arrives as a plain value, so `$vm.notes` is not available here —
    /// the notes binding is threaded in explicitly by the view that owns it.
    @Binding var notes: String

    @Binding var showingScoreExplainer: Bool
    @Binding var showingUnlinkConfirmation: Bool
    @Binding var pendingUnlinkSegmentId: UUID?
    @Binding var removedSegmentIds: Set<UUID>
}

extension MorningDetailCards {
    /// `trainingContext` always comes from the raw morning ATL/CTL (no EWMA
    /// step) — the frozen morning state, before any intra-day recovery.
    ///
    /// `frozenReadiness` makes the report show the SAME number
    /// that was computed at session acceptance, regardless of when the user
    /// opens the report (morning vs evening, ATL has decayed, etc.). Without
    /// it the card recomputes live and the displayed readiness can drift away
    /// from the frozen composite recovery score it sits beside, putting two
    /// mismatched numbers side by side. Falls back to a live
    /// recompute when frozenReadiness is nil (sessions archived without one).
    ///
    /// Reads from `displaySession` (not `session`) so the re-analyze +
    /// sleep-refresh archive observer's reload is honoured — same routing as
    /// `compositeRecoveryScore`.
    ///
    /// The advice load is the one `vm.adviceAssessment` reads for the recovery
    /// card above it (live for today, the frozen context when the live cache is
    /// cold), so the two cards cannot contradict each other.
    /// Not shown when the recovery score is not a finite number.
    @ViewBuilder
    var trainingReadinessCard: some View {
        if let recoveryScore = vm.compositeRecoveryScore {
            trainingReadinessCard(recoveryScore: recoveryScore)
        }
    }

    private func trainingReadinessCard(recoveryScore: Double) -> some View {
        let context = vm.displaySession.trainingSnapshot ?? vm.displayResult.trainingContext
        return TrainingReadinessCard(
            recoveryScore: recoveryScore,
            adviceLoad: TrainingAdviceGate.Load.preferring(live: vm.adviceLiveLoad, frozen: context).holding(for: vm.displaySession.scoreBreakdown),
            frozenReadiness: vm.displaySession.frozenReadiness
        )
    }

    // recoveryBreakdown() is on MorningResultsViewModel.
    func scoreBreakdownSection(breakdown: RecoveryScoreCalculator.ScoreBreakdown) -> some View {
        ScoreBreakdownCard(breakdown: breakdown)
    }

    /// Tags and notes live in `TagsAndNotesCard`.
    var tagsAndNotesSection: some View {
        TagsAndNotesCard(
            notes: $notes,
            selectedTags: vm.selectedTags,
            customTags: settingsManager.settings.customTags,
            onToggleTag: { onToggleTag($0) }
        ).body
    }

    func trainingLoadCard(_ training: TrainingContext) -> some View {
        TrainingLoadCard(training: training)
    }
}

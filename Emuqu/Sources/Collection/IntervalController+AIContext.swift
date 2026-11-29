import Foundation

extension IntervalController {
    /// Snapshot the IntervalController's current state for the AI broker
    /// each tick. Returns nil when no plan is bound or the plan has
    /// finished (so the AI doesn't see a stale step from a prior plan).
    /// `nextStepLabel` peeks one ahead so the assistant can answer "what's
    /// after this?" without needing the whole plan.
    func liveProgressSnapshot() -> AssistantContext.LiveWorkoutSnapshot.IntervalProgressSnapshot? {
        guard let step = currentStep, !isFinished else { return nil }
        let stepLabel = step.intervalAILabel
        // The next step's label, or nil after the last step.
        let nextLabel: String? = peekNextStep()?.intervalAILabel
        let remaining: Int? = step.durationSec.map { max(0, $0 - stepElapsedSec) }
        var snapshot = AssistantContext.LiveWorkoutSnapshot.IntervalProgressSnapshot(
            currentStepNumber: stepNumber,
            totalSteps: totalSteps,
            currentStepLabel: stepLabel,
            stepElapsedSec: stepElapsedSec,
            stepRemainingSec: remaining,
            nextStepLabel: nextLabel,
            isFinished: isFinished
        )
        describeDistance(of: step, into: &snapshot)
        Self.describeTarget(step.target, into: &snapshot)
        return snapshot
    }

    /// A distance step's plan, the metres covered and the metres left.
    private func describeDistance(of step: IntervalStep, into snapshot: inout AssistantContext.LiveWorkoutSnapshot.IntervalProgressSnapshot) {
        guard let planned = step.distanceMeters, step.durationSec == nil else { return }
        snapshot.stepDistanceMeters = planned
        snapshot.stepCoveredMeters = stepCoveredMeters
        snapshot.stepRemainingMeters = max(0, planned - stepCoveredMeters)
    }

    private static func describeTarget(_ target: IntervalStep.Target, into snapshot: inout AssistantContext.LiveWorkoutSnapshot.IntervalProgressSnapshot) {
        switch target {
        case .zone(let zone):
            snapshot.targetKind = "zone"
            snapshot.targetZone = zone
        case .hrRange(let low, let high):
            snapshot.targetKind = "hr_range"
            snapshot.targetLowBPM = low
            snapshot.targetHighBPM = high
        case .paceSecPerKm(let pace):
            snapshot.targetKind = "pace"
            snapshot.targetPaceSecPerKm = pace
        case .effort(let cue):
            snapshot.targetKind = "effort"
            snapshot.targetEffort = cue.rawValue
        }
    }
}

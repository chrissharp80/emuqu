import Foundation
import Observation

/// Published morning-processing and device-refinement coordination state.
///
/// Separate from `RRCollector` so the morning/results screens that track
/// analysis progress (and the dashboard's sleep-data refresh signal) don't
/// re-render on unrelated BLE / archive / streaming updates.
///
/// Writers: the morning-processing and acceptance extensions push here.
/// Readers: `RecordView` and its panels, `MorningResultsView` and its
/// detail cards.
/// The collector keeps back-compat get/set forwarding so existing extension
/// code migrates incrementally.
@MainActor
@Observable
final class MorningCoordination {
    /// Progress of the morning overnight processing pipeline, or nil when idle.
    var morningStatus: RRCollector.MorningProcessingStatus?

    /// How long the finished status stays on screen before it clears: a
    /// display choice, not a data dependency.
    static let completeStatusHoldSeconds: TimeInterval = 1

    /// Bumped on every `showCompleteBriefly`, so a clear scheduled for an
    /// earlier night never clears a later status.
    @ObservationIgnored private var completeStatusGeneration = 0

    /// Show the finished status, and clear it after
    /// `completeStatusHoldSeconds` unless another status replaced it
    /// meanwhile. Returns at once: the caller does not wait on the display.
    /// The clear is model-side, not a view's, because views gate on
    /// `morningStatus == nil` whether or not one is on screen.
    func showCompleteBriefly(_ complete: RRCollector.MorningProcessingStatus) {
        morningStatus = complete
        completeStatusGeneration += 1
        let generation = completeStatusGeneration
        Task { [weak self] in
            guard await pauseUnlessCancelled(seconds: Self.completeStatusHoldSeconds) else { return }
            self?.clearCompleteStatus(generation: generation, complete: complete)
        }
    }

    private func clearCompleteStatus(generation: Int, complete: RRCollector.MorningProcessingStatus) {
        guard completeStatusGeneration == generation, morningStatus == complete else { return }
        morningStatus = nil
    }

    /// A just-recovered interrupted workout awaiting the user's review/trim,
    /// or nil when there's nothing to review. Set after a crash recovery so
    /// the user can confirm the duration (and trim off any tail the strap
    /// recorded after the workout) before keeping it — instead of a silent
    /// archive of a possibly-wrong-length session.
    var recoveredWorkoutReview: RecoveredWorkoutReview?

    struct RecoveredWorkoutReview: Equatable {
        let sessionId: UUID
        let sport: String
        let durationSec: Double
        let distanceMeters: Double
        let avgHR: Int
    }

    /// Incremented when new sleep data arrives from HealthKit (Apple Watch
    /// sync). Views observe to re-fetch sleep and update composite scores.
    var sleepDataVersion: Int = 0

    /// Incremented when new recovery-vitals samples arrive from HealthKit
    /// (respiratory rate, SpO2, wrist temperature, resting HR). The Apple
    /// Watch writes these MINUTES to HOURS after sleep ends — the snapshot
    /// captured at session-acceptance time is frequently incomplete as a
    /// result. The detail screens observe this to re-fetch the vitals they
    /// show; the stored snapshots are filled by `VitalsBackfillCoordinator`.
    var vitalsDataVersion: Int = 0
}

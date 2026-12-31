// Getting back data a session left behind: the strap's unrecovered recording,
// an interrupted workout's recovery and review cards, and the continue-recovery
// card.

import SwiftUI

extension RecordView {
    /// Recoverable data — shown whenever the strap holds data the app is missing, regardless of session type selection.
    /// This must be visible immediately after connecting so the user can recover crashed/orphaned sessions.
    /// Triggers on EITHER: a recording the app never downloaded (`hasUnrecoveredData`) OR one still running that
    /// no session owns (Recover stops it first). A recording already downloaded is the strap's backup, not missing data.
    @ViewBuilder
    var recoverableDataSection: some View {
        if deviceStatus.isDeviceConnected, collector.offersStrapRecovery, !fetchFailed, !sessionState.needsAcceptance, !deviceStatus.isStreaming, !sessionState.isCollecting, deviceStatus.fetchProgress == nil, morningCoordination.morningStatus == nil {
            RecoverableDataCard(
                deviceName: deviceStatus.connectedDeviceType?.displayName ?? String(localized: "Device", bundle: LanguageManager.appBundle),
                onRecover: panels.recoverStoredData,
                onDiscard: deleteStrapCopy,
                isDeleting: isDeletingStrapCopy
            )
        }
    }

    /// The interrupted-workout cards, outside `activeSessionSection`: they
    /// need neither a connected strap (the recovery card is what tells the
    /// user to connect it) nor a session type. Hidden only while a quick
    /// reading streams or the morning card runs, like the rest.
    @ViewBuilder
    var workoutRecoverySection: some View {
        if morningCoordination.morningStatus == nil,
           !deviceStatus.isStreaming || streamingLifecycle.isOvernightStreaming || streamingLifecycle.isPaused {
            strapRecoverySection
            recoveredWorkoutReviewSection
        }
    }

    /// Interrupted-workout recovery from
    /// the strap. Shows whenever a workout was
    /// recording when the app died (persisted state,
    /// not yet archived). Pulls the H10's complete
    /// on-device recording — no Lost Sessions
    /// disk-browsing, targeted at exactly this session.
    /// The manual "recover from strap" card hides once a
    /// recovery is pending review — otherwise both show and
    /// the user can trigger a second (junk) recovery.
    @ViewBuilder
    var strapRecoverySection: some View {
        if let workoutId = interruptedWorkoutId,
           morningCoordination.recoveredWorkoutReview == nil {
            workoutStrapRecoveryCard(sessionId: workoutId)
        }
    }

    /// Review/trim a just-recovered workout
    /// before keeping it. A crash can leave the strap
    /// recording long after you finish; this lets you
    /// drag the end back instead of a silent garbage save.
    @ViewBuilder
    var recoveredWorkoutReviewSection: some View {
        if let review = morningCoordination.recoveredWorkoutReview {
            RecoveredWorkoutReviewCard(
                review: review,
                failureMessage: recoveredWorkoutFailure,
                onSave: { keepRecoveredWorkout(review, endSec: $0) },
                onDiscard: { discardRecoveredWorkout(review) }
            )
        }
    }

    /// Continue Recovery card — positioned right before the recording
    /// section so both resume affordances are in the same visual area.
    @ViewBuilder
    var continueRecoverySection: some View {
        if (selectedSessionType == .overnight || selectedSessionType == .nap)
            && !streamingLifecycle.isOvernightStreaming && !streamingLifecycle.isPaused,
            let recentSession = sessionState.recentPausedSession {
            panels.continueRecoveryCard(session: recentSession)
        }
    }

    /// A Save that stored nothing keeps the card up (`retrimRecoveredWorkout`)
    /// and the card says so, rather than the tap appearing to do nothing.
    func keepRecoveredWorkout(_ review: MorningCoordination.RecoveredWorkoutReview, endSec: Double) {
        interruptedWorkoutId = nil
        recoveredWorkoutFailure = nil
        Task {
            let closed = await collector.recovery.retrimRecoveredWorkout(sessionId: review.sessionId, endSec: endSec)
            if !closed {
                recoveredWorkoutFailure = String(localized: "Couldn't save the trimmed workout. Try again.", bundle: LanguageManager.appBundle)
            }
        }
    }

    /// The same for a Discard whose delete failed.
    func discardRecoveredWorkout(_ review: MorningCoordination.RecoveredWorkoutReview) {
        interruptedWorkoutId = nil
        recoveredWorkoutFailure = nil
        if !collector.recovery.discardRecoveredWorkout(sessionId: review.sessionId) {
            recoveredWorkoutFailure = String(localized: "Couldn't delete this workout. Try again.", bundle: LanguageManager.appBundle)
        }
    }
}

// The workout summary, pushed on the Fitness stack: the just-finished or
// tapped workout, its save retry, dismissal, delete, and the late
// heart-rate-recovery refresh.

import Charts
import CoreLocation
import MapKit
import SwiftUI

extension FitnessTabView {
    /// The inline `WorkoutPreflightView` in `defaultStateBody`
    /// owns its picker state via the `WorkoutPlanModel @Observable`
    /// singleton on the tab root, which survives parent re-renders
    /// — picker state held in the inline view itself is lost on
    /// re-render.
    /// ONE destination, not two: the just-completed and tapped workouts both
    /// show the same FitnessPostSummaryView, so a single item is derived from
    /// the two states and `isJustCompleted` keeps their behavior apart. The
    /// two @State vars stay separate because the recorder/HRR-swap flow
    /// drives `lastCompletedSession`. Going back pops it through the same
    /// binding as Done.
    func withWorkoutSummarySheet(_ content: some View) -> some View {
        content
            .navigationDestination(isPresented: workoutSummaryShown) {
                if let item = workoutSummaryBinding.wrappedValue { workoutSummarySheet(item) }
            }
    }

    private var workoutSummaryShown: Binding<Bool> {
        Binding(
            get: { workoutSummaryBinding.wrappedValue != nil },
            set: { if !$0 { workoutSummaryBinding.wrappedValue = nil } }
        )
    }

    private var workoutSummaryBinding: Binding<WorkoutSummaryItem?> {
        Binding<WorkoutSummaryItem?>(
        get: {
            if let s = lastCompletedSession { return WorkoutSummaryItem(session: s, isJustCompleted: true) }
            if let s = selectedHistorySession { return WorkoutSummaryItem(session: s, isJustCompleted: false) }
            return nil
        },
        set: { newValue in
            guard newValue == nil else { return }
            // Going back lands here, not in `dismissSummary`, so
            // it must acknowledge the finished recorder too; otherwise the
            // lifecycle stays `.finished` and the next Start is refused.
            let wasJustCompleted = lastCompletedSession != nil
            lastCompletedSession = nil
            selectedHistorySession = nil
            if wasJustCompleted { recorderBox.recorder?.acknowledgeFinished() }
        }
        )
    }

    /// The delete is made from the summary, so its failure alert is
    /// presented from the summary too.
    private func workoutSummarySheet(_ item: WorkoutSummaryItem) -> some View {
        FitnessPostSummaryView(
            session: item.session,
            onDone: { dismissSummary(item) },
            onDelete: { deleteFromSummary(item) },
            saveRetry: saveRetry(for: item)
        )
        .alert(String(localized: "Couldn't delete this reading. Try again.", bundle: LanguageManager.appBundle), isPresented: $workoutDeleteFailed) {
            Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) { workoutDeleteFailed = false }
        }
    }

    /// A just-finished workout's summary watches the recorder for a failed
    /// save and offers the retry, and for an accidental start left unsaved
    /// and offers to save it.
    private func saveRetry(for item: WorkoutSummaryItem) -> FitnessPostSummaryView.SaveRetry? {
        guard item.isJustCompleted, let recorder = recorderBox.recorder else { return nil }
        return FitnessPostSummaryView.SaveRetry(
            lifecycle: recorder.lifecycle,
            retry: { recorder.session.retryUnsavedWorkouts() },
            save: { recorder.session.saveNotArchived() }
        )
    }

    private func dismissSummary(_ item: WorkoutSummaryItem) {
        lastCompletedSession = nil
        selectedHistorySession = nil
        if item.isJustCompleted { recorderBox.recorder?.acknowledgeFinished() }
    }

    private func deleteFromSummary(_ item: WorkoutSummaryItem) {
        Task {
            guard await deleteWorkout(item.session.id) else {
                workoutDeleteFailed = true
                return
            }
            if item.isJustCompleted { recorderBox.recorder?.acknowledgeFinished(of: item.session.id) }
        }
    }

    func captureFinishedSession(phase: WorkoutRecorder.Phase?) {
        if phase == .finished, let session = recorderBox.recorder?.lifecycle.finishedSession {
            lastCompletedSession = session
        }
    }

    /// Propagate the recorder's `finishedSession` updates to the open
    /// summary. WITHOUT this, the HRR capture task's re-archive
    /// (populating `hrrSamples` ~60-120 s after stop) would land in the
    /// archive but the summary — which holds the stop-time snapshot —
    /// would keep showing "capturing…" forever. Keyed on the hrrSamples
    /// count (HRVSession isn't Equatable) so the closure fires exactly
    /// when the HRR detached task writes the samples back, and we push
    /// the refreshed session into the summary's bound state.
    func refreshOpenSummaryWithHRR() {
        guard let newSession = recorderBox.recorder?.lifecycle.finishedSession,
              let currentId = lastCompletedSession?.id,
              newSession.id == currentId
        else { return }
        lastCompletedSession = newSession
    }
}

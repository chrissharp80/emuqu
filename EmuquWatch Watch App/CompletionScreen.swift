// The page that replaces the Watch's tree when a workout ends: saved or not,
// and Save & Done.

import SwiftUI
import WatchKit

/// Shown after the iPhone flips isRecording true → false. Full-bleed
/// "Save & Done" so the user can close the loop without reaching for
/// the phone — confirms dismissal of the iPhone's post-workout sheet
/// too, so returning to the phone doesn't land on a lingering summary.
struct CompletionScreen: View {
    var sessionManager: WatchSessionManager

    var body: some View {
        VStack(spacing: 10) {
            savedHeader
            saveAndDoneButton

            Text(sessionManager.statusLine)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(8)
    }

    /// Says the workout stopped, not that it was saved: the iPhone sends the
    /// stop before it finalizes and archives the workout, so at this moment
    /// the Watch cannot know the save succeeded. When the iPhone then reports
    /// it left the workout unsaved as an accidental start
    /// (`WatchSessionManager.workoutNotSaved`), it says so instead.
    private var savedHeader: some View {
        let notSaved = sessionManager.workoutNotSaved
        return VStack(spacing: 10) {
            Image(systemName: notSaved ? "exclamationmark.triangle.fill" : "stop.circle.fill")
                .watchScaledFont(size: 36, relativeTo: .title)
                .foregroundStyle(notSaved ? .orange : .green)

            Text(notSaved ? String(localized: "Workout not saved") : String(localized: "Workout stopped"))
                .font(.headline)

            Text(notSaved ? Self.notSavedExplainer : String(localized: "Tap Save & Done to dismiss the summary on both devices."))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private static var notSavedExplainer: String {
        String(localized: "Under a minute with no heart rate or movement, so it was not saved. To keep it, tap Save on your iPhone.")
    }

    private var saveAndDoneButton: some View {
        Button {
            sessionManager.requestAcknowledgeFinished()
            WKInterfaceDevice.current().play(.success)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                Text(sessionManager.workoutNotSaved ? String(localized: "Done") : String(localized: "Save & Done"))
                    .font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(.green)
    }
}

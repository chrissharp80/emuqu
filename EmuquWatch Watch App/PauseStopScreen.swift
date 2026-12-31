// The Watch's Pause or Resume and End controls, on a page of their own.

import SwiftUI
import WatchKit

/// Dedicated page so End can't be fat-fingered from the metrics screen,
/// and so Pause/Resume sits right next to it rather than competing with
/// a dense numerical grid.
struct PauseStopScreen: View {
    var sessionManager: WatchSessionManager
    /// Ends the Watch's own session on End when the iPhone is unreachable.
    let workoutManager: WatchWorkoutManager

    /// The page is always present (see `WatchLiveView.TabPage`); with no
    /// workout recording its buttons are disabled, so they cannot send a
    /// pause or an End — which, queued while the iPhone is out of reach,
    /// would hold back every later queued tap.
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            controls.disabled(!sessionManager.isRecording)
            Text(sessionManager.statusLine)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(3)
        }
        .padding(6)
    }

    @ViewBuilder
    private var controls: some View {
        if sessionManager.isPaused { resumeButton } else { pauseButton }
        Divider().padding(.vertical, 2)
        endButton
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: sessionManager.isPaused ? "pause.circle.fill" : "play.circle.fill")
                .foregroundStyle(sessionManager.isPaused ? .yellow : .green)
            Text(headerTitle)
                .font(.headline)
        }
    }

    private var headerTitle: String {
        guard sessionManager.isRecording else { return String(localized: "Waiting for workout") }
        guard sessionManager.isPaused else { return String(localized: "Recording") }
        return sessionManager.autoPaused ? String(localized: "Auto-paused") : String(localized: "Paused")
    }

    private var resumeButton: some View {
        Button {
            sessionManager.requestResumeWorkout()
            WKInterfaceDevice.current().play(.start)
        } label: {
            Self.buttonLabel(icon: "play.fill", title: String(localized: "Resume"))
        }
        .buttonStyle(.borderedProminent)
        .tint(.green)
    }

    private var pauseButton: some View {
        Button {
            sessionManager.requestPauseWorkout()
            WKInterfaceDevice.current().play(.click)
        } label: {
            Self.buttonLabel(icon: "pause.fill", title: String(localized: "Pause"))
        }
        .buttonStyle(.borderedProminent)
        .tint(.yellow)
    }

    private var endButton: some View {
        Button(role: .destructive) {
            let phoneReachable = sessionManager.isReachable
            sessionManager.requestStopWorkout()
            workoutManager.noteWristStop(phoneReachable: phoneReachable)
            WKInterfaceDevice.current().play(.stop)
        } label: {
            Self.buttonLabel(icon: "stop.fill", title: String(localized: "End"))
        }
        .buttonStyle(.borderedProminent)
        .tint(.red)
    }

    private static func buttonLabel(icon: String, title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(title)
                .font(.caption.weight(.semibold))
        }
        .frame(maxWidth: .infinity)
    }
}

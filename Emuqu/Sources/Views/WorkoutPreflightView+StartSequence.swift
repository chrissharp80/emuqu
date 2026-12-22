// The pre-flight Start button and the strap-aware start sequence it fires: what a start of
// the picked sport builds ahead of the tap, the button's label and colour, and the HR source and reconnect.

import CoreLocation
import MapKit
import SwiftUI

extension WorkoutPreflightView {
    func prepareStart(for sport: Sport) {
        dependencies.app.keyboardPerfSignpost.interval("workout.prepareStart") {
            recorder.prepareStart(for: sport)
        }
    }

    var startButton: some View {
        let phase = recorder.lifecycle.phase
        let canTap = plan.canStart(recorderPhase: phase)
        return Button {
            // Start of the one start-latency number: tap → recording screen
            // on screen (`WorkoutStartLatencyTracker`).
            dependencies.app.keyboardPerfSignpost.event("workout.start.tap")
            dependencies.collection.workoutStartLatencyTracker.recordTap()
            Task { await runStartSequence() }
        } label: {
            startButtonLabel(canTap: canTap)
        }
        .buttonStyle(.plain)
        .disabled(!canTap)
        .accessibilityIdentifier("fitness.start")
    }

    private func startButtonLabel(canTap: Bool) -> some View {
        HStack {
            Image(systemName: "play.fill")
            Text(startCTALabel)
                .fontWeight(.semibold)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 60) // 60pt full-width
        // Sport-color background: every sport has one (`Sport.themeColor`).
        // Disabled state stays neutral.
        .background(canTap ? plan.selectedSport.themeColor : Color.gray.opacity(0.4))
        .foregroundStyle(canTap ? startLabelColor : .white)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
    }

    /// White where it clears WCAG 2.2 AA 4.5:1 on the sport colour, black on
    /// a fill too light for it (walk's sage, treadmill's primaryLight): the
    /// rule `ZenButtonStyle` applies.
    private var startLabelColor: Color {
        ZenButtonStyle.whiteClearsContrast(on: plan.selectedSport.themeColor.resolve(in: environment)) ? .white : .black
    }

    /// "Start <sport>", except treadmill and row, which have their own
    /// whole-phrase keys.
    private var startCTALabel: String {
        let b = LanguageManager.appBundle
        switch plan.selectedSport {
        case .treadmill: return String(localized: "Start Treadmill", bundle: b)
        case .row: return String(localized: "Start Row", bundle: b)
        case .walk, .hike, .run, .trailRun, .bike, .indoorBike, .airBike, .crossFit:
            return String(localized: "Start \(plan.selectedSport.localizedName)", bundle: b)
        }
    }

    /// Strap-aware start: kicks a Polar reconnect in the background if the
    /// user has a paired strap that is disconnected, then calls the supplied
    /// start callback at once with the resolved source (`.strap` stays
    /// `.strap`; the recorder waits for the link, nothing falls back).
    ///
    /// The guard is `recorder.phase`: the start runs synchronously and flips
    /// the phase to `.recording`, so a second tap — or a tap while a workout
    /// is already mid-flight — exits silently; we never throw
    /// `alreadyRecording` to the user from a mis-timed tap. Once the workout
    /// is recording, it takes its effort tags and the picks are cleared.
    private func runStartSequence() async {
        guard plan.canStart(recorderPhase: recorder.lifecycle.phase) else { return }
        let source = resolveSourceAndReconnect()
        // Hand off to the recorder via the callback the tab provided.
        // The tab handles the routing to FitnessRecordingView.
        onStart(
            plan.selectedSport,
            plan.selectedTargetZone,
            source,
            plan.selectedPlan,
            plan.selectedThresholds,
            plan.selectedRoute
        )
        if recorder.lifecycle.phase == .recording { plan.handOffPicks(to: recorder) }
    }

    /// No connect-poll. Apple Fitness
    /// / Strava / Garmin Connect all start the timer the instant the user taps;
    /// the sensor connects in the background and HR appears when it appears.
    /// A flow that blocks the start button for up to 4.6 seconds
    /// (`Connecting H10…` poll + 600 ms fallback wait) reads to the user as
    /// the app being broken.
    ///
    /// Kick off the reconnect attempt fire-and-forget (no wait), and hand
    /// the source through to the recorder as-is. The recorder tolerates a
    /// disconnected-but-paired strap (see `WorkoutRecorder.start`); it
    /// schedules `startStreaming` once the connection lands rather than
    /// throwing. HR/RR start flowing when the strap is ready — usually within
    /// 1–2 seconds — and the workout timer never pauses for it.
    private func resolveSourceAndReconnect() -> WorkoutRecorder.HRSource {
        let polar = collector.polarManager
        let source = plan.resolvedSource(
            strapConnected: polar.connectionState == .connected,
            hasKnownStrap: !polar.knownDevices.isEmpty
        )
        if source == .strap, polar.connectionState != .connected, !polar.knownDevices.isEmpty {
            polar.sensorActions.reconnectLastStrap()
        }
        return source
    }
}

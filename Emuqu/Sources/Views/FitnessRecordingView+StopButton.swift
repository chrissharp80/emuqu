// Hold To End: the stop button's look and accessibility, the hold gesture,
// its timer and haptics, and the Saving state while the workout finalizes.

import CoreLocation
import MapKit
import SwiftUI

extension FitnessRecordingView {
    /// Are we mid-finalize? Drives the button's "Saving…" state so a
    /// user who already pressed Hold To End doesn't think nothing
    /// happened. The recorder transitions phase → .finalizing the
    /// moment stop() is called; the button no-ops further holds
    /// while in this state.
    var isFinalizing: Bool {
        switch recorder.lifecycle.phase {
        case .recording, .idle, .failed: return false
        case .finalizing, .finished: return true
        }
    }

    /// Hold-to-end: the progress bar IS the confirmation. Fills over 1.2 s of
    /// continuous press; release early cancels. No system dialog to scan for on
    /// a sun-washed screen.
    ///
    /// When phase is .finalizing the gesture no-ops (the
    /// recorder's `case .recording = phase else { return }` guard eats the
    /// second tap silently, which reads as a broken button). The button morphs to a "Saving…" affordance so the held
    /// tap is visibly acknowledged and held gestures are ignored.
    var stopButton: some View {
        withHoldGesture(stopButtonSurface)
    }

    private var stopButtonSurface: some View {
        GeometryReader { geo in
            stopButtonLayers(width: geo.size.width)
        }
        .frame(height: 52)
        .contentShape(Rectangle())
    }

    /// The press is tracked with `@GestureState`, which SwiftUI resets when
    /// the gesture ends OR is cancelled (a system interruption mid-press), so
    /// every way a press stops cancels the hold; leaving the screen cancels it
    /// too. A press while finalizing reaches `startHolding`, which answers it
    /// with a warning haptic once per press.
    private func withHoldGesture(_ content: some View) -> some View {
        withStopAccessibility(content
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($stopPressActive) { _, active, _ in active = true }
            )
            .onChange(of: stopPressActive) { _, pressing in
                if pressing { startHolding() } else { cancelHolding() }
            }
            .onDisappear { cancelHolding() }
        )
    }

    private func withStopAccessibility(_ content: some View) -> some View {
        content
            .accessibilityLabel(isFinalizing
                ? String(localized: "Saving workout", bundle: LanguageManager.appBundle)
                : String(localized: "End workout", bundle: LanguageManager.appBundle))
            .accessibilityHint(isFinalizing
                ? String(localized: "Saving in progress, please wait", bundle: LanguageManager.appBundle)
                : String(localized: "Press and hold for \(formatHoldDuration(holdDurationSec)) to end the session", bundle: LanguageManager.appBundle))
            .accessibilityAction(named: String(localized: "End workout now", bundle: LanguageManager.appBundle)) {
                guard !isFinalizing else { return }
                onStop()
            }
    }

    private func stopButtonLayers(width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            stopButtonTrack
            stopButtonFill(width: width)
            stopButtonLabel
        }
        .frame(height: 52)
        .shadow(color: AppTheme.fitnessAccent.opacity(0.3), radius: 8, y: 3)
    }

    private var stopButtonTrack: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(isFinalizing
                ? AppTheme.fitnessAccent.opacity(0.45)
                : AppTheme.fitnessAccent.opacity(0.85))
    }

    /// The fill layer grows to the right under the user's finger.
    @ViewBuilder
    private func stopButtonFill(width: CGFloat) -> some View {
        // Fill layer grows to the right under the user's finger.
        if !isFinalizing {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.red, Color.red.opacity(0.85)],
                        startPoint: .leading, endPoint: .trailing
                    )
                )
                .frame(width: max(0, width * holdProgress))
        }
    }

    @ViewBuilder
    private var stopButtonLabel: some View {
        HStack(spacing: 8) {
            if isFinalizing {
                savingLabel
            } else {
                holdToEndLabel
            }
        }
        .frame(maxWidth: .infinity)
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private var savingLabel: some View {
        ProgressView()
            .progressViewStyle(.circular)
            .tint(.white)
            .scaleEffect(0.8)
        Text(String(localized: "Saving workout…", bundle: LanguageManager.appBundle))
            .fontWeight(.semibold)
    }

    /// A bare "Hold to End Workout" gives no hint at the
    /// duration the user has to wait for. Shows the cap explicitly
    /// ("Hold 1.2s to end") so the mechanic and timing are obvious before the
    /// first press; switches to a visible countdown once the press starts.
    @ViewBuilder
    private var holdToEndLabel: some View {
        // Each value is bound before use. As one expression — a ternary
        // between two `String(localized:)` calls, one of them interpolating
        // literal arithmetic — this getter cost 171 ms to type-check. The
        // countdown is the remaining time to a tenth of a second, in the same
        // format as the idle label, since the hold is shorter than two seconds.
        let tenthsLeft: Double = ((1 - holdProgress) * holdDurationSec * 10).rounded(.up)
        let remaining: Double = max(0.1, tenthsLeft / 10)
        let counting = String(localized: "Hold to end… \(formatHoldDuration(remaining))", bundle: LanguageManager.appBundle)
        let idle = String(localized: "Hold \(formatHoldDuration(holdDurationSec)) to end workout", bundle: LanguageManager.appBundle)
        Image(systemName: "stop.fill")
        Text(isHolding ? counting : idle)
            .fontWeight(.semibold)
            .contentTransition(.numericText())
    }

    private var haptics: HapticCuePlayer { dependencies.services.hapticCuePlayer }

    /// When the user begins the hold, immediately give
    /// them a tactile cue ("yes, you're holding"). A gesture that stays
    /// silent until the progress bar visibly fills is a slow signal on a
    /// sun-washed outdoor screen. The light impact here is the same
    /// one Apple uses for slider thumbs / drag starts. If the recorder is
    /// ALREADY finalizing (a second hold attempt while the save is in flight),
    /// give a warning haptic instead so the user knows the tap was registered
    /// but the action is gated.
    func startHolding() {
        guard !isHolding else { return }
        if isFinalizing {
            haptics.play(.holdBlocked)
            return
        }
        isHolding = true
        holdProgress = 0
        // The hold completes in `holdDurationSec`: ready its success haptic
        // now, the lead time Apple's `prepare()` is for.
        haptics.prepare(.holdCompleted)
        haptics.play(.holdBegan)
        holdTimer?.invalidate()
        holdTimer = makeHoldTimer()
    }

    /// Run loop `.common` mode so the hold timer fires WHILE the
    /// user is actively touching the button (which puts the run loop in
    /// `.eventTracking`). With `Timer.scheduledTimer`'s default-mode
    /// behavior the hold progress could stall mid-press, ironically right
    /// when the user is most actively holding.
    private func makeHoldTimer() -> Timer {
        let stepSec = 0.05
        let increment = stepSec / holdDurationSec
        let t = Timer(timeInterval: stepSec, repeats: true) { _ in
            // Timers fire on the run loop they were added to — the main one here.
            MainActor.assumeIsolated { advanceHold(by: increment) }
        }
        RunLoop.main.add(t, forMode: .common)
        return t
    }

    private func advanceHold(by increment: Double) {
        holdProgress = min(1.0, holdProgress + increment)
        guard holdProgress >= 1.0 else { return }
        holdTimer?.invalidate()
        holdTimer = nil
        isHolding = false
        completeHold()
    }

    /// Success cue at the moment the workout actually ends — the same haptic
    /// the OS uses for "task completed", so muscle memory carries the semantic.
    /// Fires `onStop` once, then resets so a re-show doesn't start pre-filled.
    private func completeHold() {
        haptics.play(.holdCompleted)
        onStop()
        holdProgress = 0
    }

    /// Pretty-format the hold duration for the resting button label, in the
    /// app language. Whole seconds drop the decimal ("1s"); fractional
    /// values keep one decimal place ("1.2s").
    func formatHoldDuration(_ sec: Double) -> String {
        let style = Measurement<UnitDuration>.FormatStyle(
            width: .narrow,
            locale: LanguageManager.appLocale,
            usage: .asProvided,
            numberFormatStyle: FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0 ... 1))
        )
        return Measurement(value: sec, unit: UnitDuration.seconds).formatted(style)
    }

    func cancelHolding() {
        // If the user was mid-hold and lifted
        // off before the bar filled, give a gentle "nope" cue so
        // they know the hold was abandoned (vs a phantom finger
        // movement actually registering).
        if isHolding, holdProgress > 0.05, holdProgress < 1.0 {
            haptics.play(.holdCancelled)
        }
        holdTimer?.invalidate()
        holdTimer = nil
        isHolding = false
        withAnimation(.easeOut(duration: 0.15)) {
            holdProgress = 0
        }
    }
}

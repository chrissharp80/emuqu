import CoreLocation
import MapKit
import SwiftUI
import UIKit

// MARK: - Fitness Recording View
//
// Single-screen live workout surface. Everything visible in one scroll —
// HR hero, metric tiles, physiology, and the live map. No TabView, no
// swipefest. Mirrors the layout production apps converged on because
// users mid-workout shouldn't have to think about page navigation.
struct FitnessRecordingView: View {
    @Environment(\.dependencies) var dependencies
    var recorder: WorkoutRecorder
    let onStop: () -> Void

    var coach: WorkoutVoiceCoach
    var conversation: VoiceConversationController
    var intervals: IntervalController
    // Explicit sub-object references. The live metrics live on the
    // recorder's lifecycle / workoutHR / motion / dfa objects; only a few
    // things, such as the planned route, live on the recorder itself.
    // Holding the sub-objects here keeps their observation explicit: the
    // metrics re-render when the object that owns them changes.
    var lifecycle: WorkoutLifecycle
    private var workoutHR: WorkoutHR
    private var motion: WorkoutMotion
    private var dfa: LiveDFAAnalyzer
    @Environment(SettingsManager.self) private var settingsManager

    // Hold-to-end gesture state. `holdProgress` fills the button from 0 → 1
    // over `holdDurationSec`. Release before 1 = cancel. Reaching 1 fires
    // `onStop()`. No system popup — the confirmation IS the hold, right at
    // the thumb, which is what we need in bright sunlight.
    @State var holdProgress: Double = 0
    @State var holdTimer: Timer?
    @State var isHolding = false
    /// True while a finger is on the stop button. Reset by SwiftUI when the
    /// press ends or the gesture is cancelled, which is what cancels the hold.
    @GestureState var stopPressActive = false
    let holdDurationSec: Double = 1.2
    init(recorder: WorkoutRecorder, onStop: @escaping () -> Void) {
        self.recorder = recorder
        self.onStop = onStop
        units = UnitsPreferenceStore.current
        coach = recorder.voiceCoach
        conversation = recorder.conversation
        intervals = recorder.intervalController
        lifecycle = recorder.lifecycle
        workoutHR = recorder.workoutHR
        motion = recorder.motion
        dfa = recorder.dfa
    }

    var sport: Sport? { recorder.lifecycle.currentSession?.sport }
    var usesGPS: Bool { sport?.usesGPS == true }
    /// Read once when the screen is built (the parent rebuilds it), not from
    /// UserDefaults by every tile on every 1 Hz body pass.
    let units: UnitsPreference
    /// User's max HR (from Settings → Biometrics → Max HR, else 208 − 0.7 × age, else 180).
    /// Used as the denominator for zone classification — never the session peak.
    var userMaxHR: Int { settingsManager.settings.effectiveMaxHR }

    // MARK: - Cached localized labels
    //
    // This screen re-evaluates `body` on EVERY 1 Hz tick (HR,
    // timer, DFA, motion all publish ~1 Hz). Running the static
    // `String(localized:bundle:)` labels on every tick — against the large
    // localized string table — costs start and scroll latency. These labels
    // only change
    // on a language switch, so compute them ONCE per `LanguageManager.revision`
    // and read the cached struct in `body` instead of re-localizing per tick.
    struct Labels {
        let rec, saving, heartRate, bpm, dfaAlpha1: String
        let elapsed, distance, pace, avgHR, steps, elevation: String
        let power, footPod, est, hrDrift, fatiguing, stable, decoupling, decoupled, coupled: String
        init(_ b: Bundle) {
            rec = String(localized: "REC", bundle: b)
            saving = String(localized: "SAVING", bundle: b)
            heartRate = String(localized: "Heart Rate", bundle: b)
            bpm = String(localized: "bpm", bundle: b)
            dfaAlpha1 = String(localized: "DFA α1", bundle: b)
            elapsed = String(localized: "Elapsed", bundle: b)
            distance = String(localized: "Distance", bundle: b)
            pace = String(localized: "Pace", bundle: b)
            avgHR = String(localized: "Avg HR", bundle: b)
            steps = String(localized: "Steps", bundle: b)
            elevation = String(localized: "Elevation", bundle: b)
            power = String(localized: "Power", bundle: b)
            footPod = String(localized: "foot pod", bundle: b)
            est = String(localized: "est", bundle: b)
            hrDrift = String(localized: "HR Drift", bundle: b)
            fatiguing = String(localized: "fatiguing", bundle: b)
            stable = String(localized: "stable", bundle: b)
            decoupling = String(localized: "Decoupling", bundle: b)
            decoupled = String(localized: "decoupled", bundle: b)
            coupled = String(localized: "coupled", bundle: b)
        }
    }
    private static var _labelsCache: (rev: Int, labels: Labels)?
    /// The localized labels for this view, cached per language revision.
    var labels: Labels {
        let rev = dependencies.services.languageManager.revision
        if let c = Self._labelsCache, c.rev == rev { return c.labels }
        let l = Labels(LanguageManager.appBundle)
        Self._labelsCache = (rev, l)
        return l
    }

    var body: some View {
        // Sections and cards are held in AnyView so the body stays small; see `HeapState`.
        AnyView(recordingBackground)
        // A bottom-aligned overlay, not `.safeAreaInset(edge: .bottom)`.
        // With iOS 26's floating-pill TabView,
        // `safeAreaInset` does not anchor content right above the tab
        // bar — it renders Talk + Hold buttons hundreds of points
        // higher, sitting on top of the Steps/Elevation row in the
        // scroll. Overlay alignment is deterministic regardless of the
        // TabView style.
        .overlay(alignment: .bottom) { AnyView(bottomControls) }
        // The end of the one start-latency number: tap → this view on
        // screen (`WorkoutStartLatencyTracker`), with a signpost event for
        // Instruments.
        .onAppear {
            dependencies.app.keyboardPerfSignpost.event("workout.recording.shown")
            dependencies.collection.workoutStartLatencyTracker.recordRecordingScreenShown()
        }
    }

    private var bottomControls: some View {
        VStack(spacing: 10) {
            voiceBar
            stopButton
        }
        .padding(.horizontal, 16)
        .padding(.top, 28)
        .padding(.bottom, 10)
        // Solid behind the buttons, so no tile shows between or around them;
        // the fade above them says the cards scroll on.
        .background(
            LinearGradient(
                stops: [.init(color: .black.opacity(0), location: 0), .init(color: .black, location: 0.18), .init(color: .black, location: 1)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        )
    }

    private var recordingBackground: some View {
        ZStack {
            LinearGradient(
                colors: [AppTheme.cardBackground.opacity(0.9), .black],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            recordingScroll
        }
    }

    /// The header stays put above the cards, so a scrolled card never runs
    /// under the status bar.
    private var recordingScroll: some View {
        VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            ScrollView {
                recordingCards
            }
            .clipped()
        }
    }

    private var recordingCards: some View {
        VStack(spacing: 14) {
            if recorder.intervalController.currentStep != nil {
                intervalBanner
            }
            if let route = recorder.route.planned {
                recognizedRouteBanner(route: route)
            }
            if let notice = lifecycle.strapNotice {
                strapNoticeBanner(notice)
            }
            hrHeroCard
            heavySubcards
            Spacer(minLength: 10)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 180) // room for the bottom controls
    }

    private var hasBeats: Bool { recorder.workoutHR.beatCount > 0 }

    /// Two-phase body render. The first body() paints only the cheap header,
    /// heart-rate hero and control bar ("the workout started"). The heavy
    /// sub-cards (metric tile grid with TimelineView, physiology card with
    /// GeometryReader, map card) mount once the start-up steps `start()`
    /// handed to their own tasks (rower reconnect, Watch session, ticker)
    /// have run (`WorkoutLifecycle.startWork`), so their first mount
    /// does not hold the main thread ahead of them.
    @ViewBuilder
    private var heavySubcards: some View {
        if recorder.lifecycle.startWork.isLive {
            // With a strap sending beats, α1 is the live answer to "how hard
            // is this": it sits under the heart rate, above the tiles.
            if hasBeats { physiologyCard }
            metricTileGrid
            if !hasBeats { physiologyCard }
            if usesGPS {
                mapCard
            }
        } else {
            // Match the natural height the full content will
            // occupy, so the layout doesn't visibly jump when
            // the cards swap in. ~340 pt covers grid + phys
            // + map placeholder.
            Color.clear.frame(height: 340)
        }
    }

    // MARK: - Map (inline, smaller)
    //
    // Single persistent Map instance. Branching between three layouts (no
    // coords / 1 coord / many coords) with a Map in each would tear one down
    // and create another on every GPS-fix-count transition, which SwiftUI's
    // Map renders as a full flash + recenter, and drain the battery. One Map,
    // three *overlay* states, stable camera position — no recreate, no recenter.
    /// Hands the track array itself to the card (no per-tick copy into
    /// coordinates); the card maps it only when it draws.
    var mapCard: some View {
        StableMapCard(
            track: recorder.motion.liveTrack,
            accuracy: recorder.locationManager.lastHorizontalAccuracy
        )
    }
}

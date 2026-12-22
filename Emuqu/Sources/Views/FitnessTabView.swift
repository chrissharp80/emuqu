import Charts
import CoreLocation
import MapKit
import SwiftUI

// MARK: - Fitness Tab

/// Container for the Fitness feature. In default state shows a history-first
/// dashboard with recent workouts and quick-start controls. When a session is
/// active it routes to FitnessRecordingView. When a session just ended it
/// routes to FitnessPostSummaryView.
///
/// The WorkoutRecorder is not owned here: it lives in the app-wide
/// `RecorderBox` (`dependencies.app.recorderBox`), so it outlives the tab and
/// the app-level Watch listeners drive the same recorder.
struct FitnessTabView: View {
    @Environment(\.dependencies) var dependencies
    @Environment(RRCollector.self) var collector
    @Environment(ArchiveSignal.self) var archiveSignal
    @Environment(VoiceConversationController.self) var voiceChat
    @Environment(SettingsManager.self) var settingsManager
    let scrollToTopToken: UUID

    // Shared singleton instead of local @State so the
    // app-level Watch event listeners (EmuquApp) reference the
    // same recorder this view does. Pre-binding happens at app launch.
    var recorderBox: RecorderBox { dependencies.app.recorderBox }
    // Observe the training-load cache so the inline trajectory
    // trend on the Fitness home re-renders when the daily series lands.
    var trainingCache: TrainingMetricsCache { dependencies.analysis.trainingMetricsCache }
    @State var startError: String?
    /// **Single source of truth for the pre-flight planning UI.** Owned
    /// by the tab root via `@State` (NOT @State — it's `@Observable`,
    /// not `ObservableObject`). Survives every parent re-render, which
    /// resets picker state held in an inline view.
    /// Injected into WorkoutPreflightView via `.environment(_:)`.
    @State var planModel = WorkoutPlanModel()
    /// GPX import state. Drives the `.fileImporter` modal + the post-import
    /// success/failure alert. Imported workouts go straight into the archive
    /// and appear in History alongside native recordings.
    @State var showImporter = false
    @State var importMessage: String?
    /// GPX export problems, under their own "Export" alert so they never
    /// appear under the import alert's title.
    @State var exportMessage: String?
    /// Presents `HealthWorkoutImportSheet` — the list of workouts Apple Health
    /// has that Emuqu does not.
    @State var showHealthImport = false
    /// Recordings that died before capturing anything, newest first. Drives
    /// `interruptedRecordingCard` — the app telling the user its own recording
    /// failed and can be rebuilt, instead of waiting to be asked.
    @State var interruptedRecordings: [HealthWorkoutImporter.InterruptedSession] = []
    /// Bumped by every interrupted-recording scan; only the newest one lands.
    @State var interruptedScanGeneration = 0
    /// Trailing GPX-download share state. The file is written on demand
    /// off-main when the preview opens and lives until the preview closes:
    /// shared through the system share sheet (and deleted when that closes)
    /// if Send was tapped, deleted at once if not.
    @State var gpxFile: URL?
    @State var gpxSendTapped = false
    /// User-requested GPX preview before the
    /// share sheet. Holds the decoded track + temp-file URL while
    /// the preview sheet is up; the sheet's "Send" button dismisses
    /// itself and triggers the system share.
    @State var gpxPreviewPayload: GPXPreviewPayload?
    /// Last 7 days of passive steps / distance from CMPedometer. Populated
    /// on tab appear. Separate from recorded workouts — this is the walking
    /// the user did without explicitly recording.
    @State var passiveSteps: [PedometerHistoryImporter.DailySteps] = []
    /// Workout elevation gain in meters
    /// (today + 7-day), summed across recorded workouts.
    /// Convertible to floors at 3.05 m / floor for outdoor gradient
    /// climbs that CMPedometer's stair-burst detector misses.
    @State var todayWorkoutElevationMeters: Double = 0
    @State var weekWorkoutElevationMeters: Double = 0
    /// HealthKit-aggregated daily activity (phone + watch + 3rd
    /// party). Replaces CMPedometer-only totals so a user who walks
    /// with the Watch but leaves the phone behind still gets credit.
    /// Most-recent first; a day Apple Health did not answer for is left
    /// out, so the first entry is today only when today was read.
    @State var dailyActivity: [HealthKitManager.DailyActivity] = []
    /// Today's workout-attributed split. Populated by querying HK
    /// for steps/distance/flights within recorded workout time
    /// ranges. Passive = today's total (`dailyActivity`) - workout. Nil
    /// until it is read for today, and when Apple Health did not answer
    /// (the share shows "—").
    @State var todayWorkoutAttribution: WorkoutAttribution?
    /// Mean HRR@1m for the summary tile, computed off the render path in
    /// `loadWorkoutElevationTotals` so the grid body doesn't re-decrypt a
    /// week of workouts on every render.
    @State var meanHRR1m7d = HRRWeekMeans()
    /// True when `dailyActivity` holds the phone pedometer's days because
    /// HealthKit returned no steps for the week (reads denied or unavailable).
    @State var dailyActivityFromPedometer = false
    @HeapState var lastCompletedSession: HRVSession?
    @HeapState var selectedHistorySession: HRVSession?
    // Get Me Back state. Disclaimer modal fires on first
    // engage of the session; sheet routes to `GetMeBackView`. Persisted
    // "user has seen the disclaimer" lives in UserDefaults so we don't
    // hassle them every time.
    @State var showGetMeBackSheet = false
    @State var showGetMeBackDisclaimer = false
    var breadcrumbRecorder: BreadcrumbRecorder { dependencies.location.breadcrumbRecorder }
    static let getMeBackDisclaimerSeenKey = "fitness.getMeBack.disclaimerSeenV1"
    /// Fully-loaded latest workout session powering the hero card. The
    /// archive index only carries HRV-flavoured fields — distance,
    /// elevation, sport, α1, TRIMP live on `workoutMetadata`, which
    /// requires loading the full session blob. Cached here and
    /// refreshed on tab appear + archive-change notifications so the
    /// hero picks up "Re-smooth elevation" / "Re-analyze α1" rewrites
    /// without the user having to close and reopen the tab.
    @HeapState var latestWorkoutSession: HRVSession?
    /// `latestWorkoutSession`'s GPS route, decoded off the main actor with it.
    @State var latestWorkoutRoute: [CLLocation] = []
    @State var latestWorkoutLoadFailed = false
    /// A tapped Recent workout couldn't be read; drives the load-failure alert.
    @State var recentWorkoutLoadFailed = false
    /// A workout could not be moved to the Trash from its summary sheet;
    /// drives the alert on that sheet.
    @State var workoutDeleteFailed = false
    /// The Recent workout whose context-menu Delete is waiting for the
    /// confirmation; nil when none is.
    @State var pendingRecentDeleteId: UUID?
    /// A Recent workout could not be moved to the Trash from the list (no
    /// sheet open); drives the tab's own alert, not the sheet's.
    @State var recentWorkoutDeleteFailed = false

    /// Unit preference shortcut, read from UnitsPreferenceStore on every
    /// access. Every distance on the tab formats through this, so a km/mi
    /// switch in Settings shows on the next render without a restart.
    var units: UnitsPreference { UnitsPreferenceStore.current }

    @ViewBuilder
    var body: some View {
        // Sections and cards are held in AnyView so the body stays small; see `HeapState`.
        withWorkoutSummarySheet(AnyView(recorderGatedBody))
            .alert(String(localized: "Can't start workout", bundle: LanguageManager.appBundle), isPresented: startErrorBinding) {
                Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) { startError = nil }
            } message: {
                Text(startError ?? "")
            }
            .onChange(of: recorderBox.recorder?.lifecycle.phase) { _, newPhase in
                captureFinishedSession(phase: newPhase)
            }
            // Watch start / stop / pause / resume are handled once, app-wide,
            // by `WatchWorkoutControl`; the tab
            // only closes its own summary sheet on Save & Done.
            .task { await listenForWatchAcknowledge() }
            .onChange(of: recorderBox.recorder?.lifecycle.finishedSession?.workoutMetadata?.hrrSamples?.count ?? -1) { _, _ in
                refreshOpenSummaryWithHRR()
            }
    }

    @ViewBuilder
    private var recorderGatedBody: some View {
        if let recorder = recorderBox.recorder {
            AnyView(stateBody(for: recorder))
        } else {
            AnyView(defaultStateBody)
                .onAppear { bindRecorder() }
        }
    }

    /// First appearance — instantiate the recorder with the live
    /// RRCollector as the shared recording substrate. Bound synchronously,
    /// as `AppLaunchTasks` does for a Watch start: `WorkoutRecorder.init`
    /// only builds small observables, lazy location sensors and the voice
    /// coach's references.
    private func bindRecorder() {
        recorderBox.bind(core: collector.recordingCore, conversation: voiceChat)
    }

    private var startErrorBinding: Binding<Bool> {
        Binding(
            get: { startError != nil },
            set: { if !$0 { startError = nil } }
        )
    }

    /// Routes to the recording or default body on the recorder's phase,
    /// through `PhaseObservingStateBody`, which reads `lifecycle.phase` in
    /// its own small body so a phase flip re-evaluates only that switch.
    @ViewBuilder
    func stateBody(for recorder: WorkoutRecorder) -> some View {
        PhaseObservingStateBody(
            recorder: recorder,
            recordingBody: { rec in
                FitnessRecordingView(recorder: rec, onStop: { Self.stopAction(for: rec) })
            },
            defaultBody: { defaultStateBody }
        )
    }

    /// The stop button hands off to the recorder's async finalize.
    @MainActor
    private static func stopAction(for recorder: WorkoutRecorder) {
        Task { await recorder.stop() }
    }

    // MARK: - Default state

    @ViewBuilder
    /// Read directly — `collector.archive.entries` is loaded at
    /// RRCollector init (app launch), so this is just an array
    /// access + filter + sort over the in-memory list. Cheap for
    /// typical session counts. Not cached in @State: a cache populated
    /// by a `.task` fills AFTER the first body render, so an empty
    /// workout list would flash on tab open before it populated.
    var defaultStateBody: some View {
        withFitnessImports(withGPXSheets(withFitnessChrome(fitnessHomeScroll)))
    }

    /// Single ScrollView. No nested ScrollView. Pre-flight UI sits
    /// at the top — it's why the user opened the tab. Past-workout
    /// surfaces follow.
    private var fitnessHomeScroll: some View {
        ScrollView {
            // Held in AnyViews so the scroll content's view type stays
            // shallow; resolving a deep one takes a large share of an
            // iPhone's main-thread stack in Debug builds.
            VStack(alignment: .leading, spacing: 16) {
                AnyView(preflightSurface)
                fitnessHomeCards
                Spacer(minLength: 24)
            }
            .padding()
        }
    }

    /// Fitness home order: nav header →
    /// sport chips → Today's Route card → Coaching row →
    /// Start button → Recent workout hero → 2x2 stats →
    /// Passive Activity → Get Me Back → Recent list. The
    /// first four belong to WorkoutPreflightView; the
    /// rest follow below.
    ///
    /// No `fitnessStatusPill` + sources row pinned
    /// above the preflight surface: the pill duplicates
    /// what `dailyActivityCard` already shows. The
    /// `trajectoryLinkCard` sits between the hero and the
    /// stats (`fitnessHomeCards`).
    @ViewBuilder
    private var preflightSurface: some View {
        if let recorder = recorderBox.recorder {
            WorkoutPreflightView(
                collector: collector,
                recorder: recorder,
                onStart: { sport, targetZone, source, plan, thresholds, route in
                    startWorkout(
                        sport: sport,
                        targetZone: targetZone,
                        source: source,
                        plan: plan,
                        thresholds: thresholds,
                        route: route
                    )
                }
            )
            .environment(planModel)
        }
    }

    @ViewBuilder
    private var fitnessHomeCards: some View {
        // Above the hero deliberately: the hero shows the most recent workout,
        // and after a crash the most recent workout IS the one-second stub the
        // card is about. Explaining it under the thing it explains is backwards.
        // One filter + sort of the archive per render, shared by all three.
        let entries = recentWorkoutEntries()
        AnyView(interruptedRecordingCard)
        AnyView(heroCard(latest: entries.first))
        AnyView(trajectoryLinkCard)
        AnyView(summaryTileGrid(entries: entries))
        AnyView(heatAcclimationCard)
        AnyView(VO2MaxCard())
        AnyView(dailyActivitySurfaces)
        AnyView(recentWorkoutsList(entries: entries))
    }

    /// Heat acclimatization — a rolling adaptation state that
    /// belongs with the fitness readouts, not buried at the
    /// bottom of the Load & Trajectory sub-page. Self-explaining:
    /// shows the level, or why it can't yet (no outdoor workouts /
    /// location / network).
    private var heatAcclimationCard: some View {
        HeatAcclimationCard(
            temperatureUnit: settingsManager.settings.temperatureUnit
        )
    }

    /// Deliberately kept alongside the pill: the
    /// pill at top is the at-a-glance today number; this
    /// card is the 7-day picture WITH the workout-vs-
    /// passive split.
    @ViewBuilder
    private var dailyActivitySurfaces: some View {
        dailyActivityCard
        getMeBackCard
    }

    /// Title, accessibility handle, toolbar, the two tab-lifecycle hooks, the
    /// alert for a Recent workout that couldn't be read, and the Recent list's
    /// delete confirmation and its failure alert.
    private func withFitnessChrome(_ content: some View) -> some View {
        withRecentDeleteDialogs(content)
            .sheet(isPresented: Bindable(planModel).sensorSheetPresented) { sensorSheet }
            .task { await loadFitnessHomeData() }
            .navigationTitle(String(localized: "Fitness", bundle: LanguageManager.appBundle))
            .accessibilityIdentifier("fitness.root")
            .toolbar { fitnessToolbar }
            .alert(String(localized: "Couldn't load this workout.", bundle: LanguageManager.appBundle), isPresented: $recentWorkoutLoadFailed) {
                Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) { recentWorkoutLoadFailed = false }
            }
    }

    /// Sensor-management sheet — opens when the user taps the
    /// strap status pill in WorkoutPreflightView. Never blocks
    /// anything; just a place to manage Polar / foot-pod / PM5
    /// pairings without leaving the tab.
    private var sensorSheet: some View {
        NavigationStack {
            SensorManagementSheet(
                polarManager: collector.polarManager,
                onDismiss: { planModel.sensorSheetPresented = false }
            )
        }
        .presentationDetents([.medium, .large])
    }

    /// A stable handle for "the Fitness surface rendered".
    /// Asserting instead on a sport chip / Start / Get Me Back
    /// label, all of which live inside `WorkoutPreflightView` and only
    /// render once `recorderBox.recorder` is non-nil, makes the UI test
    /// fail on timing on a cold simulator rather than on anything being
    /// wrong with the tab.
    @ToolbarContentBuilder
    private var fitnessToolbar: some ToolbarContent {
        // Trailing toolbar: ⬇ download GPX. No unit picker in this
        // toolbar (Settings → Profile & Health is its canonical home),
        // so GPX-download takes the trailing slot per spec.
        ToolbarItem(placement: .topBarTrailing) { fitnessDataMenu }
    }

    // MARK: - Session kick-off

    /// Listener for Watch → iOS Save & Done confirmations.
    /// `WatchWorkoutControl` acknowledges the recorder and posts this; it
    /// dismisses the iPhone
    /// summary sheet so the workout lifecycle fully closes no matter which
    /// screen the user completed it on. A Done tapped before the summary's
    /// workout ended was meant for an earlier one and leaves it
    /// (`WorkoutRecorder.controlIsCurrent`).
    @MainActor
    func listenForWatchAcknowledge() async {
        let stream = NotificationCenter.default.notifications(named: .watchAcknowledgedFinished)
        for await note in stream {
            let tappedAt = note.userInfo?[WatchConnectivityBridge.stopTappedAtKey] as? Date
            guard WorkoutRecorder.controlIsCurrent(tappedAt: tappedAt, lastChange: lastCompletedSession?.endDate) else { continue }
            lastCompletedSession = nil
        }
    }

    func startWorkout(
        sport: Sport,
        targetZone: Int? = nil,
        source: WorkoutRecorder.HRSource = .strap,
        plan: IntervalPlan? = nil,
        thresholds: [WorkoutThreshold] = [],
        route: Route? = nil
    ) {
        guard let recorder = recorderBox.recorder else {
            startError = String(localized: "Recorder not ready yet.", bundle: LanguageManager.appBundle)
            return
        }
        // Set target zone BEFORE start() so the first tick's context build
        // already has the target populated and zone-drift rules can
        // immediately start their elapsed-time gates; put the old one back
        // if start() refuses, so a failed start leaves the recorder as it was.
        let previousZone = recorder.targetZone
        recorder.targetZone = targetZone
        do {
            try recorder.start(sport: sport, source: source, intervalPlan: plan, thresholds: thresholds, route: route)
        } catch {
            recorder.targetZone = previousZone
            startError = error.localizedDescription
        }
    }
}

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
///
/// Single presentation item for the workout-summary sheet, so there's exactly
/// ONE `.sheet(item:)` (two stacked ones drop the second).
/// `isJustCompleted` distinguishes the post-recording flow (which acknowledges
/// the finished recorder on dismiss) from tapping an old workout in Recent.
struct WorkoutSummaryItem: Identifiable {
    let session: HRVSession
    let isJustCompleted: Bool
    var id: UUID { session.id }
}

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
    /// ranges. Passive = today's total (`dailyActivity`) - workout.
    @State var todayWorkoutAttributedSteps: Int = 0
    @State var todayWorkoutAttributedDistanceMeters: Double = 0
    @State var todayWorkoutAttributedFlights: Int = 0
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
            // by `AppLaunchTasks.runAppLevelWatchWorkoutListeners`; the tab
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

    /// The inline `WorkoutPreflightView` in `defaultStateBody`
    /// owns its picker state via the `WorkoutPlanModel @Observable`
    /// singleton on the tab root, which survives parent re-renders
    /// — picker state held in the inline view itself is lost on
    /// re-render.
    /// ONE sheet, not two. Two stacked `.sheet(item:)` modifiers
    /// (just-completed + tapped-from-history) silently drop the SECOND on
    /// present, so tapping a recent workout would open nothing. Both present
    /// the same FitnessPostSummaryView, so derive a
    /// single item from the two states and keep the just-completed vs history
    /// behavior via `isJustCompleted`. The two @State vars stay separate
    /// because the recorder/HRR-swap flow drives `lastCompletedSession`.
    private func withWorkoutSummarySheet(_ content: some View) -> some View {
        content
            .sheet(item: workoutSummaryBinding) { workoutSummarySheet($0) }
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
            // A swipe-down dismissal lands here, not in `dismissSummary`, so
            // it must acknowledge the finished recorder too; otherwise the
            // lifecycle stays `.finished` and the next Start is refused.
            let wasJustCompleted = lastCompletedSession != nil
            lastCompletedSession = nil
            selectedHistorySession = nil
            if wasJustCompleted { recorderBox.recorder?.acknowledgeFinished() }
        }
        )
    }

    /// The delete is made from inside the sheet, so its failure alert is
    /// presented from the sheet too.
    private func workoutSummarySheet(_ item: WorkoutSummaryItem) -> some View {
        NavigationStack {
            FitnessPostSummaryView(
                session: item.session,
                onDone: { dismissSummary(item) },
                onDelete: { deleteFromSummary(item) },
                saveRetry: saveRetry(for: item)
            )
        }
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

    /// The confirmed context-menu delete from the Recent list. A failure
    /// raises the tab's alert, so it shows now and never later on a sheet.
    func deleteRecentWorkout(_ id: UUID) {
        Task {
            if !(await deleteWorkout(id)) { recentWorkoutDeleteFailed = true }
        }
    }

    private var startErrorBinding: Binding<Bool> {
        Binding(
            get: { startError != nil },
            set: { if !$0 { startError = nil } }
        )
    }

    private func captureFinishedSession(phase: WorkoutRecorder.Phase?) {
        if phase == .finished, let session = recorderBox.recorder?.lifecycle.finishedSession {
            lastCompletedSession = session
        }
    }

    /// Propagate the recorder's `finishedSession` updates to the open
    /// summary sheet. WITHOUT this, the HRR capture task's re-archive
    /// (populating `hrrSamples` ~60-120 s after stop) would land in the
    /// archive but the sheet — which holds the stop-time snapshot —
    /// would keep showing "capturing…" forever. Keyed on the hrrSamples
    /// count (HRVSession isn't Equatable) so the closure fires exactly
    /// when the HRR detached task writes the samples back, and we push
    /// the refreshed session into the sheet's bound state.
    private func refreshOpenSummaryWithHRR() {
        guard let newSession = recorderBox.recorder?.lifecycle.finishedSession,
              let currentId = lastCompletedSession?.id,
              newSession.id == currentId
        else { return }
        lastCompletedSession = newSession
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

    /// The Recent list's context-menu delete asks first; a failed delete is
    /// alerted from the tab, where the user is.
    private func withRecentDeleteDialogs(_ content: some View) -> some View {
        content
            .confirmationDialog(
                String(localized: "Delete this workout?", bundle: LanguageManager.appBundle),
                isPresented: recentDeleteBinding,
                titleVisibility: .visible,
                presenting: pendingRecentDeleteId
            ) { id in
                Button(String(localized: "Delete Workout", bundle: LanguageManager.appBundle), role: .destructive) {
                    deleteRecentWorkout(id)
                }
                Button(String(localized: "Cancel", bundle: LanguageManager.appBundle), role: .cancel) {}
            } message: { _ in
                Text(String(localized: "This moves the reading to the Trash. You can restore it from Settings → iCloud & Data → Trash.", bundle: LanguageManager.appBundle))
            }
            .alert(String(localized: "Couldn't delete this reading. Try again.", bundle: LanguageManager.appBundle), isPresented: $recentWorkoutDeleteFailed) {
                Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) { recentWorkoutDeleteFailed = false }
            }
    }

    private var recentDeleteBinding: Binding<Bool> {
        Binding(
            get: { pendingRecentDeleteId != nil },
            set: { if !$0 { pendingRecentDeleteId = nil } }
        )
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

    /// First-load work for the tab. The cached snapshot paints instantly, the
    /// training-load warm is fire-and-forget, and the HealthKit aggregates are
    /// awaited last.
    /// `reloadInterruptedRecordings()` starts FIRST, before any `await` (its
    /// scan runs on a detached task and is not awaited here). It is a
    /// local archive read with no HealthKit or CoreMotion dependency, and it
    /// drives the card that tells a user their recording died. Queued after
    /// the awaits below, a slow HealthKit query — or a tab switch cancelling
    /// the `.task` mid-await — could stop it from ever appearing. The cheapest
    /// and most important readout does not queue behind the most expensive ones.
    private func loadFitnessHomeData() async {
        paintCachedFitnessSnapshot()
        reloadInterruptedRecordings()
        // Warm the training-load cache so the inline
        // trajectory trend + Weekly TRIMP tile have data on the Fitness
        // home. Fire-and-forget (NOT awaited) so the tab's other
        // first-load work isn't serialized behind the 180-day fetch; the
        // inline trend fills reactively when the observable series lands.
        Task { await trainingCache.refresh() }
        // CMPedometer fallback (iPhone-only). Used when HK
        // hasn't authorized step / distance / flights reads yet,
        // or in dev builds without HK access.
        passiveSteps = await PedometerHistoryImporter.importRecent(days: 7)
        // HK aggregates (phone + watch + 3rd
        // party), workout-vs-passive split via time-windowing
        // recorded workouts. This is the data the pill + the
        // daily-activity card render off.
        await loadWorkoutElevationTotals()
    }

    /// Instant paint from the cached fitness snapshot so the elevation
    /// / activity pills aren't blank while the refresh below reconciles
    /// (and rewrites the cache). Additive — the live values overwrite. The
    /// today figures of an earlier day's snapshot are skipped.
    private func paintCachedFitnessSnapshot() {
        if let f = dependencies.storage.uiStateCache.fitness {
            weekWorkoutElevationMeters = f.weekElevationMeters
            guard f.day == Calendar.current.startOfDay(for: Date()) else { return }
            todayWorkoutElevationMeters = f.todayElevationMeters
            todayWorkoutAttributedSteps = f.todayAttributedSteps
            todayWorkoutAttributedDistanceMeters = f.todayAttributedDistanceMeters
            todayWorkoutAttributedFlights = f.todayAttributedFlights
        }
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

    private func withGPXSheets(_ content: some View) -> some View {
        content
            // GPX preview sheet. Shows the decoded route
            // on a map + summary stats; "Send" inside the sheet opens
            // the system share once the preview has gone. Dismissing
            // without tapping Send deletes the .gpx file.
            .sheet(item: $gpxPreviewPayload, onDismiss: { presentPendingGPXShare() }, content: { gpxPreviewSheet($0) })
            .alert(String(localized: "Export", bundle: LanguageManager.appBundle), isPresented: Binding(
                get: { exportMessage != nil },
                set: { if !$0 { exportMessage = nil } }
            )) {
                Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) { exportMessage = nil }
            } message: {
                if let m = exportMessage { Text(m) }
            }
    }

    private func gpxPreviewSheet(_ payload: GPXPreviewPayload) -> some View {
        GPXPreviewSheet(payload: payload) { shareGPXAfterPreview(payload) }
    }

    /// Send tapped: note it and dismiss the preview. The share sheet is
    /// presented from the preview's `onDismiss`, once its dismissal has
    /// finished, rather than after a guessed delay.
    private func shareGPXAfterPreview(_ payload: GPXPreviewPayload) {
        gpxFile = payload.url
        gpxSendTapped = true
        gpxPreviewPayload = nil
    }

    /// Preview dismissed: after Send, the file goes to the system share sheet
    /// (`presentFileShareSheet`), which deletes it once it closes; after a
    /// plain dismissal, or with nothing to present from, it is deleted now.
    private func presentPendingGPXShare() {
        guard let file = gpxFile else { return }
        let send = gpxSendTapped
        gpxFile = nil
        gpxSendTapped = false
        guard send, let presenter = topmostPresenter() else {
            _ = attempt("FitnessTabView.removeUnsentGPX") { try FileManager.default.removeItem(at: file) }
            return
        }
        presentFileShareSheet(file, title: nil, from: presenter)
    }

    private func withFitnessImports(_ content: some View) -> some View {
        content
            .sheet(isPresented: $showHealthImport) { healthImportSheet }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.xml, .data],
                allowsMultipleSelection: false
            ) { result in
                handleImportResult(result)
            }
            .alert(String(localized: "Import", bundle: LanguageManager.appBundle), isPresented: Binding(
                get: { importMessage != nil },
                set: { if !$0 { importMessage = nil } }
            )) {
                Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) { importMessage = nil }
            } message: {
                if let m = importMessage { Text(m) }
            }
    }

    // MARK: - Data helpers

    func recentWorkoutEntries() -> [SessionArchiveEntry] {
        collector.archive.store.entries
            .filter { $0.sessionType == .workout }
            .sorted { $0.date > $1.date }
    }

    func withinDays(_ date: Date, _ days: Int) -> Bool {
        guard let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) else {
            return false
        }
        return date >= cutoff
    }

    /// In the app language, not the phone's, so an in-app language switch
    /// takes effect without a relaunch.
    func relativeDate(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = LanguageManager.appLocale
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    func formattedDate(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(LanguageManager.appLocale))
    }

    // MARK: - Session kick-off

    /// Moves the workout to the Trash the way History does
    /// (`SessionDeletion`) and closes its summary sheet. False when the
    /// archive could not move it; the caller raises the alert where the user
    /// is (the sheet's `workoutDeleteFailed`, or the tab's
    /// `recentWorkoutDeleteFailed`).
    func deleteWorkout(_ id: UUID) async -> Bool {
        do {
            try await dependencies.storage.sessionDeletion.moveToTrash(id)
        } catch {
            debugLog("[Fitness] Failed to delete workout \(id): \(error)", level: .error)
            return false
        }
        if selectedHistorySession?.id == id { selectedHistorySession = nil }
        if lastCompletedSession?.id == id { lastCompletedSession = nil }
        // The totals above the list count the deleted workout until reloaded.
        Task { await loadWorkoutElevationTotals() }
        return true
    }

    /// Trailing toolbar GPX download. Pulls the
    /// latest workout with a GPS polyline, writes it to a temp file
    /// via `GPXExporter`, and presents the share sheet. Generation is
    /// off-main; the share sheet trigger flips on the main actor.
    ///
    /// The user explicitly asked for a preview BEFORE the
    /// share sheet. The sheet shows the route on a map + summary stats; sharing
    /// happens from a Send button inside it. A direct-to-share flow
    /// gives users zero way to verify what they are about to send to Strava /
    /// WhatsApp / wherever.
    @MainActor
    func exportLatestGPX() async {
        let entries = recentWorkoutEntries()
        guard !entries.isEmpty else {
            exportMessage = String(localized: "No workouts yet. Record one to enable GPX export.", bundle: LanguageManager.appBundle)
            return
        }
        switch await latestTrackedWorkout(entries: entries) {
        case .none(let unreadable):
            exportMessage = Self.noTrackMessage(unreadable: unreadable)
        case .found(let session, let polyline, let unreadableNewer):
            await previewGPX(session: session, polyline: polyline, unreadableNewer: unreadableNewer)
        }
    }

    /// Why no route was found: none of the recent workouts has a GPS track,
    /// or some could not be read and none of the rest has one.
    private static func noTrackMessage(unreadable: Int) -> String {
        guard unreadable > 0 else {
            return String(localized: "None of your recent workouts have a GPS track. Indoor / treadmill workouts can't export GPX.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "\(unreadable) recent workouts couldn't be read, and none of the rest has a GPS track.", bundle: LanguageManager.appBundle)
    }

    /// Writes the route's GPX file and opens the preview.
    @MainActor
    private func previewGPX(session: HRVSession, polyline: Data, unreadableNewer: Int) async {
        let (track, urlOpt) = await Self.writeGPX(session: session, polyline: polyline)
        guard let url = urlOpt else {
            exportMessage = String(localized: "Couldn't decode GPS track for export.", bundle: LanguageManager.appBundle)
            return
        }
        gpxFile = url
        gpxSendTapped = false
        gpxPreviewPayload = GPXPreviewPayload(url: url, track: track, session: session, unreadableNewer: unreadableNewer)
    }

    /// Not `retrieveFullSessionAsync` x20
    /// sequentially: full retrieve decrypts + JSON-decodes the ENTIRE session
    /// including the rrSeries blob (overnight sessions ship 17K+ RR points =
    /// ~100 KB JSON each). 20 of those sequentially on slow flash + AES = 10–30 s
    /// of "down arrow waits forever." Lightweight retrieve skips rrSeries
    /// entirely (the polyline is on `workoutMetadata`, which the lightweight
    /// path keeps), and the lookup moves off the main actor so the UI doesn't
    /// block.
    @MainActor
    private func latestTrackedWorkout(entries: [SessionArchiveEntry]) async -> LatestRoute {
        let archive = collector.archive
        return await Task.detached(priority: .userInitiated) { () -> LatestRoute in
            Self.firstEntryWithPolyline(entries, archive: archive)
        }.value
    }

    /// How many recent workouts the GPX export looks through for a route.
    nonisolated static let gpxRecentWorkoutLimit = 20

    /// The newest of the last `gpxRecentWorkoutLimit` entries that carries a
    /// route, with how many newer ones could not be read. An unreadable
    /// workout is counted and the walk goes on: whether it had a route is
    /// unknowable, since the polyline is only in the decoded session.
    nonisolated static func firstEntryWithPolyline(
        _ entries: [SessionArchiveEntry],
        archive: SessionArchive
    ) -> LatestRoute {
        var unreadable = 0
        for entry in entries.prefix(gpxRecentWorkoutLimit) {
            guard let session = archive.retrieveLightweightOrLog(entry.sessionId, caller: "FitnessTabView.firstEntryWithPolyline") else {
                unreadable += 1
                continue
            }
            guard let polyline = session.workoutMetadata?.gpsPolyline, !polyline.isEmpty else { continue }
            return .found(session: session, polyline: polyline, unreadableNewer: unreadable)
        }
        return .none(unreadable: unreadable)
    }

    private static func writeGPX(session: HRVSession, polyline: Data) async -> ([CLLocation], URL?) {
        let startDate = session.startDate
        let duration = session.duration
        return await Task.detached(priority: .userInitiated) { () -> ([CLLocation], URL?) in
            let track = GPXExporter.decode(polyline: polyline, startDate: startDate, duration: duration)
            guard !track.isEmpty else { return ([], nil) }
            return (track, attempt("FitnessTabView.write") { try GPXExporter.writeToTempFile(session: session, track: track) })
        }.value
    }

    /// Handle a GPX file picked via `.fileImporter`. Parses → builds an
    /// HRVSession → writes to the archive so the imported workout appears
    /// in History. HR / cadence / altitude samples are reconstructed if the
    /// GPX had them (Strava / Garmin exports usually do).
    func handleImportResult(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            importGPX(from: url)
        case .failure(let error):
            importMessage = String(localized: "Couldn't open file: \(error.localizedDescription)", bundle: LanguageManager.appBundle)
        }
    }

    /// `.fileImporter` returns a security-scoped URL; the read must be wrapped
    /// in start/stopAccessingSecurityScopedResource. The file is read as a
    /// recorded workout (`GPXImporter.parseWorkout`): one with no timestamps
    /// is refused rather than dated to the moment of import. A GPX whose start time
    /// matches an archived workout (the same file twice, or Emuqu's own
    /// export) is not imported again — the same start-time check the Apple
    /// Health import uses — so it can't count twice in training load. The
    /// reported duration is capped at 48 h like the session's samples, so one
    /// bad timestamp can't print millions of minutes.
    ///
    /// The read, parse and archive write run on a detached task
    /// (`importGPXFile`), not the main actor; only the message lands here.
    private func importGPX(from url: URL) {
        let archive = collector.archive
        let starts = archive.store.entries.filter { $0.sessionType == .workout }.map(\.date)
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                Self.importGPXFile(url, archive: archive, existingStarts: starts)
            }.value
            switch outcome {
            case .duplicate:
                importMessage = String(localized: "This workout is already in your history, so it wasn't imported again.", bundle: LanguageManager.appBundle)
            case .imported(let sport, let dur, let points):
                collector.archiveSignal.notifyChanged()
                importMessage = String(localized: "Imported \(sport.localizedName) (\(dur) min, \(points) GPS points).", bundle: LanguageManager.appBundle)
            case .failed(let reason):
                importMessage = String(localized: "Import failed: \(reason)", bundle: LanguageManager.appBundle)
            }
        }
    }

    /// Reads the security-scoped file, parses it as a recorded workout,
    /// refuses one whose start matches `existingStarts`, and archives the
    /// rest. Off the main actor.
    nonisolated private static func importGPXFile(_ url: URL, archive: SessionArchive, existingStarts: [Date]) -> GPXImportOutcome {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let parsed = try GPXImporter.parseWorkout(data: try GPXImporter.readFile(at: url))
            guard !HealthWorkoutImporter.isAlreadyArchived(start: parsed.startDate, existingStarts: existingStarts) else { return .duplicate }
            _ = try archive.archive(GPXImporter.buildSession(from: parsed))
            let dur = try ImportedWorkoutBuilder.durationSeconds(from: parsed.startDate, to: parsed.endDate) / 60
            return .imported(sport: parsed.sport, minutes: dur, points: parsed.track.count)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Listener for Watch → iOS Save & Done confirmations. The app-level
    /// listener acknowledges the recorder; this one dismisses the iPhone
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

// MARK: - PhaseObservingStateBody
//
// The body wrapper that switches on `recorder.lifecycle.phase`.
//
// WorkoutRecorder and WorkoutLifecycle are both `@Observable`, so the phase
// read is tracked wherever it happens; keeping the switch in this small view
// means a phase flip re-evaluates only this body, not the whole tab.
//
// Generic over the two body builders so the parent's @State + @Environment
// captured by the trailing closures aren't lost (as they would be through
// AnyView).
private struct PhaseObservingStateBody<Recording: View, Default: View>: View {
    let recorder: WorkoutRecorder
    var lifecycle: WorkoutLifecycle
    let recordingBody: (WorkoutRecorder) -> Recording
    let defaultBody: () -> Default

    init(
        recorder: WorkoutRecorder,
        @ViewBuilder recordingBody: @escaping (WorkoutRecorder) -> Recording,
        @ViewBuilder defaultBody: @escaping () -> Default
    ) {
        self.recorder = recorder
        // Observe the lifecycle directly — phase changes will now
        // invalidate this view's body and immediately switch
        // recording/idle.
        lifecycle = recorder.lifecycle
        self.recordingBody = recordingBody
        self.defaultBody = defaultBody
    }

    var body: some View {
        switch lifecycle.phase {
        case .recording, .finalizing:
            recordingBody(recorder)
        case .idle, .finished, .failed:
            defaultBody()
        }
    }
}

// MARK: - Recorder Box
//
// @State requires a parameterless init, but WorkoutRecorder needs a
// RecordingCore. This tiny holder lets the tab bind the recorder once the
// environment is available, while still owning its lifecycle.
@MainActor
/// `final` with a shared
/// instance so the app-level Watch event listeners (registered in
/// `EmuquApp`) and the FitnessTabView both reference the SAME
/// recorder. Tied to the FitnessTabView's lifecycle, the listener would
/// let the Watch's "Start Workout" work only if the user had opened the
/// iPhone Fitness tab at least once in the current app session. The listener
/// mounts at app launch and binds the recorder when a Watch start arrives
/// (`AppLaunchTasks`), so the Watch can start a workout cold.
@Observable
final class RecorderBox {
    var recorder: WorkoutRecorder?
    /// What the recorder it binds is handed.
    private let services: WorkoutServices

    init(services: WorkoutServices) {
        self.services = services
    }

    func bind(core: RecordingCore, conversation: VoiceConversationController) {
        guard recorder == nil else { return }
        recorder = WorkoutRecorder(core: core, conversation: conversation, services: services)
    }
}

/// The newest recent workout with a GPS route, or none, with how many
/// workouts could not be read on the way.
enum LatestRoute {
    /// A route, and how many newer workouts could not be read.
    case found(session: HRVSession, polyline: Data, unreadableNewer: Int)
    /// No readable workout has a route; `unreadable` could not be read.
    case none(unreadable: Int)
}

/// What a GPX import came to, handed from the detached import to the tab.
private enum GPXImportOutcome: Sendable {
    /// A workout with the same start is already archived; nothing was written.
    case duplicate
    case imported(sport: Sport, minutes: Int, points: Int)
    /// The read, parse or archive write threw; the error's description.
    case failed(String)
}

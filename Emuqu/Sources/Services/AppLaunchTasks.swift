import CoreLocation
import HealthKit
import SwiftUI

// App-level background work: the Watch workout-control listeners, deferred
// boot, launch tasks, migrations and the chunked temp-asymmetry rescore.
// `EmuquApp.swift` holds the `App` conformance and its `body`.

/// The services the launch work below uses, handed to `EmuquApp` by the
/// composition root (`AppDependencies.launchServices`). Each is a resolver,
/// not an instance, so a service is built when the work first reaches it, as
/// the root's own accessors are: resolving them with `EmuquApp`'s stored
/// properties would put their initialisers on the path to the first frame.
struct LaunchServices: Sendable {
    let recorderBox: @MainActor @Sendable () -> RecorderBox
    let launchCoordinator: @MainActor @Sendable () -> LaunchCoordinator
    let powerStatePolicy: @MainActor @Sendable () -> PowerStatePolicy
    let trainingMetricsCache: @MainActor @Sendable () -> TrainingMetricsCache
    let morningNotificationScheduler: @MainActor @Sendable () -> MorningNotificationScheduler
    let roadGeocodingService: @MainActor @Sendable () -> RoadGeocodingService
    let savedRouteStore: @MainActor @Sendable () -> SavedRouteStore
    let crashLogManager: @MainActor @Sendable () -> CrashLogManager
    let workoutTrackBackup: @MainActor @Sendable () -> WorkoutTrackBackup
}

extension EmuquApp {

    /// App-level listeners for Watch workout-control notifications: the only
    /// handlers for a Watch start, stop, pause or resume. They operate on the
    /// app's one `RecorderBox` (`launchServices.recorderBox`) so the gestures
    /// work even when the user has never tapped the Fitness tab in this
    /// session.
    @MainActor
    func runAppLevelWatchWorkoutListeners() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.appLevelWatchStartListener() }
            group.addTask { await self.appLevelWatchStopListener() }
            group.addTask { await self.appLevelWatchPauseListener() }
            group.addTask { await self.appLevelWatchResumeListener() }
            group.addTask { await self.appLevelWatchAcknowledgeListener() }
        }
    }

    func appLevelWatchStartListener() async {
        let stream = NotificationCenter.default.notifications(named: .watchRequestedWorkoutStart)
        for await note in stream {
            let sport = Sport(rawValue: (note.userInfo?["sport"] as? String) ?? "run") ?? .run
            startWorkoutFromWatch(sport: sport, targetZone: note.userInfo?["targetZone"] as? Int)
        }
    }

    /// Bind the recorder lazily — the Watch can ask before the phone UI has
    /// ever shown the Record tab. A request that arrives mid-workout is
    /// ignored rather than restarting the session, and so is one from a user
    /// the paywall would stop on the phone: a Watch Start must not record a
    /// workout behind it. The Watch hears that refusal from the bridge handler
    /// (`wireWatchWorkoutStartTrigger` replies `.needsUnlock` before this
    /// notification is ever posted); the guard here only covers access that
    /// ends between that reply and this listener running.
    private func startWorkoutFromWatch(sport: Sport, targetZone: Int?) {
        guard !StoreKitManager.paywallEnabled || hasAccess else {
            debugLog("[App][watch] start workout from Watch refused: no access past the paywall", level: .info)
            return
        }
        let recorderBox = launchServices.recorderBox()
        if recorderBox.recorder == nil {
            recorderBox.bind(core: collector.recordingCore, conversation: voiceChat)
        }
        guard let recorder = recorderBox.recorder else { return }
        switch recorder.lifecycle.phase {
        case .idle, .finished, .failed: break
        case .recording, .finalizing: return
        }
        recorder.targetZone = targetZone
        do {
            try recorder.start(sport: sport, source: .strap, intervalPlan: nil, thresholds: [], route: nil)
        } catch {
            debugLog("[App][watch] start workout from Watch failed: \(error.localizedDescription)", level: .warning)
        }
    }

    @MainActor
    func appLevelWatchStopListener() async {
        let stream = NotificationCenter.default.notifications(named: .watchRequestedWorkoutStop)
        for await note in stream {
            guard let recorder = launchServices.recorderBox().recorder, Self.isRecording(recorder) else { continue }
            let tappedAt = note.userInfo?[WatchConnectivityBridge.stopTappedAtKey] as? Date
            Task { await recorder.stop(requestedStop: tappedAt) }
        }
    }

    /// A Watch stop only applies mid-workout; every other phase ignores it.
    @MainActor
    private static func isRecording(_ recorder: WorkoutRecorder) -> Bool {
        if case .recording = recorder.lifecycle.phase { return true }
        return false
    }

    @MainActor
    func appLevelWatchPauseListener() async {
        let stream = NotificationCenter.default.notifications(named: .watchRequestedWorkoutPause)
        for await note in stream {
            guard let recorder = launchServices.recorderBox().recorder else { continue }
            recorder.pauseFromWatch(tappedAt: note.userInfo?[WatchConnectivityBridge.stopTappedAtKey] as? Date)
        }
    }

    @MainActor
    func appLevelWatchResumeListener() async {
        let stream = NotificationCenter.default.notifications(named: .watchRequestedWorkoutResume)
        for await note in stream {
            guard let recorder = launchServices.recorderBox().recorder else { continue }
            recorder.resumeFromWatch(tappedAt: note.userInfo?[WatchConnectivityBridge.stopTappedAtKey] as? Date)
        }
    }

    @MainActor
    func appLevelWatchAcknowledgeListener() async {
        let stream = NotificationCenter.default.notifications(named: .watchAcknowledgedFinished)
        for await note in stream {
            let tappedAt = note.userInfo?[WatchConnectivityBridge.stopTappedAtKey] as? Date
            launchServices.recorderBox().recorder?.acknowledgeFinishedFromWatch(tappedAt: tappedAt)
        }
    }

    /// Reschedules the daily morning push whenever the settings it reads
    /// change. Restoring settings from iCloud replaces them without going
    /// through the Notifications page, the only screen that reschedules on its
    /// own; `scheduleLaunchHousekeeping` covers the settings the app starts
    /// with.
    @MainActor
    func rescheduleMorningPushOnSettingsChange() async {
        var scheduled = Self.morningPushInputs(settingsManager.settings)
        let stream = NotificationCenter.default.notifications(named: .flowRecoverySettingsChanged)
        for await _ in stream {
            let current = Self.morningPushInputs(settingsManager.settings)
            guard current != scheduled else { continue }
            scheduled = current
            await launchServices.morningNotificationScheduler().rescheduleIfNeeded()
        }
    }

    /// The settings `MorningNotificationScheduler.rescheduleIfNeeded` reads.
    private struct MorningPushInputs: Equatable {
        let enabled: Bool
        let fixedTime: Date
    }

    private static func morningPushInputs(_ settings: UserSettings) -> MorningPushInputs {
        MorningPushInputs(enabled: settings.dailyReportEnabled, fixedTime: settings.dailyReportFixedTime)
    }

    /// Fire the deferred boot() methods on the heavy singletons, each timed so a
    /// slow one is named in the log. Extracted from the root `.task` closure to
    /// keep that closure small enough for the Swift type-checker.
    @MainActor
    func runDeferredBoot() {
        let bootStart = Date()
        timedBoot("watchBridge") { watchBridge.boot() }
        timedBoot("collector") { collector.boot() }
        timedBoot("syncManager") { syncManager.boot() }
        timedBoot("storeKitManager") { storeKitManager.boot() }
        timedBoot("voiceChat") { voiceChat.boot() }
        let totalMs = Int(Date().timeIntervalSince(bootStart) * 1000)
        debugLog("[App][launch] boot sequence total: \(totalMs)ms", level: .info)
    }

    func timedBoot(_ label: String, _ work: () -> Void) {
        let t = Date()
        work()
        let ms = Int(Date().timeIntervalSince(t) * 1000)
        if ms > 50 { debugLog("[App][launch] boot \(label): \(ms)ms", level: .info) }
    }

    /// Under `-UITests-SeedArchive` (Debug only) one scored night is archived
    /// before the first screen, and under `-UITests-SeedWorkout` one run; a
    /// no-op otherwise.
    private func seedArchiveForUITests() async {
        #if DEBUG
            await UITestArchiveSeed.plantIfRequested(into: collector)
            UITestWorkoutSeed.plantIfRequested(into: collector)
        #endif
    }

    /// Body for the root `.task` modifier. A function of its own so the `body` Scene
    /// expression stays simple enough for the type-checker (SwiftUI body
    /// expressions get expensive to type-check fast as they grow).
    ///
    /// Both paths reach `isLoading = false` synchronously after the one await
    /// (the UI-test seed), and the root view never shows a splash (see
    /// `EmuquApp.rootTabView`), so there is no launch-hang timeout to arm.
    func runLaunchTask() async {
        await seedArchiveForUITests()
        let acceptedDisclaimer = settingsManager.hasAcceptedDisclaimer
        NSLog("[App][launch] root .task fired (hasAcceptedDisclaimer=\(acceptedDisclaimer))")
        debugLog("[App][launch] root .task fired, isLoading=\(isLoading), hasAcceptedDisclaimer=\(acceptedDisclaimer)", level: .info)
        guard acceptedDisclaimer else {
            // Show disclaimer immediately — no data loading until accepted.
            NSLog("[App][launch] new install path — flipping isLoading=false, presenting disclaimer")
            debugLog("[App][launch] new install — flipping isLoading=false and presenting disclaimer", level: .info)
            isLoading = false
            activeModal = .disclaimer
            return
        }
        NSLog("[App][launch] returning user — calling loadDataAndContinue()")
        debugLog("[App][launch] returning user — calling loadDataAndContinue()", level: .info)
        loadDataAndContinue()
    }

    /// Refresh purchase entitlements without blocking launch.
    ///
    /// If the cached state was stale — family sharing granted, a trial expired
    /// in the background — the observable flips on `StoreKitManager` fire view
    /// updates and the scene re-evaluates the modal gate on the fly. Also run
    /// on each return to the foreground (`EmuquApp.handleScenePhaseChange`).
    func refreshPurchaseEntitlementsInBackground() {
        Task(priority: .userInitiated) {
            await storeKitManager.refreshStatus()
            await MainActor.run { presentPaywallIfNowRequired() }
        }
    }

    /// Re-check gating in case the refresh changed something.
    ///
    /// On every route in, not the purchase flag alone: that flag starts each
    /// launch from the last real purchase, so a trial, beta or developer user
    /// met the paywall whenever a refresh finished after a newer one began.
    /// Not while the launch holds the paywall for an interrupted recording:
    /// a cover over that alert would drop it.
    @MainActor
    private func presentPaywallIfNowRequired() {
        guard StoreKitManager.paywallEnabled, !storeKitManager.hasActiveAccess,
              settingsManager.settings.hasCompletedOnboarding,
              activeModal == nil, !paywallHeldForRecovery
        else { return }
        activeModal = .paywall
    }

    /// The launch paywall held for an interrupted recording, once that
    /// recording has been offered and answered (or there was none): the gate
    /// is read again, so access gained meanwhile lets the user straight in.
    func presentHeldPaywall() {
        guard paywallHeldForRecovery, interruptedSessionAlert == nil, recoveryResultMessage == nil else { return }
        paywallHeldForRecovery = false
        guard activeModal == nil else { return }
        activeModal = paywallModal()
    }

    /// Ensure HealthKit authorization has been requested, off the launch path.
    ///
    /// A no-op for returning users who already granted permission, and launch is
    /// never blocked on it — missing authorization degrades to an empty sleep
    /// card rather than stopping the app from opening.
    ///
    /// Skipped entirely when onboarding is about to present.
    /// `OnboardingView` fires its own `requestAuthorization` in `.task`, and
    /// firing both within milliseconds races the system permission prompt: iOS
    /// times it out and the user can grant nothing at all on first install. The
    /// guard in `HealthKitManager` is a backstop; not double-firing is what
    /// prevents the race.
    ///
    /// A long settle delay does not help: on older hardware doing CloudKit
    /// sync-state load, archive migrations and sleep queries at once, the
    /// prompt arrives after iOS has already deprioritized it. So: a short
    /// 200 ms delay — enough for the splash and first frame to commit — plus
    /// one retry on "Authorization session timed out" after 1.5 s.
    /// The retry is the part that matters: the first attempt almost always
    /// fires while iOS is busy, and the second lands cleanly.
    /// Not after "Skip for now" on onboarding's Apple Health page. That
    /// choice lasts across launches, so the Health sheet never appears with
    /// no context. Access is then asked
    /// for only from something the user taps: the dashboard's Get started
    /// row, Settings → Wearables, or Settings → Permissions.
    private func requestHealthKitAuthorizationIfOnboarded() {
        guard settingsManager.settings.hasCompletedOnboarding else { return }
        guard !collector.healthKit.authorization.isAccessSkipped else { return }
        Task(priority: .userInitiated) {
            await sleepQuietly(200_000_000, context: "requestHealthKitAuthorizationIfOnboarded")
            guard collector.healthKit.isHealthKitAvailable else { return }
            await requestHealthKitAuthorizationWithRetry(collector: collector)
        }
    }

    /// Pre-fetch road context at launch so the first
    /// workout tap doesn't have to wait for the geocoding pipeline.
    ///
    /// At workout start the first GPS fix can take 20–30 s on a cold
    /// daemon, then the tile-search + CLGeocoder + cross-street pipeline
    /// adds another 10–15 s of staged timeouts before `current` is
    /// populated. Doing that work in a delayed Task here means by the time the user is
    /// ready to start a walk, the geocoding service's `current`
    /// already holds a fresh `RoadContext` and the workout ticker's
    /// first `refreshIfNeeded` no-ops on the time/movement gate.
    private func prewarmRoadContext(powerMultiplier: Double) {
        Task(priority: .utility) {
            await sleepQuietly(UInt64(4_000_000_000 * powerMultiplier), context: "prewarmRoadContext")
            guard await shouldPrewarmRoadContext() else { return }
            NSLog("[App][bg] road context prewarm — start")
            let settingsManager = settingsManager
            await Self.fetchRoadContext(geocoding: launchServices.roadGeocodingService) {
                settingsManager.settings.enableAIAssistant && !PurgeGate.isPurging
            }
        }
    }

    /// Gated on `enableAIAssistant`. The road context
    /// is consumed ONLY by the AI coach (so it can say "you're on
    /// Cedar Ln" instead of speaking raw lat/lon). With the
    /// assistant disabled, every byte of the geocoding pipeline
    /// is wasted work — no caller reads `.current`. User direction:
    /// "this shouldn't run unless the AI is turned on. and then
    /// only as a warm up behind the introduction on another thread."
    ///
    /// Also gated on auth: a silent no-op if location permission isn't
    /// granted (we don't prompt at launch for this — the workout start path
    /// remains the user-facing auth ask).
    ///
    /// Skipped when we already have a recent fix.
    /// The geocoding service's `current` survives across foregrounds; if
    /// it was populated less than 15 min ago we don't need a fresh
    /// CoreLocation cold-start (which takes 8–25 s on a stale GPS daemon).
    /// The on-demand `refreshIfNeeded`
    /// path picks up a fresher fix when the user actually does something that
    /// needs it.
    private func shouldPrewarmRoadContext() async -> Bool {
        guard settingsManager.settings.enableAIAssistant else {
            NSLog("[App][bg] road context prewarm — skipped (AI assistant disabled)")
            return false
        }
        let geocoding = launchServices.roadGeocodingService
        let status = CLLocationManager().authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways else {
            NSLog("[App][bg] road context prewarm — skipped (location not authorized)")
            return false
        }
        if let cached = await MainActor.run(body: { geocoding().current }),
           Date().timeIntervalSince(cached.observedAt) < 900 {
            NSLog("[App][bg] road context prewarm — skipped (cache fresh \(Int(Date().timeIntervalSince(cached.observedAt)))s ago)")
            return false
        }
        return true
    }

    /// The timeout is 8 s, deliberately short.
    /// Background `.utility` priority means a longer timeout
    /// doesn't visibly block the user, but it does keep
    /// CoreLocation warm + drains battery for a feature the
    /// user may not invoke this launch. 8 s is enough to
    /// succeed on a cellular-cached fix (~1–3 s typical);
    /// beyond that we accept the miss and let the on-demand
    /// refresh path populate the cache later. Failures here
    /// are non-fatal — the AI just doesn't pre-know the
    /// user's street. `geocoding` is the service the location is handed to.
    /// `stillWanted` is read again once the fix arrives: the assistant can be
    /// switched off, or Delete All My Data begin, during the wait, and then
    /// the position is not sent to the geocoder.
    /// Hands `location` to the geocoder when `stillWanted` still holds;
    /// whether it did.
    @MainActor
    private static func prewarm(
        _ geocoding: @MainActor @Sendable () -> RoadGeocodingService, at location: CLLocation, ifStill stillWanted: @MainActor @Sendable () -> Bool
    ) -> Bool {
        guard stillWanted() else { return false }
        geocoding().prewarm(at: location)
        return true
    }

    private static func fetchRoadContext(
        geocoding: @MainActor @Sendable () -> RoadGeocodingService, stillWanted: @MainActor @Sendable () -> Bool
    ) async {
        do {
            let location = try await LocationFinder.detachedFirstUsableLocation(timeoutSec: 8)
            // `prewarm` is @MainActor-isolated but not `async`; the
            // implicit actor hop is enough — no explicit `await` needed.
            let sent = prewarm(geocoding, at: location, ifStill: stillWanted)
            guard sent else { return NSLog("[App][bg] road context prewarm — skipped (assistant switched off or data deleted meanwhile)") }
            NSLog("[App][bg] road context prewarm — done")
        } catch {
            NSLog("[App][bg] road context prewarm — failed: \(error)")
        }
    }

    /// Pre-warm the workout-start haptics a couple of seconds after launch,
    /// so the first Start tap doesn't pay the Taptic Engine's cold start.
    ///
    /// Launch touches no audio: it neither activates the audio session nor
    /// speaks. The one speech cost that would land on the first Start tap,
    /// enumerating the installed voices, is paid off the main actor by
    /// `WorkoutStartCue.prewarm(forLanguage:)` (see
    /// `EmuquApp.prewarmSpeechVoices`). Each spoken cue activates the session
    /// for itself, off the main actor, only while it speaks.
    private func prewarmWorkoutStartHaptics(powerMultiplier: Double) {
        Task(priority: .utility) {
            await sleepQuietly(UInt64(2_000_000_000 * powerMultiplier), context: "prewarmWorkoutStartHaptics")
            await Self.prepareHaptics()
            NSLog("[App][bg] workout-start haptics pre-warm — done")
        }
    }

    /// Pre-warm the Taptic Engine. `UINotificationFeedbackGenerator` and
    /// `UIImpactFeedbackGenerator` need a `.prepare()` call to spin up the
    /// haptic hardware; cold-fire on the start path costs 100–400 ms even on
    /// fast devices and can take seconds on older hardware in Low Power
    /// Mode. The generators are statics
    /// on `WorkoutStartCue`, so the same warmed instances are reused at
    /// workout-start time.
    private static func prepareHaptics() async {
        await MainActor.run {
            WorkoutStartCue.notificationFeedback.prepare()
            WorkoutStartCue.impactFeedback.prepare()
        }
    }

    /// Launch housekeeping is ordered by LaunchCoordinator (phase-gated,
    /// QoS-correct, bounded) instead of hand-tuned sleep delays. In Low Power
    /// Mode the two prewarms wait `launchDelayMultiplier` times longer and the
    /// workout-load backfill and temp-asymmetry rescore are skipped; the
    /// migrations and the iCloud sync still run. `shouldSkipPeriodicRefresh`
    /// is only logged here.
    private func scheduleLaunchHousekeeping() {
        launchServices.trainingMetricsCache().configure(training: collector.healthKit.training)
        let powerPolicy = launchServices.powerStatePolicy()
        let powerMultiplier = powerPolicy.launchDelayMultiplier
        let skipPeriodic = powerPolicy.shouldSkipPeriodicRefresh
        if powerMultiplier > 1.0 {
            NSLog("[App][bg] Low Power Mode — delays ×\(powerMultiplier), periodic refresh \(skipPeriodic ? "SKIPPED" : "kept")")
        }
        let lowPower = powerMultiplier > 1.0
        launchServices.launchCoordinator().begin()
        scheduleMigrationJobs(lowPower: lowPower)
        prewarmRoadContext(powerMultiplier: powerMultiplier)
        prewarmWorkoutStartHaptics(powerMultiplier: powerMultiplier)
        scheduleSyncThenTrainingJobs(lowPower: lowPower)
        Task { await launchServices.morningNotificationScheduler().rescheduleIfNeeded() }
    }

    /// Archive migrations, in the launch coordinator's housekeeping phase —
    /// after the dashboard's first load lands (or its 6 s ceiling), at
    /// background priority. These walk every archived session and may rewrite
    /// metadata, so they wait for the dashboard to render first. The
    /// file-protection walk leads them for the same reason. Always runs (not
    /// periodic — they self-terminate via UserDefaults flag). The one-shot
    /// session-data repairs that follow are each gated by a UserDefaults flag
    /// after a successful run. The 90-day Trash retention runs after the
    /// iCloud sync (`trashExpiryWork`).
    private func scheduleMigrationJobs(lowPower: Bool) {
        // Sendable locals for the detached launch jobs (avoid capturing the
        // non-Sendable App `self`).
        let archiveRef = collector.archive
        let coord = launchServices.launchCoordinator()
        coord.run(phase: .housekeeping, priority: .background, skipInLowPower: false, lowPower: lowPower) {
            NSLog("[App][bg] archive migrations — start")
            archiveRef.state.upgradeExistingFileProtection()
            archiveRef.migrations.runDeferredMigrations()
            NSLog("[App][bg] archive migrations — done")
        }
        let reanalysisJob = reanalysis
        coord.run(phase: .housekeeping, priority: .background, skipInLowPower: false, lowPower: lowPower) {
            NSLog("[App][bg] session migrations — start")
            await reanalysisJob.runDeferredSessionMigrationsIfNeeded()
            NSLog("[App][bg] session migrations — done")
        }
        scheduleBackupReconcile(coord: coord, archive: archiveRef, backup: collector.rawBackup, lowPower: lowPower)
    }

    /// Correct backups still flagged unarchived whose session the archive
    /// already holds.
    ///
    /// The flag is set on each successful archive path, so it is right for
    /// anything that completed in one go and wrong for anything that reached
    /// the archive another way — a CloudKit pull, a launch recovery, a merge
    /// under a different session id. Those entries stay flagged forever, and
    /// the Data settings page renders them as a red "Unarchived recordings"
    /// count for a user whose data is safely archived.
    ///
    /// Housekeeping, not launch-critical: the count is a diagnostic, and being
    /// right one second later costs nothing.
    ///
    /// The same job then removes the backups older than 90 days whose beats
    /// their archived night verifiably holds (`RawBackupRetention`), off the
    /// main actor: without it the backups grow by a night's beats every night.
    private func scheduleBackupReconcile(
        coord: LaunchCoordinator, archive: SessionArchive, backup: RawRRBackup, lowPower: Bool
    ) {
        coord.run(phase: .housekeeping, priority: .background, skipInLowPower: false, lowPower: lowPower) {
            let corrected = backup.reconcileArchived(against: Set(archive.store.entries.map(\.sessionId)))
            if corrected > 0 { NSLog("[App][bg] backup reconcile — %d backup(s) were already archived", corrected) }
            let purged = RawBackupRetention(archive: archive, rawBackup: backup).purgeCoveredBackups()
            if purged > 0 { NSLog("[App][bg] backup retention — %d old backup(s) the archive holds were removed", purged) }
        }
    }

    /// The iCloud sync, then the workout-load backfill, then the
    /// temp-asymmetry rescore, as ONE housekeeping job holding one of the
    /// launch coordinator's two concurrency slots (the archive migrations
    /// take the other). As separate jobs, the rescore (minutes of CPU) and
    /// the backfill (which awaits the 400-day historical series) could take
    /// both slots first and hold back for minutes the sync that has to run at
    /// launch to heal a broken zone. The Trash expiry is armed after the sync
    /// (`trashExpiryWork`). In Low Power Mode only the sync and the expiry
    /// run.
    private func scheduleSyncThenTrainingJobs(lowPower: Bool) {
        let sync = launchSyncWork()
        let expireTrash = trashExpiryWork()
        let backfill = workoutLoadBackfillWork()
        let rescore = tempAsymmetryRescoreWork()
        launchServices.launchCoordinator().run(
            phase: .housekeeping, priority: .background, skipInLowPower: false, lowPower: lowPower
        ) {
            await sync?()
            await expireTrash()
            guard !lowPower else { return }
            await backfill()
            await rescore?()
        }
    }

    /// The 90-day Trash retention: each expired deleted session is
    /// permanently deleted (`SessionRecoveryCoordinator.permanentlyDeleteExpired`,
    /// which skips one restored or being restored since the list was made:
    /// its breadcrumb route, trashed file, raw backup here and in iCloud, and
    /// its HRV in Apple Health; the deletion mark once iCloud has confirmed
    /// it). A pull brings in a session another device restored from its
    /// Trash, so the expiry runs once a pull of this launch has read iCloud
    /// with no error, the launch sync's or a later one's, leaving what a
    /// record it could not read may restore, or at once when iCloud cannot
    /// hold such a restore
    /// (`SessionRecoveryCoordinator.expireTrashOnceICloudIsRead`). Armed
    /// after the launch sync, which usually makes that pull.
    private func trashExpiryWork() -> @Sendable () async -> Void {
        let collectorJob = collector
        return {
            NSLog("[App][bg] Trash expiry — armed")
            await collectorJob.recovery.expireTrashOnceICloudIsRead()
        }
    }

    /// Retroactive route-history TRIMP backfill, LPM-gated by its caller: in
    /// Low Power Mode on older hardware the archive scan + FTP estimate
    /// add a multi-second launch stall. Both are one-shot, self-throttled tasks — they
    /// can wait for a launch when the user isn't actively
    /// conserving battery.
    ///
    /// It also refreshes the training-metrics cache once the backfill has
    /// written its loads, so that refresh is likewise SKIPPED in Low Power
    /// Mode — the dashboard shows stale-but-valid cached metrics and the user
    /// can pull-to-refresh for fresh ones.
    private func workoutLoadBackfillWork() -> @Sendable () async -> Void {
        let archiveForBackfill = collector.archive
        let services = launchServices
        return {
            NSLog("[App][bg] workout load backfill — start")
            await WorkoutLoadBackfill.runIfNeeded(
                archive: archiveForBackfill,
                savedRouteStore: services.savedRouteStore()
            )
            await MainActor.run {
                FTPAutoEstimator.recomputeIfNeeded(archive: archiveForBackfill)
            }
            await services.trainingMetricsCache().refresh()
            // Wait for the 400-day historical Banister series
            // HERE, in background, so the first AI send doesn't have to.
            await services.trainingMetricsCache().awaitHistoricalSeries()
            NSLog("[App][bg] workout load backfill — done")
        }
    }

    /// Temp-asymmetry score-rescore migration; nil once it has completed.
    /// Two design points:
    ///   1. LPM gate (applied by the caller). Reanalyzing every session at
    ///      launch is the single biggest perf hit on older hardware; skip it
    ///      entirely when the user is conserving battery.
    ///   2. Cursor. On a 36-session archive × ~29 K beats each the
    ///      migration is 2–4 minutes of heavy CPU, and the app is
    ///      often suspended or killed before it finishes. Without a
    ///      cursor `hasFixedTempAsymmetry` never flips and every
    ///      launch restarts from session 0. So: persist a cursor of
    ///      processed UUIDs after each session, and flip the done
    ///      flag only when every session in the current archive is
    ///      covered. Crash-safe across launches.
    private func tempAsymmetryRescoreWork() -> (@Sendable () async -> Void)? {
        guard !settingsManager.settings.hasFixedTempAsymmetry else { return nil }
        let reanalysisJob = reanalysis
        let settingsJob = settingsManager
        return {
            NSLog("[App][bg] temp-asymmetry rescore — start")
            let result = await Self.runTempAsymmetryRescoreChunk(reanalysis: reanalysisJob)
            NSLog("[App][bg] temp-asymmetry rescore — processed=\(result.processed) totalDone=\(result.totalDone)/\(result.total) complete=\(result.complete)")
            guard result.complete else { return }
            await MainActor.run {
                settingsJob.settings.hasFixedTempAsymmetry = true
            }
        }
    }

    /// The launch iCloud sync; nil before onboarding is finished. NEVER
    /// skipped in Low Power Mode, and it has no delay of its own: it waits
    /// only on the coordinator's housekeeping gate (dashboard ready, or 6 s).
    /// Reason: a missing CloudKit zone makes every sync cycle fail with
    /// "Zone does not exist" for each pending session, hammering CPU +
    /// battery. The sync that finds it gone
    /// (`CloudAccountGuard.zoneWasDeleted`) needs to actually RUN to stop
    /// sync and say why. If we skip sync entirely in LPM, the failures
    /// repeat forever and the app stays slow forever.
    ///
    /// Not before onboarding is finished: the Backup page is where the user
    /// says whether to sync, and a reinstall would pull its old sessions
    /// down before they reached it. Finishing onboarding runs the sync instead.
    private func launchSyncWork() -> (@Sendable () async -> Void)? {
        let syncManagerJob = syncManager
        guard settingsManager.settings.hasCompletedOnboarding else {
            NSLog("[App][bg] iCloud sync — waits for onboarding")
            return nil
        }
        return {
            NSLog("[App][bg] iCloud sync — start")
            await syncManagerJob.performFullSyncIfNeeded(minInterval: CloudSyncConstants.launchFullSyncMinInterval)
            NSLog("[App][bg] iCloud sync — done")
        }
    }

    /// Load archived sessions and present onboarding if needed, then start iCloud sync.
    /// Called either directly (returning user) or after disclaimer acceptance (new user).
    ///
    /// Launch never waits on `storeKitManager.refreshStatus()` (a StoreKit
    /// `currentEntitlements` network round-trip, 1–3 s on a cold cell) or on
    /// `healthKit.requestAuthorization`: the dashboard appears immediately
    /// using the cached purchase state from last launch, the refresh runs as
    /// a background task, and the paywall gate re-evaluates when it
    /// completes.
    ///
    /// The launch housekeeping it schedules is staggered + delayed so the UI
    /// can render and become responsive before heavy I/O kicks in. Fired
    /// all at once (on an iPhone 11 with 20 pending CloudKit sessions, say),
    /// it leaves the app unresponsive for many seconds.
    ///
    /// Low Power Mode awareness: in LPM the prewarm delays are multiplied by
    /// `launchDelayMultiplier`, and the workout-load backfill (with its
    /// training-metrics refresh) and the temp-asymmetry rescore are skipped.
    /// These housekeeping tasks drain the battery whenever the app is in
    /// the foreground, even with no session active. The archive migrations and the iCloud sync still run once
    /// (see `launchSyncWork`).
    func loadDataAndContinue() {
        NSLog("[App][launch] loadDataAndContinue() entered (dataLoaded=\(dataLoaded))")
        debugLog("[App][launch] loadDataAndContinue() entered, dataLoaded=\(dataLoaded)", level: .info)
        guard !dataLoaded else {
            debugLog("[App][launch] loadDataAndContinue() skipped — already loaded", level: .info)
            return
        }
        dataLoaded = true
        // Flip the launch screen off FIRST, synchronously, using the
        // already-persisted purchase state and settings. The dashboard
        // renders whatever data it already has cached while background
        // tasks finish their network / HealthKit chores.
        NSLog("[App][launch] loadDataAndContinue — flipping isLoading=false")
        debugLog("[App][launch] flipping isLoading=false (hasCompletedOnboarding=\(settingsManager.settings.hasCompletedOnboarding), isPurchased=\(storeKitManager.isPurchased))", level: .info)
        isLoading = false
        prepareEntitlementGate()
        presentLaunchModal()
        NSLog("[App][launch] loadDataAndContinue — exit (activeModal=\(activeModal.map { String(describing: $0.id) } ?? "nil"))")
        refreshPurchaseEntitlementsInBackground()
        requestHealthKitAuthorizationIfOnboarded()
        scheduleLaunchHousekeeping()
    }

    /// When the paywall is on, the gate routes to it only when
    /// every bypass has been exhausted: an actual purchase, a grandfathered
    /// beta tester, a developer install, a monthly subscription, or a free
    /// trial an earlier build started that is still running. See
    /// `StoreKitManager.paywallEnabled`.
    ///
    /// This promotes the durable entitlement anchor into its fast tier BEFORE
    /// the gate reads it. `loadDataAndContinue` is reached from the FIRST
    /// `.task` on the root view, whereas the anchor is otherwise reconciled in
    /// `runDeferredBoot()` → `storeKitManager.boot()`, which is the SECOND. A
    /// beta tester who has reinstalled, or restored onto a new phone, carries
    /// their status only in the synchronizable keychain at this point — so
    /// without the promotion the gate would read an empty UserDefaults cache
    /// and show them a paywall before boot ever ran. The history check below
    /// does it: `grandfatherExistingUserIfNeeded` → `recordHistoryCheck`
    /// resolves every tier on each non-Debug launch, and a Debug build is a
    /// developer install with access regardless. The legacy TestFlight flag
    /// is carried across for the same reason.
    ///
    /// Nothing is started here. Guideline 3.1.2 wants the user told the free
    /// month, the price after it and the renewal before a subscription
    /// begins, so it starts only from the paywall. A user who has onboarded
    /// and has no other route in therefore meets the paywall at launch: the
    /// monthly subscription with its free month, or the lifetime unlock.
    private func prepareEntitlementGate() {
        let gateNow = Date()
        storeKitManager.migrateLegacyTestFlightFlag(now: gateNow)
        let archive = collector.archive
        let hasHistory: Bool? = archive.hasCompleteIndex ? !archive.store.entries.isEmpty : nil
        storeKitManager.grandfatherExistingUserIfNeeded(hasHistory: hasHistory, now: gateNow)
        NSLog("[App][launch] access check: paywallEnabled=\(StoreKitManager.paywallEnabled) isPurchased=\(storeKitManager.isPurchased) trialDaysRemaining=\(settingsManager.trialDaysRemaining)")
    }

    /// Onboarding, then the paywall, then the trial reminder, then the
    /// one-time score-architecture disclosure — first gate that applies wins.
    /// The paywall waits for the interrupted-recording check: a recording a
    /// crash interrupted is the user's own data, offered (to save, not to
    /// resume) before the gate, which follows once that is answered
    /// (`presentHeldPaywall`).
    ///
    /// The score-architecture disclosure fires after the
    /// onboarding/paywall/trial gates are satisfied so a brand-new user never
    /// sees it (their first score is computed under the new architecture
    /// directly — onboarding completion sets the ack flag).
    private func presentLaunchModal() {
        guard settingsManager.settings.hasCompletedOnboarding else {
            debugLog("[App][launch] presenting onboarding modal", level: .info)
            activeModal = .onboarding
            return
        }
        if let gated = paywallModal() {
            presentGate(gated)
            return
        }
        if !settingsManager.settings.hasAcknowledgedScoreArchitectureChange {
            debugLog("[App][launch] presenting score-architecture change disclosure", level: .info)
            activeModal = .scoreArchitectureChange
        } else {
            debugLog("[App][launch] no modal needed — checking for interrupted session", level: .info)
        }
        checkForInterruptedSession()
    }

    /// `gated` now, or, for the paywall, once an interrupted recording has
    /// been offered and answered (`presentHeldPaywall`).
    private func presentGate(_ gated: LaunchModal) {
        guard PaywallGatePolicy.waitsForInterruptedRecording(gated) else {
            activeModal = gated
            return
        }
        paywallHeldForRecovery = true
        checkForInterruptedSession()
    }

    /// The paywall itself, or the once-a-day trial reminder — nil when the
    /// user is past both gates.
    ///
    /// `-UITests-ForcePaywall` overrides the ship kill switch as well as the
    /// entitlement. Overriding only the entitlement leaves the guard below as
    /// the first thing the gate hits, so with `paywallEnabled` off the screen
    /// becomes unreachable and its three UI tests fail on a product decision
    /// rather than a regression. The paywall is
    /// code that ships in the binary and will be switched on; it has to stay
    /// provable while it is off. The argument is compiled out of Release.
    private func paywallModal() -> LaunchModal? {
        guard StoreKitManager.paywallEnabled || UITestLaunchArguments.forcesPaywall else { return nil }
        let modal = PaywallGatePolicy.launchModal(
            hasAccess: hasAccess,
            hasPermanentAccess: storeKitManager.hasPermanentAccess,
            isInTrial: settingsManager.isInTrialPeriod,
            trialDaysRemaining: settingsManager.trialDaysRemaining,
            reminderShownToday: settingsManager.hasShownTrialReminderToday)
        switch modal {
        case .paywall:
            debugLog("[App][launch] presenting paywall modal (no purchase, not a beta tester, not in trial)", level: .info)
        case .trialReminder:
            debugLog("[App][launch] presenting trial reminder modal", level: .info)
        default:
            break
        }
        return modal
    }

    /// Every way past the paywall: a purchase, a grandfathered
    /// beta tester, a developer install, or an active trial. Also read by
    /// `startWorkoutFromWatch`, which ignores a Watch Start without it (and
    /// only logs why; the Watch is not told).
    var hasAccess: Bool {
        if UITestLaunchArguments.forcesPaywall { return false }
        return storeKitManager.isPurchased
            || StoreKitManager.isGrandfatheredBetaTester
            || StoreKitManager.isDeveloperInstall
            || settingsManager.isInTrialPeriod
    }

    /// The sleep observer starts at launch, not only
    /// during an active overnight recording. Without this, an Apple
    /// Watch sync while the app is open (but no recording running)
    /// never bumps `sleepDataVersion`, so the morning sleep does not
    /// auto-update until the user opens the Sleep section and taps
    /// "Refresh". Combined with the scenePhase-active re-pull in
    /// MainTabView, the morning sleep self-corrects. The vitals observer
    /// starts with it, for the same reason: the Watch writes a night's
    /// vitals hours after wake, whether or not the night was streamed.
    ///
    /// The observer is started before the authorization request as well as
    /// after it. When a release adds read types, the request waits for a
    /// permission sheet — which a background launch cannot show — so an
    /// observer started only once the request returns never starts in that
    /// process. Sleep read access granted earlier is unaffected by the new
    /// types, and the restart after a successful request picks up anything the
    /// sheet grants.
    func requestHealthKitAuthorizationWithRetry(collector: RRCollector) async {
        collector.healthKit.writes.startObservingSleepData(morningNotifications: launchServices.morningNotificationScheduler())
        collector.healthKit.vitals.startObservingVitalsData()
        for attempt in 1 ... 2 {
            if await authorizeHealthKitOnce(collector: collector, attempt: attempt) { return }
            await sleepQuietly(1_500_000_000, context: "requestHealthKitAuthorizationWithRetry")
        }
    }

    /// True when the loop should stop — either authorization returned, or the
    /// failure isn't a retryable timeout.
    private func authorizeHealthKitOnce(collector: RRCollector, attempt: Int) async -> Bool {
        NSLog("[App][hk] requesting authorization (attempt \(attempt))")
        do {
            try await collector.healthKit.authorization.requestAuthorization()
            NSLog("[App][hk] authorization request returned (attempt \(attempt))")
            collector.healthKit.writes.startObservingSleepData(morningNotifications: launchServices.morningNotificationScheduler())
            collector.healthKit.vitals.startObservingVitalsData()
            return true
        } catch {
            return !Self.isRetryableAuthTimeout(error, attempt: attempt)
        }
    }

    /// A HealthKit error that may pass on a second attempt — chiefly the
    /// iOS-internal "Authorization session timed out" — gets one retry. The
    /// check is on the error code, not its message, which is localized on a
    /// non-English device. Codes that say the answer will not change
    /// (unavailable, restricted, denied, cancelled, bad argument, guest mode)
    /// are terminal for this launch.
    private static func isRetryableAuthTimeout(_ error: Error, attempt: Int) -> Bool {
        let nsError = error as NSError
        let isTimeout = nsError.domain == HKErrorDomain
            && !terminalAuthErrorCodes.contains(nsError.code)
        NSLog("[App][hk] authorization request failed on attempt \(attempt): \(error.localizedDescription)")
        debugLog("[App] HealthKit authorization request failed (attempt \(attempt)): \(error)", level: .warning)
        return isTimeout && attempt < 2
    }

    private static let terminalAuthErrorCodes: Set<Int> = [
        HKError.Code.errorHealthDataUnavailable.rawValue,
        HKError.Code.errorHealthDataRestricted.rawValue,
        HKError.Code.errorInvalidArgument.rawValue,
        HKError.Code.errorAuthorizationDenied.rawValue,
        HKError.Code.errorUserCanceled.rawValue,
        HKError.Code.errorRequiredAuthorizationDenied.rawValue
    ]

    // MARK: - Temp-asymmetry rescore (cursor)
    //
    // There is deliberately no per-launch session ceiling. The cursor
    // saves after EVERY session, so a launch that is suspended or killed
    // mid-run never loses more than one session's work. The walk runs
    // until all sessions are migrated (it also stops if its task is ever
    // cancelled, though the launch coordinator does not cancel it).
    // The number below is the LOG-cadence chunk — how often we
    // emit a progress line — not a per-launch ceiling.
    private static let tempAsymmetryLogEvery: Int = 5

    /// UserDefaults key for the JSON-encoded list of session UUIDs
    /// already processed by the temp-asymmetry rescore migration.
    /// Persisting the cursor across launches is what makes the
    /// migration crash-safe — the app can be suspended or killed at any
    /// time and progress is preserved.
    private static let tempAsymmetryCursorKey = "FlowRecovery.tempAsymmetryRescore.processedIds"

    /// UserDefaults key for how many launches each session has failed the
    /// rescore on (read or reanalysis failure), as `[uuidString: count]`.
    private static let tempAsymmetryFailuresKey = "FlowRecovery.tempAsymmetryRescore.failedAttempts"

    /// Launches a session may fail the rescore on before it is given up on
    /// and left for Archive Diagnostics. A transient failure (a background
    /// launch while protected data is unavailable) clears on a later launch.
    private static let tempAsymmetryMaxAttempts = 3

    /// One chunk's worth of rescore progress. `complete` is true once every
    /// archived session has been visited, which retires the cursor.
    struct RescoreChunk {
        let processed: Int
        let totalDone: Int
        let total: Int
        let complete: Bool
    }

    /// Run the temp-asymmetry rescore over every session not yet in the
    /// cursor. `processed` is how many this run touched, `totalDone` the
    /// cumulative count, `total` the archive size at run start, and
    /// `complete` true when every session in the current archive is covered
    /// (the caller then flips `hasFixedTempAsymmetry`). The cursor is
    /// persisted after EACH session, and a periodic progress line lets a
    /// debug-log export show motion.
    private static func runTempAsymmetryRescoreChunk(
        reanalysis: SessionReanalysisCoordinator
    ) async -> RescoreChunk {
        // Load the cursor (set of UUIDs already rescored).
        var processed = Self.loadTempAsymmetryCursor()
        // Snapshot the archive entries (newest-first by default).
        // Iterating newest-first means the dashboard-visible session
        // gets rescored FIRST, so even if the run is cut short,
        // the user's currently-displayed score is the corrected one.
        let (allEntries, indexComplete) = await MainActor.run {
            (reanalysis.archive.store.entries, reanalysis.archive.hasCompleteIndex)
        }
        let unprocessed = allEntries.filter { !processed.contains($0.sessionId) }
        // An index that did not load lists no sessions: nothing visited is
        // not every session covered.
        guard !unprocessed.isEmpty else {
            return RescoreChunk(processed: 0, totalDone: processed.count, total: allEntries.count, complete: indexComplete)
        }
        let processedThisRun = await rescoreAll(unprocessed, into: &processed, of: allEntries.count, reanalysis: reanalysis)
        return RescoreChunk(
            processed: processedThisRun, totalDone: processed.count, total: allEntries.count,
            complete: indexComplete && allEntries.allSatisfy { processed.contains($0.sessionId) }
        )
    }

    private static func rescoreAll(
        _ unprocessed: [SessionArchiveEntry], into processed: inout Set<UUID>, of total: Int,
        reanalysis: SessionReanalysisCoordinator
    ) async -> Int {
        var processedThisRun = 0
        for entry in unprocessed {
            if Task.isCancelled { break }
            let settled = await rescoreForTempAsymmetry(entry.sessionId, reanalysis: reanalysis)
            guard settled || recordFailedAttempt(entry.sessionId) >= tempAsymmetryMaxAttempts else { continue }
            processed.insert(entry.sessionId)
            processedThisRun += 1
            Self.saveTempAsymmetryCursor(processed)
            if processedThisRun % Self.tempAsymmetryLogEvery == 0 {
                NSLog("[App][bg] temp-asymmetry rescore — progress \(processed.count)/\(total)")
            }
        }
        return processedThisRun
    }

    /// Rescore one session, or skip it. Returns true when the session is
    /// settled — rescored, gone from the archive, or deliberately skipped (a
    /// manual window is preserved, the same gate `reanalyzeAllSessions` uses
    /// internally, and checked again on the copy the pass reads, so a window
    /// picked after this read is kept too; a session with no rrSeries has
    /// nothing to reanalyse) —
    /// and false when it could not be read or reanalysed, so the caller
    /// retries it on a later launch (up to `tempAsymmetryMaxAttempts`, then
    /// leaves it for Archive Diagnostics).
    ///
    /// The read is a full decrypt and decode — the whole beat series — and
    /// this runs once per session while the user is already using the app, so
    /// it runs detached rather than on the main thread. The archive serializes
    /// its own access.
    private static func rescoreForTempAsymmetry(_ sessionId: UUID, reanalysis: SessionReanalysisCoordinator) async -> Bool {
        let archive = reanalysis.archive
        let read = Task.detached(priority: .background) { try archive.retrieve(sessionId) }
        let stored: HRVSession?
        do {
            stored = try await read.value
        } catch {
            debugLog("[App][bg] temp-asymmetry rescore — session \(sessionId.uuidString.prefix(8)) unreadable, retried next launch: \(error)", level: .warning)
            return false
        }
        guard let session = stored, session.windowUserAdjusted != true,
              let rr = session.rrSeries, !rr.points.isEmpty
        else { return true }
        return await reanalysis.reanalyzeKeepingPickedWindow(session) != nil
    }

    /// Count one more failed launch for `sessionId` and return the total.
    private static func recordFailedAttempt(_ sessionId: UUID) -> Int {
        var counts = UserDefaults.standard.dictionary(forKey: tempAsymmetryFailuresKey) as? [String: Int] ?? [:]
        let total = (counts[sessionId.uuidString] ?? 0) + 1
        counts[sessionId.uuidString] = total
        UserDefaults.standard.set(counts, forKey: tempAsymmetryFailuresKey)
        return total
    }

    private static func loadTempAsymmetryCursor() -> Set<UUID> {
        guard let data = UserDefaults.standard.data(forKey: tempAsymmetryCursorKey),
              let strings = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return Set(strings.compactMap(UUID.init(uuidString:)))
    }

    private static func saveTempAsymmetryCursor(_ ids: Set<UUID>) {
        let strings = ids.map { $0.uuidString }
        if let data = attempt("launch.stringsCache.encode", { try JSONEncoder().encode(strings) }) {
            UserDefaults.standard.set(data, forKey: Self.tempAsymmetryCursorKey)
        }
    }
}

import Foundation
import UIKit

/// Overnight capture in bluetooth-central (streaming) mode: starting the
/// stream, the keep-alive timer, reconnect handling, and the merge of the
/// strap's own internal recording into the streamed night, and the gather
/// that ends it (`gatherOvernightData`, `OvernightStreamingCoordinator+Gather.swift`).
///
/// Built once by the collector over the parts it uses; it hands the gathered
/// night to the morning pipeline, and session control calls it.
@MainActor
final class OvernightStreamingCoordinator {
    let archive: SessionArchive
    let baselineTracker: BaselineTracker
    let cloudSyncManager: CloudKitSyncManager
    /// Starts the Apple Health sleep observer for the night.
    let healthWrites: HealthWriteAndObserve
    /// Apple Health sleep, read while the strap's night downloads.
    let sleepQueries: SleepHealthQueries
    /// Starts the Apple Health vitals observers for the night.
    let vitalsQueries: VitalsHealthQueries
    let morningCoordination: MorningCoordination
    let overnightRun: OvernightRunState
    let strapLinkControl: StrapLinkControl
    let strapStream: StrapStreamSession
    let strapRecorder: StrapRecordingCoordinator
    let strapDiscovery: StrapDiscoveryCoordinator
    let strapBattery: StrapBatteryUsageTracker
    let rawBackup: RawRRBackup
    let recordingStore: RecordingStateStore
    let services: CollectorServices
    let sessionState: SessionState
    let settingsManager: SettingsManager
    let streamingLifecycle: StreamingLifecycle
    let morning: MorningSessionPipeline

    init(
        archive: SessionArchive,
        baselineTracker: BaselineTracker,
        cloudSyncManager: CloudKitSyncManager,
        healthWrites: HealthWriteAndObserve,
        sleepQueries: SleepHealthQueries,
        vitalsQueries: VitalsHealthQueries,
        morningCoordination: MorningCoordination,
        overnightRun: OvernightRunState,
        strapLinkControl: StrapLinkControl,
        strapStream: StrapStreamSession,
        strapRecorder: StrapRecordingCoordinator,
        strapDiscovery: StrapDiscoveryCoordinator,
        strapBattery: StrapBatteryUsageTracker,
        rawBackup: RawRRBackup,
        recordingStore: RecordingStateStore,
        services: CollectorServices,
        sessionState: SessionState,
        settingsManager: SettingsManager,
        streamingLifecycle: StreamingLifecycle,
        morning: MorningSessionPipeline
    ) {
        self.archive = archive
        self.baselineTracker = baselineTracker
        self.cloudSyncManager = cloudSyncManager
        self.healthWrites = healthWrites
        self.sleepQueries = sleepQueries
        self.vitalsQueries = vitalsQueries
        self.morningCoordination = morningCoordination
        self.overnightRun = overnightRun
        self.strapLinkControl = strapLinkControl
        self.strapStream = strapStream
        self.strapRecorder = strapRecorder
        self.strapDiscovery = strapDiscovery
        self.strapBattery = strapBattery
        self.rawBackup = rawBackup
        self.recordingStore = recordingStore
        self.services = services
        self.sessionState = sessionState
        self.settingsManager = settingsManager
        self.streamingLifecycle = streamingLifecycle
        self.morning = morning
    }

}

extension OvernightStreamingCoordinator {
    /// Result of gathering overnight data — the chosen RR points and metadata
    struct OvernightDataResult {
        let points: [RRPoint]
        let baseSession: HRVSession
        let streamingBeats: Int
        let deviceBeats: Int?
        let dataSource: String
        let reconnectCount: Int
        /// The strap's beats as downloaded, when the gather downloaded any:
        /// the stream's backup does not hold them, so a pause that cannot be
        /// archived backs them up whichever source was chosen.
        var downloadedPoints: [RRPoint]?
    }

    /// Start overnight streaming. Background execution rides on the
    /// `bluetooth-central` mode (incoming Polar packets wake the app) —
    /// see the note below; no keep-alive sessions are held.
    ///
    /// Neither overnight keep-alive is used (App Store 2.5.4): background
    /// location would be a pure keep-alive with no location feature, and silent
    /// background audio all night is the textbook 2.5.4 abuse pattern reviewers
    /// screen for (audio mode must serve AUDIBLE content). Overnight
    /// execution is carried by `bluetooth-central` instead, which is
    /// the sanctioned architecture for BLE heart-rate apps:
    ///   • every incoming Polar packet (~1 Hz while streaming) wakes
    ///     the process, and the awake runloop fires the due 1 Hz
    ///     timers — so the 60 s incremental backup gate is evaluated
    ///     on every wake (`RawRRBackup.incrementalBackup` is
    ///     internally throttled and safe to over-call);
    ///   • a strap dropout means no data is arriving, so there is
    ///     nothing to back up while suspended; the reconnect handler
    ///     forces a flush on resume;
    ///   • the resign/background/terminate forced flush plus
    ///     SessionRecoveryService remain the kill-recovery net;
    ///   • morning processing holds a UIApplication background-task
    ///     assertion (see MorningProcessingService) instead of
    ///     leaning on the audio session.
    /// Workouts activate audio only around each spoken cue
    /// (`BackgroundAudioManager.activateCue()`).
    ///
    /// The diagnostics sampler is armed here. If iOS kills the
    /// app during overnight streaming we need the memory/thermal trace to
    /// diagnose why. See SystemDiagnosticsManager doc.
    ///
    /// `useDeviceInternalBackup` configures whether overnight streaming
    /// includes device-internal backup. Verity Sense can't record internally
    /// while streaming, so it always streams only.
    ///
    /// A night is refused while an earlier night's ending is still in
    /// progress (`refuseWhileEndingInProgress`).
    ///
    /// - Parameter sessionType: .overnight or .nap
    @MainActor
    func startOvernightStreaming(sessionType: SessionType = .overnight, useDeviceInternalBackup: Bool = true) throws {
        try refuseWhileEndingInProgress()
        guard strapLinkControl.state.connectionState == .connected else { throw RRCollector.CollectorError.notConnected }
        guard !strapStream.isStreaming else { throw RRCollector.CollectorError.alreadyRecording }
        let session = HRVSession(sessionType: sessionType, deviceProvenance: .streaming(from: strapLinkControl.state))
        overnightRun.usesDeviceBackup = useDeviceInternalBackup
        try strapStream.startStreaming()  // primary data source
        // Only once streaming started: a failed start must not leave it sampling.
        services.systemDiagnosticsManager.startSamplingDuringRecording(for: .recordScreen)
        if useDeviceInternalBackup, strapLinkControl.state.connectedDeviceType != .veritySense {
            launchDeviceRecordingLoop()  // H10-only internal-recording backup
        }
        resetOvernightStreamingState(session: session)
        startOvernightHealthKitObservers()
        recordingStore.persist(sessionId: session.id, startTime: Date(), sessionType: sessionType)
        logOvernightStreamingStart(session: session, sessionType: sessionType)
        startOvernightStreamingTimer()
    }

    /// `overnightRun.deviceBackupActive` is cleared here; the async backup-start Task
    /// flips it true once the H10's internal recording actually begins. This runs
    /// synchronously before that Task's `startRecording` completes, so it can't
    /// clobber it.
    @MainActor
    private func resetOvernightStreamingState(session: HRVSession) {
        sessionState.currentSession = session
        sessionState.collectedPoints = []
        streamingLifecycle.sessionStartTime = Date()
        streamingLifecycle.isStreamingMode = true
        streamingLifecycle.isOvernightStreaming = true
        sessionState.recordingPhase = .overnightStreaming
        streamingLifecycle.streamingTargetSeconds = Int.max
        streamingLifecycle.streamingElapsedSeconds = 0
        sessionState.isCollecting = true
        streamingLifecycle.pausedBeatCount = 0
        streamingLifecycle.lastSeenReconnectCount = 0
        overnightRun.deviceBackupActive = false
        overnightRun.isEnding = false
        // A Skip from an earlier morning never reaches this night's download,
        // and an earlier session's error is not this night's.
        overnightRun.deviceFetchPolicy = .automatic
        sessionState.lastError = nil
    }

    /// A night or a resumed segment may start only once no earlier ending
    /// owns the recorder, nor any other work that resumes into the session
    /// state (`SessionState.refuseStartWhileClaimed`): the ending's download, analysis and publish would
    /// otherwise overwrite the new night's session and phase. While one is in
    /// progress the start throws `alreadyRecording` (the strap's recording is
    /// still being taken off it) and the claim stays held. A claim left
    /// behind by a caller that never returned, older than
    /// `StreamingLifecycle.staleEndingClaimAge`, is dropped and logged.
    @MainActor
    func refuseWhileEndingInProgress() throws {
        try sessionState.refuseStartWhileClaimed(starting: "a night")
        switch streamingLifecycle.clearEndingForNewNight() {
        case .clear:
            return
        case let .droppedStale(ageSeconds):
            debugLog("[RRCollector] ⚠️ An earlier night's ending never released its claim (held \(Int(ageSeconds / 60)) min) — dropped for the new night", level: .warning)
        case .endingInProgress:
            debugLog("[RRCollector] Not starting: an earlier night's ending is still in progress", level: .warning)
            throw RRCollector.CollectorError.alreadyRecording
        }
    }

    /// Start observing HealthKit for sleep data so we catch Apple Watch sync.
    /// Same for vitals — the Watch syncs respiratory rate, SpO2, wrist temp,
    /// and resting HR well after sleep ends. Without this observer the
    /// SleepDetail card stays empty for "most nights" until the next
    /// launch happens to coincide with the Watch having synced.
    private func startOvernightHealthKitObservers() {
        healthWrites.startObservingSleepData(morningNotifications: services.morningNotificationScheduler)
        vitalsQueries.startObservingVitalsData()
    }

    private func logOvernightStreamingStart(session: HRVSession, sessionType: SessionType) {
        warnIfStrapBatteryMayRefuse()
        debugLog("[RRCollector] ✅ Started overnight streaming (H10 internal recording, the primary source: \(overnightRun.usesDeviceBackup ? "will arm" : "OFF"))", level: .info)
        debugLog("[RRCollector] Session ID: \(session.id)")
        debugLog("[RRCollector] Session type: \(sessionType.rawValue)")
        debugLog("[RRCollector] Connected device: \(strapLinkControl.state.connectedDeviceId ?? "unknown")")
    }

    /// Timer for overnight streaming - tracks elapsed time and performs incremental backups.
    ///
    /// In `.common` run-loop mode, like the workout and quick-reading tickers,
    /// so it keeps firing while the user scrolls (a timer scheduled in
    /// `.default` mode waits out event tracking). Tolerance = 0.25s lets iOS
    /// coalesce this long-running 1Hz wakeup with other timers overnight,
    /// reducing CPU + battery cost without changing UX.
    func startOvernightStreamingTimer() {
        streamingLifecycle.streamingTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.overnightStreamingTick()
            }
        }
        timer.tolerance = 0.25
        RunLoop.main.add(timer, forMode: .common)
        streamingLifecycle.streamingTimer = timer
    }

    /// One 1 Hz overnight tick: elapsed clock, strap keep-alive, and the
    /// incremental backup (time-based, or forced by a detected reconnection).
    /// The elapsed clock is the wall clock's (`streamingElapsedNow`), and the
    /// battery is checked on the first tick of each 30 s of it, so a tick
    /// missed while the app was suspended skips neither.
    @MainActor
    private func overnightStreamingTick() {
        guard streamingLifecycle.isOvernightStreaming, streamingLifecycle.streamingTimer != nil else { return }
        let previousElapsed = streamingLifecycle.streamingElapsedSeconds
        streamingLifecycle.streamingElapsedSeconds = streamingLifecycle.streamingElapsedNow
        if streamingLifecycle.streamingElapsedSeconds / 30 != previousElapsed / 30 {
            strapBattery.recomputeStaleness()
        }
        let currentReconnectCount = strapStream.streamingReconnectCount
        let reconnectionOccurred = currentReconnectCount > streamingLifecycle.lastSeenReconnectCount
        if reconnectionOccurred {
            debugLog("[RRCollector] Streaming reconnection detected (\(streamingLifecycle.lastSeenReconnectCount) → \(currentReconnectCount)) - forcing backup")
            streamingLifecycle.lastSeenReconnectCount = currentReconnectCount
        }
        guard let session = sessionState.currentSession else { return }
        runOvernightIncrementalBackup(session: session, force: reconnectionOccurred)
    }

    @MainActor
    private func runOvernightIncrementalBackup(session: HRVSession, force: Bool) {
        let buffer = strapStream.streamedRRPoints
        let deviceId = strapLinkControl.state.connectedDeviceId
        let didBackup = rawBackup.incrementalBackup(
            points: buffer,
            sessionId: session.id,
            deviceId: deviceId,
            captureDate: session.startDate,
            force: force
        )
        guard didBackup else { return }
        let sessionId = session.id
        let cloudSyncManager = self.cloudSyncManager
        Task(priority: .utility) {
            await cloudSyncManager.uploadLiveBackup(sessionId: sessionId, points: buffer, recordingStart: session.startDate, deviceId: deviceId)
        }
    }
}

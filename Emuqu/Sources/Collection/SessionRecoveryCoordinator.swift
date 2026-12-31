import Foundation

/// Everything the app does to rescue a recording that did not end cleanly.
///
/// Interrupted workouts, sessions still sitting on the strap, corrupted files,
/// cloud backups, the trash, and the paused-state restore path.
///
/// Built once by the collector over the parts it uses; it calls the morning
/// pipeline and device recording, and session control calls it.
@MainActor
final class SessionRecoveryCoordinator {
    /// The recovery service, once `recoveryService` has built it.
    var cachedRecoveryService: SessionRecoveryService?
    let archive: SessionArchive
    let archiveSignal: ArchiveSignal
    let artifactDetector: ArtifactDetector
    let baselineTracker: BaselineTracker
    let cloudSyncManager: CloudKitSyncManager
    /// Apple Health exports of recovered nights, and their removal on a permanent delete.
    let healthWrites: HealthWriteAndObserve
    let morningCoordination: MorningCoordination
    let overnightRun: OvernightRunState
    let strapRecorder: StrapRecordingCoordinator
    let rawBackup: RawRRBackup
    let recordingStore: RecordingStateStore
    let scoring: SessionScoringContext
    let services: CollectorServices
    let sessionState: SessionState
    let settingsManager: SettingsManager
    let strapGuards: StrapRecordingGuards
    let streamingLifecycle: StreamingLifecycle
    let windowSelector: WindowSelector
    let deviceRecording: DeviceRecordingSession
    let morning: MorningSessionPipeline
    /// The merge of the backups a finished night lacks, while one is queued or
    /// running (`scheduleStrandedMerge`).
    var strandedMerge: Task<Void, Never>?
    /// Runs this launch's Trash expiry once iCloud's restores have been read
    /// (`expireTrashOnceICloudIsRead`).
    lazy var trashExpiry = TrashExpiryTrigger(
        source: cloudSyncManager,
        mayExpire: { [weak self] in self?.cloudSyncManager.mayExpireTrash ?? false },
        expire: { [weak self] in self?.startTrashExpiry() }
    )

    init(
        archive: SessionArchive,
        archiveSignal: ArchiveSignal,
        artifactDetector: ArtifactDetector,
        baselineTracker: BaselineTracker,
        cloudSyncManager: CloudKitSyncManager,
        healthWrites: HealthWriteAndObserve,
        morningCoordination: MorningCoordination,
        overnightRun: OvernightRunState,
        strapRecorder: StrapRecordingCoordinator,
        rawBackup: RawRRBackup,
        recordingStore: RecordingStateStore,
        scoring: SessionScoringContext,
        services: CollectorServices,
        sessionState: SessionState,
        settingsManager: SettingsManager,
        strapGuards: StrapRecordingGuards,
        streamingLifecycle: StreamingLifecycle,
        windowSelector: WindowSelector,
        deviceRecording: DeviceRecordingSession,
        morning: MorningSessionPipeline
    ) {
        self.archive = archive
        self.archiveSignal = archiveSignal
        self.artifactDetector = artifactDetector
        self.baselineTracker = baselineTracker
        self.cloudSyncManager = cloudSyncManager
        self.healthWrites = healthWrites
        self.morningCoordination = morningCoordination
        self.overnightRun = overnightRun
        self.strapRecorder = strapRecorder
        self.rawBackup = rawBackup
        self.recordingStore = recordingStore
        self.scoring = scoring
        self.services = services
        self.sessionState = sessionState
        self.settingsManager = settingsManager
        self.strapGuards = strapGuards
        self.streamingLifecycle = streamingLifecycle
        self.windowSelector = windowSelector
        self.deviceRecording = deviceRecording
        self.morning = morning
    }

}

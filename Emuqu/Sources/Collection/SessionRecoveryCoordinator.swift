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

/// Runs the 90-day Trash expiry once a launch, and only once iCloud can no
/// longer hold a restore this device has not read: at once when `mayExpire`
/// says so (`CloudKitSyncManager.mayExpireTrash`), otherwise at the first
/// pull of the launch that reads iCloud to its end with no error
/// (`cloudKitPullRead`) from `source`, whichever sync makes it. A launch sync
/// skipped because the last one was recent, or because one was running,
/// leaves the expiry to that pull.
@MainActor
final class TrashExpiryTrigger {
    private let center: NotificationCenter
    /// The sync manager whose pulls count; nil for any poster.
    private let source: AnyObject?
    private let mayExpire: @MainActor () -> Bool
    private let expire: @MainActor () -> Void
    private var observer: NSObjectProtocol?
    private var armed = false
    /// Whether the expiry has been started this launch.
    private(set) var hasRun = false

    init(
        center: NotificationCenter = .default, source: AnyObject? = nil,
        mayExpire: @escaping @MainActor () -> Bool, expire: @escaping @MainActor () -> Void
    ) {
        self.center = center
        self.source = source
        self.mayExpire = mayExpire
        self.expire = expire
    }

    /// Starts the expiry now if it may run, else waits for the pull. Only
    /// the first call does anything.
    func arm() {
        guard !armed else { return }
        armed = true
        guard !mayExpire() else { return fire() }
        observer = center.addObserver(forName: .cloudKitPullRead, object: source, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.pullRead() }
        }
    }

    private func pullRead() {
        guard !hasRun, mayExpire() else { return }
        fire()
    }

    private func fire() {
        hasRun = true
        if let observer { center.removeObserver(observer) }
        observer = nil
        expire()
    }
}

@testable import Emuqu
import XCTest

/// Lost Sessions and launch recovery of an interrupted workout
/// (`SessionRecoveryCoordinator`, SessionRecoveryCoordinator+StrandedBackups.swift).
///
/// Lost Sessions lists raw backups no archived session holds and lets the
/// user delete them. The one thing that keeps a recording in progress out of
/// that list is `liveRecordingIds()`: without it tonight's recording is
/// offered for deletion. Launch auto-recovery picks the interrupted workout
/// from the persisted recording marker and must leave that marker in place
/// whenever it does not recover the workout, so the manual card still offers
/// it.
///
/// Everything runs over a temporary archive, raw-backup folder and sync
/// manager. The host's persisted recording state, its live workout and the
/// two recovery keys in standard defaults are set aside and put back.
@MainActor
final class LostSessionRecoveryTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("LostSessionRecoveryTests-\(UUID().uuidString)", isDirectory: true)
    private lazy var archive = SessionArchive(directory: directory.appendingPathComponent("Archive", isDirectory: true))
    private let ownedCollector = TestOwned<RRCollector>()
    private var collector: RRCollector {
        ownedCollector {
            makeCollector()
        }
    }

    /// The per-workout auto-recovery attempt count.
    private static let attemptsKey = "autoRecoverAttempts"
    private var hostDefaults: HostDefaults?

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        isolateFromHostRecordingState()
        hostDefaults = HostDefaults.setAside([Self.attemptsKey] + HostDefaults.cloudSyncBookkeeping)
    }

    override func tearDown() async throws {
        defer { ownedCollector.release() }
        hostDefaults?.restore()
        try FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private func makeCollector() -> RRCollector {
        let rawBackup = RawRRBackup(directory: directory.appendingPathComponent(AppConfig.backupDirectoryName, isDirectory: true))
        let tracker = BaselineTracker(baselineFile: directory.appendingPathComponent("HRVBaseline.json"))
        let sync = CloudKitSyncManager.isolated(archive: archive, directory: directory.appendingPathComponent("Sync", isDirectory: true))
        let acceptance = SessionAcceptanceService(
            archive: archive, healthKit: MockHealthKitService(), baselineTracker: tracker, rawBackup: rawBackup,
            onCloudSync: { _ in }, onCloudDelete: { _ in }
        )
        let collector = RRCollector(
            polarManager: PolarManager(), healthKit: HealthKitManager.forTests(), archive: archive, rawBackup: rawBackup,
            baselineTracker: tracker,
            settingsManager: AppDependencies.current.app.settingsManager, cloudSyncManager: sync, acceptanceService: acceptance,
            services: CollectorServices(.current)
        )
        // Scans read only the local backups: no scan here reaches iCloud.
        collector.recovery.recoveryService.fetchCloudBackups = { nil }
        return collector
    }

    private func beats(_ count: Int) -> [RRPoint] {
        (0 ..< count).map { RRPoint(t_ms: Int64($0) * 1000, rr_ms: $0 % 2 == 0 ? 990 : 1010) }
    }

    /// A backup of 300 beats, over the 120 a lost session needs to be listed.
    private func backup(_ id: UUID) throws {
        _ = try collector.rawBackup.backup(points: beats(300), sessionId: id)
    }

    // MARK: - Lost Sessions

    /// Of three backups, only the one no session holds and nothing is
    /// recording is lost: an archived night's backup is not, and neither is
    /// the backup of the night recording now.
    func testOnlyABackupNothingHoldsOrRecordsIsLost() async throws {
        let orphan = UUID()
        try backup(orphan)
        let archived = HRVSession(
            id: UUID(), startDate: Date(timeIntervalSince1970: 1_790_000_000), endDate: Date(timeIntervalSince1970: 1_790_028_800),
            state: .complete, sessionType: .overnight, rrSeries: nil, analysisResult: nil, artifactFlags: nil
        )
        try archive.archive(archived)
        try backup(archived.id)
        let recording = HRVSession(sessionType: .overnight)
        collector.sessionState.currentSession = recording
        collector.sessionState.isCollecting = true
        try backup(recording.id)

        let lost = await collector.recovery.checkForLostSessions()

        XCTAssertEqual(lost.map(\.id), [orphan])
        XCTAssertEqual(lost.first?.beatCount, 300)
    }

    /// While the archive's index cannot be read, no backup is listed as lost:
    /// the nights the index holds would all read as unarchived.
    func testNoBackupIsListedLostWhileTheIndexIsUnread() async throws {
        let archiveDirectory = directory.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archiveDirectory, withIntermediateDirectories: true)
        let index = archiveDirectory.appendingPathComponent("index.json")
        try Data("not an index".utf8).write(to: index)
        // Every name the unreadable index could be set aside under is taken,
        // so it stays unread.
        let now = Int(Date().timeIntervalSince1970)
        for second in (now - 1) ... (now + 30) {
            try FileManager.default.createDirectory(
                at: archiveDirectory.appendingPathComponent("index.json.unreadable_\(second)"), withIntermediateDirectories: false
            )
        }
        try backup(UUID())
        XCTAssertFalse(archive.hasCompleteIndexes)

        let lost = await collector.recovery.checkForLostSessions()

        XCTAssertTrue(lost.isEmpty)
    }

    /// A backup too short to recover (a night or reading killed in its first
    /// minutes, a small strap rescue) is not listed, and it is kept: no size
    /// rule deletes recorded beats the user did not delete.
    func testABackupTooShortToRecoverIsKeptButNotListed() async throws {
        let short = UUID()
        _ = try collector.rawBackup.backup(points: beats(RecoveryConstants.minRecoverableBeatCount - 1), sessionId: short)

        let lost = await collector.recovery.checkForLostSessions()

        XCTAssertFalse(lost.map(\.id).contains(short))
        XCTAssertEqual(try collector.rawBackup.retrieve(short)?.points.count, RecoveryConstants.minRecoverableBeatCount - 1)
    }

    /// A second recording of a night the archive already held is folded into
    /// it and has no entry of its own. Its backup is not lost: the night
    /// holds its beats, and recovering it would merge them in again.
    func testARecordingFoldedIntoANightIsNotLost() async throws {
        let lastNight = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-3600)
        func recording(from start: Date, hours: Double) -> HRVSession {
            let id = UUID()
            return HRVSession(
                id: id, startDate: start, endDate: start.addingTimeInterval(hours * 3600), state: .complete,
                sessionType: .overnight, rrSeries: RRSeries(points: beats(300), sessionId: id, startDate: start),
                analysisResult: nil, artifactFlags: nil
            )
        }
        let night = recording(from: lastNight, hours: 7)
        _ = try archive.archive(night, skipSameNightMerge: true)
        let second = recording(from: lastNight.addingTimeInterval(3600), hours: 5)
        XCTAssertEqual(try archive.archive(second).sessionId, night.id, "the fixture expects the second recording folded")
        try backup(second.id)
        collector.rawBackup.markAsArchived(second.id)

        let lost = await collector.recovery.checkForLostSessions()

        XCTAssertFalse(lost.contains { $0.id == second.id }, "a recording saved inside another night was offered as lost")
    }

    /// The backup of a paused night is not lost either: the night resumes.
    func testAPausedNightIsNotLost() async throws {
        let paused = HRVSession(sessionType: .overnight)
        collector.streamingLifecycle.pausedSession = paused
        try backup(paused.id)

        let lost = await collector.recovery.checkForLostSessions()

        XCTAssertFalse(lost.contains { $0.id == paused.id }, "a paused night was offered for deletion")
    }

    /// Once the recording stops being live, its backup with no archived
    /// session is lost: the exclusion follows the recording, it is not a
    /// standing exception for the id.
    func testABackupIsLostOnceItsRecordingIsNoLongerLive() async throws {
        let recording = HRVSession(sessionType: .overnight)
        collector.sessionState.currentSession = recording
        collector.sessionState.isCollecting = true
        try backup(recording.id)
        let whileRecording = await collector.recovery.checkForLostSessions()
        XCTAssertTrue(whileRecording.isEmpty)

        collector.sessionState.isCollecting = false
        let afterwards = await collector.recovery.checkForLostSessions()

        XCTAssertEqual(afterwards.map(\.id), [recording.id])
    }

    /// Deleting a lost session marks it deleted: it leaves the lost list and
    /// shows in the deleted one, with its backup still there.
    func testDeletingALostSessionMovesItToTheDeletedList() async throws {
        let orphan = UUID()
        try backup(orphan)

        let marked = collector.recovery.recoveryService.deleteLostSessions([orphan])

        XCTAssertEqual(marked, [orphan])
        let lost = await collector.recovery.checkForLostSessions()
        XCTAssertTrue(lost.isEmpty)
        let listed = await collector.recovery.recoveryService.deletedSessions()
        let deleted = try XCTUnwrap(listed)
        XCTAssertEqual(deleted.map(\.id), [orphan])
        XCTAssertEqual(deleted.first?.beatCount, 300)
    }

    /// The Trash lists a deleted session from its backup's index row, without
    /// opening the file: one whose file no longer decodes is still listed,
    /// so it can be deleted for good.
    func testTheTrashListsADeletedBackupFromItsIndexRow() async throws {
        let orphan = UUID()
        try backup(orphan)
        _ = collector.recovery.recoveryService.deleteLostSessions([orphan])
        let backupDirectory = directory.appendingPathComponent(AppConfig.backupDirectoryName, isDirectory: true)
        for name in try FileManager.default.contentsOfDirectory(atPath: backupDirectory.path) where name.contains(orphan.uuidString) {
            try Data("not a backup".utf8).write(to: backupDirectory.appendingPathComponent(name))
        }

        let listed = await collector.recovery.recoveryService.deletedSessions()
        let deleted = try XCTUnwrap(listed)

        XCTAssertEqual(deleted.map(\.id), [orphan])
        XCTAssertEqual(deleted.first?.beatCount, 300)
    }

    /// A Trash read whose awaiting task is cancelled ends without a list,
    /// so the screen keeps the one it shows.
    func testACancelledTrashReadReturnsNothing() async throws {
        try archive.store.markAsDeleted(UUID())
        let service = collector.recovery.recoveryService
        let read = Task { await service.deletedSessions() }
        read.cancel()
        let rows = await read.value
        XCTAssertNil(rows)
    }

    /// Lost Sessions reads its list once. A night a sync or a recovery
    /// archived after that, under its own id or folded into another night,
    /// is not marked deleted by its row's Delete: the mark would drop it at
    /// the next launch and delete it on every device. Its row still leaves
    /// the list, as it is not lost; a backup nothing holds is marked.
    func testDeletingARowArchivedSinceTheListWasReadLeavesTheNightArchived() async throws {
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-3600)
        let night = HRVSession(
            id: UUID(), startDate: start, endDate: start.addingTimeInterval(7 * 3600), state: .complete,
            sessionType: .overnight, rrSeries: nil, analysisResult: nil, artifactFlags: nil
        )
        let folded = UUID()
        let orphan = UUID()
        for id in [night.id, folded, orphan] { try backup(id) }
        let listed = await collector.recovery.checkForLostSessions()
        XCTAssertEqual(Set(listed.map(\.id)), [night.id, folded, orphan])
        try archive.archive(night, skipSameNightMerge: true)
        archive.archiveLock.withLock { archive.state.recordFold(of: folded, into: night.id) }

        let left = collector.recovery.recoveryService.deleteLostSessions([night.id, folded, orphan])

        XCTAssertEqual(left, [night.id, folded, orphan])
        XCTAssertFalse(archive.store.wasIntentionallyDeleted(night.id), "an archived night was marked deleted")
        XCTAssertFalse(archive.store.wasIntentionallyDeleted(folded), "a recording folded into an archived night was marked deleted")
        XCTAssertTrue(archive.store.wasIntentionallyDeleted(orphan))
        XCTAssertNotNil(try archive.retrieve(night.id))
    }

    /// The Trash expiry leaves what an iCloud record this launch could not
    /// read may restore: the record's own session, and the night it is kept
    /// under. Every other expired entry goes.
    func testTheTrashExpiryLeavesWhatAnUnreadRecordMayRestore() throws {
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-120 * 86_400)
        let night = HRVSession(
            id: UUID(), startDate: start, endDate: start.addingTimeInterval(7 * 3600), state: .complete,
            sessionType: .overnight, rrSeries: nil, analysisResult: nil, artifactFlags: nil
        )
        try archive.archive(night, skipSameNightMerge: true)
        let foldedUnread = UUID()
        archive.archiveLock.withLock { archive.state.recordFold(of: foldedUnread, into: night.id) }
        try archive.delete(night.id)
        let unreadItself = UUID()
        let other = UUID()

        let expirable = collector.recovery.recoveryService.trashEntriesMayExpire(
            [night.id, unreadItself, other], unread: [foldedUnread, unreadItself]
        )

        XCTAssertEqual(expirable, [other], "the expiry took a Trash entry an unread record may restore")
        XCTAssertEqual(collector.recovery.recoveryService.trashEntriesMayExpire([night.id, other], unread: []), [night.id, other])
    }

    /// A Trash restore that could not be written puts the deletion mark back
    /// unless the session's own entry is archived again. A duplicate the
    /// cleanup retired into its keeper is held only under that keeper: it
    /// gets its mark back, so its Trash entry stays.
    func testAFailedRestoreOfARetiredDuplicateKeepsItInTheTrash() throws {
        func night(daysAgo: Double) -> HRVSession {
            let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-daysAgo * 86_400)
            return HRVSession(
                id: UUID(), startDate: start, endDate: start.addingTimeInterval(7 * 3600), state: .complete,
                sessionType: .overnight, rrSeries: nil, analysisResult: nil, artifactFlags: nil
            )
        }
        let keeper = night(daysAgo: 3)
        let restoredHere = night(daysAgo: 6)
        try archive.archive(keeper, skipSameNightMerge: true)
        try archive.archive(restoredHere, skipSameNightMerge: true)
        let retired = UUID()
        archive.archiveLock.withLock { archive.state.recordFold(of: retired, into: keeper.id) }

        collector.recovery.recoveryService.restoreFromTrashFailed(retired)
        collector.recovery.recoveryService.restoreFromTrashFailed(restoredHere.id)

        XCTAssertTrue(archive.store.wasIntentionallyDeleted(retired), "a retired duplicate lost its Trash entry when its restore failed")
        XCTAssertFalse(archive.store.wasIntentionallyDeleted(restoredHere.id), "a session archived again was marked deleted")
    }

    // MARK: - Interrupted workout

    /// The persisted marker of a workout that was never archived names the
    /// interrupted workout; while that workout is still recording it is live
    /// and nothing is interrupted; a marker for an overnight is no workout.
    func testTheInterruptedWorkoutIsTheMarkedOneUnlessItIsStillRecording() async {
        let workout = HRVSession(sessionType: .workout)
        collector.recordingStore.persist(sessionId: workout.id, startTime: workout.startDate, sessionType: .workout)

        let interrupted = await collector.recovery.findInterruptedWorkoutSessionId()
        XCTAssertEqual(interrupted, workout.id)

        collector.sessionState.currentSession = workout
        collector.sessionState.isCollecting = true
        let whileRecording = await collector.recovery.findInterruptedWorkoutSessionId()
        XCTAssertNil(whileRecording, "a workout still recording was taken for an interrupted one")

        collector.sessionState.isCollecting = false
        collector.sessionState.currentSession = nil
        collector.recordingStore.persist(sessionId: UUID(), startTime: Date(), sessionType: .overnight)
        let overnight = await collector.recovery.findInterruptedWorkoutSessionId()
        XCTAssertNil(overnight, "an overnight marker was taken for a workout")
    }

    /// After the allowed attempts, launch recovery stops trying (a recovery
    /// that keeps getting the app killed would otherwise loop) and leaves the
    /// marker, so the manual card still offers the workout. The strap is never
    /// asked.
    func testAutoRecoveryAfterItsLastAttemptLeavesTheWorkoutForTheCard() async {
        let workout = HRVSession(sessionType: .workout)
        collector.recordingStore.persist(sessionId: workout.id, startTime: workout.startDate, sessionType: .workout)
        UserDefaults.standard.set([workout.id.uuidString: 3], forKey: Self.attemptsKey)

        await collector.recovery.autoRecoverInterruptedWorkoutOnLaunch()

        XCTAssertEqual(collector.recordingStore.load()?.sessionId, workout.id, "the marker went without a recovery")
        XCTAssertEqual(UserDefaults.standard.dictionary(forKey: Self.attemptsKey)?[workout.id.uuidString] as? Int, 3,
                       "an attempt was counted although none was made")
        XCTAssertFalse(InterruptedWorkoutAutoRecovery.isRunning(workout.id), "the recovery stayed registered")
        XCTAssertFalse(archive.store.exists(workout.id))
    }

    /// A workout the launch alert is already recovering is left to it: launch
    /// recovery does not take it over, and the marker stays.
    func testAutoRecoveryLeavesAWorkoutTheLaunchAlertIsRecovering() async {
        let workout = HRVSession(sessionType: .workout)
        collector.recordingStore.persist(sessionId: workout.id, startTime: workout.startDate, sessionType: .workout)
        XCTAssertTrue(InterruptedWorkoutAutoRecovery.claim(workout.id))
        defer { InterruptedWorkoutAutoRecovery.end(workout.id) }

        await collector.recovery.autoRecoverInterruptedWorkoutOnLaunch()

        XCTAssertEqual(collector.recordingStore.load()?.sessionId, workout.id)
        XCTAssertTrue(InterruptedWorkoutAutoRecovery.isRunning(workout.id), "launch recovery released the alert's claim")
        XCTAssertNil(UserDefaults.standard.dictionary(forKey: Self.attemptsKey), "an attempt was counted")
    }

    // MARK: - iCloud live backups

    /// Another device's live backup that a scan here pulled is not deleted
    /// from iCloud on the next scan: that device may still be recording the
    /// night, and the iCloud copy is its crash-safety backup.
    func testABackupPulledFromAnotherDeviceKeepsItsICloudCopy() {
        let night = UUID()
        let holdings = SessionRecoveryService.CloudBackupHoldings(
            removed: [], archivedNightBeats: [:], localBeats: [night: 300], uploadedHere: []
        )
        XCTAssertEqual(SessionRecoveryService.cloudBackupDisposition(of: night, beats: 300, holdings: holdings), .keep)
    }

    /// A backup this device uploaded and still holds in full is retired from
    /// iCloud, a deleted night's is retired whoever uploaded it, and one not
    /// held here is saved for recovery.
    func testOwnAndFinishedBackupsAreRetiredAndNewOnesSaved() {
        let own = UUID(), finished = UUID(), unseen = UUID()
        let holdings = SessionRecoveryService.CloudBackupHoldings(
            removed: [finished], archivedNightBeats: [:], localBeats: [own: 300], uploadedHere: [own]
        )
        XCTAssertEqual(SessionRecoveryService.cloudBackupDisposition(of: own, beats: 300, holdings: holdings), .retire)
        XCTAssertEqual(SessionRecoveryService.cloudBackupDisposition(of: finished, beats: 300, holdings: holdings), .retire)
        XCTAssertEqual(SessionRecoveryService.cloudBackupDisposition(of: unseen, beats: 300, holdings: holdings), .save)
    }

    /// Two scans in a row, with a backup reaching iCloud between them: the
    /// second scan pulls it and lists it. Every scan reads iCloud.
    func testASecondScanSeesABackupAddedToICloudSinceTheFirst() async throws {
        let iCloud = ICloudStandIn()
        collector.recovery.recoveryService.fetchCloudBackups = { iCloud.backups }
        let first = await collector.recovery.checkForLostSessions()
        XCTAssertTrue(first.isEmpty)
        let id = UUID()
        iCloud.backups = [LiveBackupSummary(
            sessionId: id, beatCount: 300, captureDate: Date(timeIntervalSince1970: 1_790_000_000), points: beats(300)
        )]

        let second = await collector.recovery.checkForLostSessions()

        XCTAssertEqual(second.map(\.id), [id])
    }

    // MARK: - Recovery over an archived copy

    /// A backup recovered again for a night the archive holds with more beats
    /// (a strap fetch merged in, a fuller copy from another device) leaves
    /// that night as it is: rebuilt from the backup, it lost what only it held.
    func testRecoveringABackupKeepsAnArchivedCopyThatHoldsMore() async throws {
        let id = UUID()
        _ = try collector.rawBackup.backup(points: beats(200), sessionId: id)
        let fuller = HRVSession(
            id: id, startDate: Date().addingTimeInterval(-3600), endDate: Date(), state: .complete,
            rrSeries: RRSeries(points: beats(300), sessionId: id, startDate: Date().addingTimeInterval(-3600)),
            analysisResult: nil, artifactFlags: nil
        )
        _ = try archive.archive(fuller, skipSameNightMerge: true)

        let recovered = await collector.recovery.recoverFromBackup(id)

        XCTAssertEqual(recovered?.rrSeries?.points.count, 300, "recovery returned the backup's fragment")
        XCTAssertEqual(try archive.retrieve(id)?.rrSeries?.points.count, 300, "the archived night lost the beats only it held")
    }
}

/// The live backups iCloud holds, as a test sets them.
@MainActor
private final class ICloudStandIn {
    var backups: [LiveBackupSummary] = []
}

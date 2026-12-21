@testable import Emuqu
import PolarBleSdk
import XCTest

/// The app-level flows that take a recording off the strap — Stop and its
/// Retry, Recover, the overnight gate shared by the morning and a pause —
/// driven against a strap that isn't there, up to the point each one decides
/// what the recording is and where it goes.
@MainActor
final class StrapRecoveryFlowTests: XCTestCase {
    private let deviceId = "H10-RECOVERY"
    private lazy var directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("StrapRecoveryFlowTests-\(UUID().uuidString)", isDirectory: true)
    private lazy var archive = SessionArchive(directory: directory)

    override func setUp() async throws {
        try await super.setUp()
        isolateFromHostRecordingState()
    }

    override func tearDown() async throws {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            // swallow-ok: a test that archived nothing leaves no directory to remove.
        }
        try await super.tearDown()
    }

    private func makeCollector(_ radio: FakeStrapRadio) -> RRCollector {
        let manager = PolarManager(radio: radio)
        manager.connectForTest(id: deviceId, type: .h10)
        manager.linkState.readiness.linkEstablished()
        manager.linkState.readiness.settleWithoutSummary()
        manager.deviceRecording.downloadLedger = StrapDownloadLedger(
            defaults: UserDefaults(suiteName: "StrapRecoveryFlowTests-\(UUID().uuidString)") ?? .standard
        )
        manager.deviceRecording.verityLedger = VerityRecordingLedger(
            defaults: UserDefaults(suiteName: "StrapRecoveryFlowTests-verity-\(UUID().uuidString)") ?? .standard
        )
        return RRCollector.withoutCloudAcceptance(polarManager: manager, archive: archive)
    }

    private func exerciseId(_ start: Date) -> String {
        StrapExerciseDecoder.exerciseId(at: start)
    }

    private func fetched(_ radio: FakeStrapRadio) -> Bool {
        radio.calls.contains { if case .fetchExercise = $0 { return true } else { return false } }
    }

    // MARK: - Retry is Stop, with Stop's date check

    /// Retry is Stop: the persisted session, and only a recording started
    /// since it began, so last night's file is never scored as tonight's.
    func testRetryDoesNotScoreLastNightsFileAsTonight() async throws {
        let radio = FakeStrapRadio()
        let lastNight = Date().addingTimeInterval(-30 * 3600)
        radio.addExercise(entryId: exerciseId(lastNight), date: lastNight, rrMs: Array(repeating: 900, count: 20_000))
        let collector = makeCollector(radio)
        let tonightId = UUID()
        collector.recordingStore.persist(sessionId: tonightId, startTime: Date().addingTimeInterval(-8 * 3600), sessionType: .overnight)

        let session = try await collector.recovery.retryFetchRecording()

        XCTAssertEqual(session?.id, tonightId, "Retry filed the attempt under a new session")
        XCTAssertEqual(session?.state, .failed)
        XCTAssertFalse(fetched(radio), "last night's file was downloaded for tonight")
        guard case .noRecordingSinceSessionStart? = collector.sessionState.lastError as? PolarManager.PolarError else {
            return XCTFail("expected the strap to hold no recording from this session, got \(String(describing: collector.sessionState.lastError))")
        }
    }

    /// Stop on the strap's recording files it under the session on screen
    /// only when that session is a strap recording. A quick reading left on
    /// screen is not, and the beats would be merged into it.
    func testStopFilesTheRecordingUnderOnlyAStrapRecordingSession() {
        let collector = makeCollector(FakeStrapRadio())
        collector.sessionState.currentSession = HRVSession(sessionType: .quick, deviceProvenance: DeviceProvenance.current(
            deviceId: deviceId, deviceModel: "Polar H10", deviceType: .h10, recordingMode: .streaming
        ))
        XCTAssertNil(collector.deviceRecording.resolveBaseSession(), "a quick reading took the strap's recording")

        let strapSession = HRVSession(sessionType: .overnight, deviceProvenance: collector.deviceRecording.deviceRecordingProvenance())
        collector.sessionState.currentSession = strapSession
        XCTAssertEqual(collector.deviceRecording.resolveBaseSession()?.id, strapSession.id)
    }

    // MARK: - Recover and a recording still running

    /// A recording no session owns — left by a crash — is what the Recover
    /// card offers, and Recover stops it before reading it.
    func testAnOrphanedRunningRecordingIsOffered() {
        let radio = FakeStrapRadio()
        let collector = makeCollector(radio)
        collector.polarManager.deviceRecording.isRecordingOnDevice = true

        XCTAssertTrue(collector.offersStrapRecovery)
    }

    /// A recording a live session owns is that session's; Recover must not
    /// stop it.
    func testRecoverLeavesALiveSessionsRecordingAlone() async {
        let radio = FakeStrapRadio()
        let start = Date().addingTimeInterval(-3600)
        radio.setRecording(ongoing: true, entryId: exerciseId(start))
        let collector = makeCollector(radio)
        collector.polarManager.deviceRecording.isRecordingOnDevice = true
        collector.sessionState.isCollecting = true

        XCTAssertFalse(collector.offersStrapRecovery)
        do {
            _ = try await collector.recovery.recoverFromDevice()
            XCTFail("Recover stopped a live session's recording")
        } catch {
            XCTAssertEqual(error as? RRCollector.CollectorError, .alreadyRecording)
        }
        XCTAssertFalse(radio.calls.contains(.stopRecording))
    }

    /// Recover while a download is using the strap is refused as a busy
    /// strap, not as a recording in progress, and touches nothing.
    func testRecoverDuringADownloadSaysADownloadIsRunning() async {
        let radio = FakeStrapRadio()
        let collector = makeCollector(radio)
        collector.polarManager.deviceRecording.isRecordingOnDevice = true
        collector.polarManager.deviceRecording.transfersInFlight = 1
        do {
            _ = try await collector.recovery.recoverFromDevice()
            XCTFail("Recover ran over a download")
        } catch {
            guard case .strapBusyWithTransfer? = error as? PolarManager.PolarError else {
                return XCTFail("expected the busy-strap refusal, got \(error)")
            }
        }
        XCTAssertTrue(collector.sessionState.lastError is PolarManager.PolarError, "the refusal was not shown")
        XCTAssertFalse(radio.calls.contains(.stopRecording))
        collector.polarManager.deviceRecording.transfersInFlight = 0
    }

    /// A workout the app died during owns the strap's recording: Stop,
    /// Recover and Discard leave it for workout recovery, which rebuilds the
    /// workout with its route, instead of filing it as a night.
    func testAnInterruptedWorkoutsRecordingIsLeftForWorkoutRecovery() async throws {
        let radio = FakeStrapRadio()
        let start = Date().addingTimeInterval(-3600)
        radio.setRecording(ongoing: true, entryId: exerciseId(start))
        let collector = makeCollector(radio)
        collector.polarManager.deviceRecording.isRecordingOnDevice = true
        collector.recordingStore.persist(sessionId: UUID(), startTime: start, sessionType: .workout)

        XCTAssertTrue(collector.strapGuards.heldByInterruptedWorkout)
        let stopped = try await collector.deviceRecording.stopSession()
        XCTAssertNil(stopped, "Stop filed a workout's recording")
        do {
            _ = try await collector.recovery.recoverFromDevice()
            XCTFail("Recover took a workout's recording")
        } catch {
            XCTAssertEqual(error as? RRCollector.CollectorError, .alreadyRecording)
        }
        XCTAssertFalse(radio.calls.contains(.stopRecording))
        XCTAssertFalse(fetched(radio))
    }

    // MARK: - One ownership rule

    /// Every owner of the strap's recording is named by the one rule the
    /// strap's stops, downloads and clears ask, and the session a flow acts
    /// for may take its own.
    func testEveryOwnerOfTheStrapsRecordingIsNamed() {
        let collector = makeCollector(FakeStrapRadio())
        let guards = collector.strapGuards
        XCTAssertNil(guards.strapRecordingOwner())

        let paused = HRVSession(startDate: Date().addingTimeInterval(-3600), sessionType: .overnight)
        collector.streamingLifecycle.isPaused = true
        collector.streamingLifecycle.pausedSession = paused
        XCTAssertEqual(guards.strapRecordingOwner(), .pausedNight)
        XCTAssertNil(guards.strapRecordingOwner(otherThan: paused.id), "the paused night may take its own recording")
        collector.streamingLifecycle.isPaused = false

        let pending = HRVSession(startDate: Date().addingTimeInterval(-8 * 3600), sessionType: .overnight)
        collector.sessionState.currentSession = pending
        collector.sessionState.needsAcceptance = true
        XCTAssertEqual(guards.strapRecordingOwner(), .pendingAcceptance)
        XCTAssertEqual(guards.strapRecordingOwner(otherThan: UUID()), .pendingAcceptance)
        XCTAssertNil(guards.strapRecordingOwner(otherThan: pending.id), "the night awaiting acceptance may take its own recording")
        collector.sessionState.needsAcceptance = false

        let workoutId = UUID()
        collector.recordingStore.persist(sessionId: workoutId, startTime: Date().addingTimeInterval(-3600), sessionType: .workout)
        XCTAssertEqual(guards.strapRecordingOwner(), .interruptedWorkout)
        XCTAssertNil(guards.strapRecordingOwner(otherThan: workoutId), "workout recovery may take the workout's own recording")
        collector.recordingStore.clear()

        collector.sessionState.isCollecting = true
        XCTAssertEqual(guards.strapRecordingOwner(otherThan: UUID()), .liveSession)
    }

    /// A night pulled from the strap for History's re-merge, or a workout's
    /// strap recovery, takes nothing while a workout the app died during
    /// owns the strap's recording: workout recovery rebuilds that workout
    /// with its route, and a download here moved its beats to Lost Sessions.
    func testAnotherSessionsPullLeavesAnInterruptedWorkoutsRecording() async throws {
        let radio = FakeStrapRadio()
        let start = Date().addingTimeInterval(-3600)
        radio.setRecording(ongoing: true, entryId: exerciseId(start))
        let collector = makeCollector(radio)
        collector.polarManager.deviceRecording.isRecordingOnDevice = true
        collector.recordingStore.persist(sessionId: UUID(), startTime: start, sessionType: .workout)
        let night = completeNight(startingAt: Date().addingTimeInterval(-30 * 3600))
        _ = try archive.archive(night, skipSameNightMerge: true)

        let pulled = await collector.recovery.pullStrapRecording(for: night, transfer: collector.polarManager.recording.beginTransfer())

        XCTAssertNil(pulled)
        XCTAssertFalse(radio.calls.contains(.stopRecording))
        XCTAssertFalse(fetched(radio))
    }

    /// Recover takes nothing a paused night or a night awaiting acceptance
    /// owns, as it takes nothing a live session or an interrupted workout
    /// owns.
    func testRecoverLeavesAPausedOrPendingNightsRecordingAlone() async {
        let setups: [(name: String, apply: (RRCollector) -> Void)] = [
            ("paused night", { collector in
                collector.streamingLifecycle.isPaused = true
                collector.streamingLifecycle.pausedSession = HRVSession(sessionType: .overnight)
            }),
            ("awaiting acceptance", { collector in
                collector.sessionState.currentSession = HRVSession(sessionType: .overnight)
                collector.sessionState.needsAcceptance = true
            })
        ]
        for setup in setups {
            let radio = FakeStrapRadio()
            radio.setRecording(ongoing: true, entryId: exerciseId(Date().addingTimeInterval(-3600)))
            let collector = makeCollector(radio)
            collector.polarManager.deviceRecording.isRecordingOnDevice = true
            setup.apply(collector)
            XCTAssertFalse(collector.offersStrapRecovery, setup.name)
            do {
                _ = try await collector.recovery.recoverFromDevice()
                XCTFail("Recover took the recording of a \(setup.name)")
            } catch {
                XCTAssertEqual(error as? RRCollector.CollectorError, .alreadyRecording, setup.name)
            }
            XCTAssertFalse(radio.calls.contains(.stopRecording), setup.name)
        }
    }

    // MARK: - The same night is not offered on every connect

    /// The strap keeps a downloaded recording as a backup; it is neither
    /// offered on the Record screen nor recovered a second time.
    func testADownloadedRecordingIsNotOfferedOrRecoveredAgain() async throws {
        let radio = FakeStrapRadio()
        let collector = makeCollector(radio)
        let start = Date().addingTimeInterval(-3600)
        collector.polarManager.deviceRecording.hasStoredExercise = true
        collector.polarManager.deviceRecording.storedExerciseDate = start
        XCTAssertTrue(collector.strapGuards.hasUnrecoveredData, "never downloaded: the user's missing data")

        collector.polarManager.deviceRecording.downloadLedger.markSaved(recordingStartedAt: start)
        XCTAssertTrue(
            collector.strapGuards.hasUnrecoveredData,
            "downloaded but stored nowhere on the device: still the user's missing data"
        )
        _ = try archive.archive(completeNight(startingAt: start), skipSameNightMerge: true)

        XCTAssertFalse(collector.strapGuards.hasUnrecoveredData)
        XCTAssertFalse(collector.offersStrapRecovery)
        do {
            _ = try await collector.recovery.recoverFromDevice()
            XCTFail("an already-saved recording was recovered again")
        } catch {
            XCTAssertEqual(error as? RRCollector.CollectorError, .strapRecordingAlreadySaved)
        }
        XCTAssertFalse(fetched(radio))
    }

    // MARK: - A download is saved only once its beats are on disk

    /// The app dies after the morning download and before the strap's beats
    /// reach a backup: only the night's streaming backup, dated by the
    /// night's start, is on disk, and it holds only the beats that arrived
    /// live. The strap's copy is still the user's missing data, so the next
    /// arming does not clear it.
    func testADownloadNotYetBackedUpStaysRecoverable() async throws {
        let radio = FakeStrapRadio()
        let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 8 * 3600).rounded(.down))
        radio.addExercise(entryId: exerciseId(start), date: start, rrMs: Array(repeating: 900, count: 2_000))
        let collector = makeCollector(radio)
        ledgerFromBeforeTheRecordings(of: collector)
        _ = try collector.morning.rawBackup.backup(points: liveStream(), sessionId: UUID(), captureDate: start)

        _ = try await collector.polarManager.recording.fetchRecording(recordedSince: nil, budget: .unattended, transfer: collector.polarManager.recording.beginTransfer())

        XCTAssertFalse(collector.strapGuards.isStrapRecordingSaved(startedAt: start), "the strap's beats are only in memory")
        XCTAssertTrue(collector.strapGuards.hasUnrecoveredData)
    }

    /// A backup of the downloaded night that cannot be written leaves the
    /// recording off the saved record and is shown; once one is written, the
    /// recording is saved.
    func testAFailedBackupOfTheDownloadedNightIsNotSaved() async throws {
        let radio = FakeStrapRadio()
        let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 8 * 3600).rounded(.down))
        radio.addExercise(entryId: exerciseId(start), date: start, rrMs: Array(repeating: 900, count: 2_000))
        let collector = makeCollector(radio)
        ledgerFromBeforeTheRecordings(of: collector)
        let night = completeNight(startingAt: start.addingTimeInterval(-60))
        let backup = collector.morning.rawBackup
        _ = try backup.backup(points: liveStream(), sessionId: night.id, captureDate: night.startDate)
        let recording = try await collector.polarManager.recording.fetchRecording(recordedSince: night.startDate, budget: .unattended, transfer: collector.polarManager.recording.beginTransfer())
        let strapBeats = recording.points(onClockOf: night.startDate)

        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: backup.backupDirectory.path)
        await collector.overnightStreaming.keepDownloadedNight(strapBeats, chosen: strapBeats, usedDevice: true, baseSession: night)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: backup.backupDirectory.path)

        XCTAssertFalse(collector.strapGuards.isStrapRecordingSaved(startedAt: start), "no backup holds the strap's beats")
        XCTAssertNotNil(collector.sessionState.lastError, "the failed backup is shown")
        await collector.overnightStreaming.keepDownloadedNight(strapBeats, chosen: strapBeats, usedDevice: true, baseSession: night)
        XCTAssertTrue(collector.strapGuards.isStrapRecordingSaved(startedAt: start))
    }

    /// A clean night whose stream holds a few more beats than the strap's
    /// file: the night is scored on the strap's beats, which cannot replace
    /// the larger stream backup and go to one of their own. Once the night is
    /// saved, that copy goes, and no lost session is left behind for it.
    func testASavedNightScoredOnASlightlyShorterStrapFileLeavesNoLostSession() async throws {
        let radio = FakeStrapRadio()
        let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 8 * 3600).rounded(.down))
        radio.addExercise(entryId: exerciseId(start), date: start, rrMs: Array(repeating: 900, count: 2_000))
        let collector = makeCollector(radio)
        ledgerFromBeforeTheRecordings(of: collector)
        var night = completeNight(startingAt: start.addingTimeInterval(-60))
        let backup = collector.morning.rawBackup
        let stream = (0 ..< 2_050).map { RRPoint(t_ms: Int64($0) * 900, rr_ms: 900) }
        _ = try backup.backup(points: stream, sessionId: night.id, captureDate: night.startDate)
        let recording = try await collector.polarManager.recording.fetchRecording(recordedSince: night.startDate, budget: .unattended, transfer: collector.polarManager.recording.beginTransfer())
        let strapBeats = recording.points(onClockOf: night.startDate)
        night.rrSeries = RRSeries(points: strapBeats, sessionId: night.id, startDate: night.startDate)

        await collector.overnightStreaming.keepDownloadedNight(strapBeats, chosen: strapBeats, usedDevice: true, baseSession: night)
        XCTAssertTrue(collector.strapGuards.isStrapRecordingSaved(startedAt: start), "the strap's beats are backed up")
        collector.morning.archiveForReview(night)

        XCTAssertEqual(backup.allBackups().map(\.id), [night.id], "a second backup of the saved night is left for Lost Sessions")
    }

    /// A download ledger whose record began before every recording in these
    /// tests, so none of them falls back to the rule for recordings older
    /// than the record (`StrapDownloadLedger.predatesRecord`).
    private func ledgerFromBeforeTheRecordings(of collector: RRCollector) {
        let defaults = UserDefaults(suiteName: "StrapRecoveryFlowTests-\(UUID().uuidString)") ?? .standard
        defaults.set(Date.distantPast, forKey: "strapDownloadLedgerSince")
        collector.polarManager.deviceRecording.downloadLedger = StrapDownloadLedger(defaults: defaults)
    }

    /// Beats that arrived live over Bluetooth, fewer than the strap recorded.
    private func liveStream() -> [RRPoint] {
        (0 ..< 500).map { RRPoint(t_ms: Int64($0) * 900, rr_ms: 900) }
    }

    // MARK: - Which archived night a download belongs to

    /// A finished night is never taken for the strap's unfinished recording,
    /// whatever its score: a 0.8 on the 0-10 scale is a real bad night, and
    /// a night scored before the composite score existed has no score at all.
    func testAFinishedNightIsNotTakenForTheRecordingWhateverItsScore() throws {
        let collector = makeCollector(FakeStrapRadio())
        var night = completeNight(startingAt: Date().addingTimeInterval(-9 * 3600))
        night.deviceProvenance = collector.deviceRecording.deviceRecordingProvenance()
        _ = try archive.archive(night, skipSameNightMerge: true)
        XCTAssertNil(archive.store.entries.first { $0.sessionId == night.id }?.recoveryScore, "the fixture should be a night with no score")

        XCTAssertNil(collector.deviceRecording.resolveBaseSession(), "a finished night was taken for the strap's recording")
    }

    /// The night the strap was recording, still unfinished in the archive
    /// after the app lost its recording state, is the one the download joins.
    func testTheUnfinishedStrapNightIsTheOneTheDownloadJoins() throws {
        let collector = makeCollector(FakeStrapRadio())
        var night = completeNight(startingAt: Date().addingTimeInterval(-8 * 3600))
        night.state = .failed
        night.deviceProvenance = collector.deviceRecording.deviceRecordingProvenance()
        _ = try archive.archive(night, skipSameNightMerge: true)

        XCTAssertEqual(collector.deviceRecording.resolveBaseSession()?.id, night.id)
    }

    func testOnlyAStrapRecordedNightThatNeverFinishedIsUnfinished() {
        let strap = DeviceProvenance.current(deviceId: deviceId, deviceModel: "H10", deviceType: .h10, firmwareVersion: nil, recordingMode: .deviceInternal)
        var night = completeNight()
        night.deviceProvenance = strap
        for (state, unfinished) in [(HRVSession.SessionState.collecting, true), (.analyzing, true), (.failed, true), (.complete, false), (.paused, false)] {
            night.state = state
            XCTAssertEqual(DeviceRecordingSession.isUnfinishedStrapNight(night), unfinished, "\(state)")
        }
        night.state = .collecting
        night.deviceProvenance = nil
        XCTAssertFalse(DeviceRecordingSession.isUnfinishedStrapNight(night), "a night with no strap provenance")
        night.deviceProvenance = strap
        night.sessionType = .nap
        XCTAssertFalse(DeviceRecordingSession.isUnfinishedStrapNight(night), "a nap")
    }

    // MARK: - Discard after Recover

    /// A night new to the archive is saved for review with the id Discard
    /// takes back out; Recover saves through the same path.
    func testANightSavedForReviewIsTheOneDiscardRemoves() async throws {
        let collector = makeCollector(FakeStrapRadio())
        let night = completeNight()
        collector.sessionState.currentSession = night
        collector.sessionState.needsAcceptance = true

        collector.morning.archiveForReview(night)
        XCTAssertEqual(collector.sessionState.reviewArchivedSessionId, night.id)
        await collector.rejectSession()

        XCTAssertFalse(archive.store.entries.contains { $0.sessionId == night.id }, "Discard left the recovered night in History")
    }

    /// A strap armed two hours into a night was downloaded into that night:
    /// the night was running when the recording began, so the recording is
    /// saved, though the night started long before it.
    func testALateArmedRecordingFiledIntoItsNightIsSaved() throws {
        let collector = makeCollector(FakeStrapRadio())
        let nightStart = Date().addingTimeInterval(-9 * 3600)
        let armed = nightStart.addingTimeInterval(2 * 3600)
        collector.polarManager.deviceRecording.downloadLedger.markSaved(recordingStartedAt: armed)
        XCTAssertFalse(collector.strapGuards.isStrapRecordingSaved(startedAt: armed), "stored nowhere on the device yet")

        _ = try archive.archive(completeNight(startingAt: nightStart), skipSameNightMerge: true)

        XCTAssertTrue(collector.strapGuards.isStrapRecordingSaved(startedAt: armed))
    }

    /// Only a night or nap that was running when the strap recording began
    /// holds it: a quick reading or a workout that ended a quarter of an
    /// hour before, or a night that ended then, does not.
    func testASessionThatEndedBeforeTheRecordingDoesNotHoldIt() throws {
        let collector = makeCollector(FakeStrapRadio())
        let armed = Date().addingTimeInterval(-3 * 3600)
        collector.polarManager.deviceRecording.downloadLedger.markSaved(recordingStartedAt: armed)
        for type in [SessionType.quick, .workout, .overnight] {
            var ended = completeNight(startingAt: armed.addingTimeInterval(-3600))
            ended.sessionType = type
            ended.endDate = armed.addingTimeInterval(-15 * 60)
            _ = try archive.archive(ended, skipSameNightMerge: true)
        }
        XCTAssertFalse(collector.strapGuards.isStrapRecordingSaved(startedAt: armed), "no saved session was running at the start")

        var nap = completeNight(startingAt: armed.addingTimeInterval(10 * 60))
        nap.sessionType = .nap
        nap.endDate = nil
        _ = try archive.archive(nap, skipSameNightMerge: true)
        XCTAssertTrue(collector.strapGuards.isStrapRecordingSaved(startedAt: armed), "a nap starting within the slack holds it")
    }

    /// A rebuild that starts over reuses a night only while its stored copy
    /// is the one it decoded: a rewrite under the same id (a newer iCloud
    /// copy) is another copy, decoded again.
    func testARewrittenNightIsAnotherCopyForTheRebuild() throws {
        let night = completeNight()
        _ = try archive.archive(night, skipSameNightMerge: true)
        let decoded = BaselineRebuilder.ArchivedCopy(try XCTUnwrap(archive.store.entries.first { $0.sessionId == night.id }))

        try archive.update(night.id, requestingReupload: false) { $0.notes = "from iCloud" }

        let rewritten = try XCTUnwrap(archive.store.entries.first { $0.sessionId == night.id }.map(BaselineRebuilder.ArchivedCopy.init))
        XCTAssertEqual(rewritten.sessionId, decoded.sessionId)
        XCTAssertNotEqual(rewritten, decoded, "the rewrite is not reused")
    }

    /// A night that was already archived is the user's existing record and
    /// is not marked as Discard's to remove.
    func testANightAlreadyArchivedIsNotMarkedForDiscard() throws {
        let collector = makeCollector(FakeStrapRadio())
        let night = completeNight()
        _ = try archive.archive(night, skipSameNightMerge: true)

        collector.morning.archiveForReview(night)

        XCTAssertNil(collector.sessionState.reviewArchivedSessionId)
    }

    // MARK: - The overnight gate

    /// A Skip tapped before the download: nothing is read, the strap is not
    /// left recording, and the Skip does not carry into the next night.
    func testASkippedNightIsStoppedAndTheSkipDoesNotCarryOver() async {
        let radio = FakeStrapRadio()
        let start = Date().addingTimeInterval(-8 * 3600)
        radio.setRecording(ongoing: true, entryId: exerciseId(start))
        radio.addExercise(entryId: exerciseId(start), date: start, rrMs: Array(repeating: 900, count: 500))
        let collector = makeCollector(radio)
        collector.polarManager.deviceRecording.isRecordingOnDevice = true
        collector.overnightRun.usesDeviceBackup = true
        collector.overnightRun.deviceFetchPolicy = .skipByUser

        let points = await collector.overnightStreaming.fetchNightFromStrap(
            baseSession: HRVSession(startDate: start), streamingPoints: [], isVeritySense: false
        )

        XCTAssertNil(points)
        XCTAssertFalse(fetched(radio))
        XCTAssertTrue(radio.calls.contains(.stopRecording), "a skipped night left the strap recording")
        XCTAssertEqual(collector.overnightRun.deviceFetchPolicy, .automatic, "the Skip would silently skip the next night")
    }

    /// A Skip tapped as the download finishes: the beats already downloaded
    /// are kept in a backup of their own, since the download is on record
    /// and the next arming would otherwise clear the strap's only copy.
    func testASkipAsTheDownloadFinishesKeepsTheDownloadedBeats() async {
        let radio = FakeStrapRadio()
        let start = Date().addingTimeInterval(-8 * 3600)
        radio.setRecording(ongoing: true, entryId: exerciseId(start))
        radio.addExercise(entryId: exerciseId(start), date: start, rrMs: Array(repeating: 900, count: 500))
        let collector = makeCollector(radio)
        collector.polarManager.deviceRecording.isRecordingOnDevice = true
        collector.overnightRun.usesDeviceBackup = true
        radio.onFetchExercise = { Task { @MainActor in collector.overnightRun.deviceFetchPolicy = .skipByUser } }

        let points = await collector.overnightStreaming.fetchNightFromStrap(
            baseSession: HRVSession(startDate: start), streamingPoints: [], isVeritySense: false
        )

        XCTAssertNil(points, "a skipped night must use the stream")
        collector.rawBackup.waitForQueuedWork()
        XCTAssertTrue(
            collector.rawBackup.allBackups().contains { $0.points.count == 500 },
            "the downloaded strap beats were thrown away"
        )
    }

    /// A pause backs the strap's downloaded beats up before the analysis
    /// runs, as the morning stop does: a crash during the analysis must not
    /// leave the strap's night in memory only, with the download on record.
    func testAPauseBacksUpTheDownloadedNightBeforeAnalysis() async {
        let radio = FakeStrapRadio()
        let start = Date().addingTimeInterval(-4 * 3600)
        radio.setRecording(ongoing: true, entryId: exerciseId(start))
        radio.addExercise(entryId: exerciseId(start), date: start, rrMs: Array(repeating: 900, count: 3000))
        let collector = makeCollector(radio)
        collector.polarManager.deviceRecording.isRecordingOnDevice = true
        collector.overnightRun.usesDeviceBackup = true
        let night = HRVSession(startDate: start)
        collector.sessionState.currentSession = night

        let gathered = await collector.overnightStreaming.gatherOvernightData()

        XCTAssertNotNil(gathered)
        collector.rawBackup.waitForQueuedWork()
        XCTAssertTrue(
            collector.rawBackup.allBackups().contains { $0.points.count >= 3000 },
            "the strap's night was held only in memory before the analysis"
        )
    }

    /// A pause whose download fails reports the strap's copy exactly as the
    /// morning does, rather than only logging it, and the copy shows as
    /// unrecovered.
    func testAFailedNightDownloadIsReportedNotSilent() async {
        let radio = FakeStrapRadio()
        let start = Date().addingTimeInterval(-3 * 3600)
        radio.setRecording(ongoing: true, entryId: exerciseId(start))
        radio.addExercise(entryId: exerciseId(start), date: start, rrMs: Array(repeating: 900, count: 500))
        radio.refuse("fetchExercise", times: 50, with: PolarErrors.deviceError(description: "transfer failed"))
        let collector = makeCollector(radio)
        collector.polarManager.deviceRecording.isRecordingOnDevice = true
        collector.overnightRun.usesDeviceBackup = true

        let points = await collector.overnightStreaming.fetchNightFromStrap(
            baseSession: HRVSession(startDate: start), streamingPoints: streamWithGap(minutes: 30), isVeritySense: false
        )

        XCTAssertNil(points)
        XCTAssertEqual(collector.sessionState.lastError as? RRCollector.CollectorError, .strapStillHoldsNight(missingMinutes: 30))
        XCTAssertTrue(collector.strapGuards.hasUnrecoveredData, "Resume would clear a copy nobody was told about")
    }

    /// A night whose arming never succeeded has no copy on the strap: the
    /// strap is neither stopped nor read for it, and no strap copy of the
    /// night is reported. An older recording the strap holds stays on it.
    func testANightThatNeverArmedTheStrapIsNotDownloaded() async {
        let radio = FakeStrapRadio()
        let lastNight = Date().addingTimeInterval(-30 * 3600)
        radio.addExercise(entryId: exerciseId(lastNight), date: lastNight, rrMs: Array(repeating: 900, count: 500))
        let collector = makeCollector(radio)
        collector.overnightRun.usesDeviceBackup = true
        collector.overnightRun.deviceBackupActive = false

        let points = await collector.overnightStreaming.fetchNightFromStrap(
            baseSession: HRVSession(startDate: Date().addingTimeInterval(-3 * 3600)),
            streamingPoints: streamWithGap(minutes: 30), isVeritySense: false
        )

        XCTAssertNil(points)
        XCTAssertFalse(fetched(radio))
        XCTAssertFalse(radio.calls.contains(.stopRecording))
        XCTAssertNil(collector.sessionState.lastError, "no strap copy of this night exists to recover")
    }

    /// The night's arming is read by the gate and then cleared with it.
    func testTheGateClearsTheNightsArming() async {
        let radio = FakeStrapRadio()
        let collector = makeCollector(radio)
        collector.overnightRun.usesDeviceBackup = true
        collector.overnightRun.deviceBackupActive = true
        collector.overnightRun.deviceFetchPolicy = .skipByUser

        _ = await collector.overnightStreaming.fetchNightFromStrap(
            baseSession: HRVSession(startDate: Date().addingTimeInterval(-3 * 3600)), streamingPoints: [], isVeritySense: false
        )

        XCTAssertFalse(collector.overnightRun.deviceBackupActive)
    }

    // MARK: - A strap the link dropped

    /// The workout's end, the morning and crash recovery all bring a dropped
    /// strap back the same way, and read what it is recording before
    /// deciding anything from those flags.
    func testADroppedStrapIsBroughtBackAndReadBeforeTheTransfer() async {
        let radio = FakeStrapRadio()
        radio.setRecording(ongoing: true, entryId: exerciseId(Date().addingTimeInterval(-1800)))
        let manager = PolarManager(radio: radio)
        manager.pairings.knownDevices = []
        Task { @MainActor in
            await sleepQuietly(200_000_000, context: "test reconnect")
            manager.linkEvents.apply(.connected(deviceId: self.deviceId, name: "Polar H10 RECOVERY"))
            manager.linkState.readiness.settleWithoutSummary()
        }

        let back = await manager.recording.reconnectForTransfer(manager.recording.beginTransfer())

        XCTAssertTrue(back)
        XCTAssertTrue(manager.isRecordingOnDevice, "the strap's own status was not read after the reconnect")
    }

    // MARK: - Helpers

    private func completeNight(startingAt start: Date = Date().addingTimeInterval(-9 * 3600)) -> HRVSession {
        let id = UUID()
        let points = (0 ..< 200).map { RRPoint(t_ms: Int64($0) * 1000, rr_ms: $0 % 2 == 0 ? 990 : 1010) }
        return HRVSession(
            id: id, startDate: start, endDate: start.addingTimeInterval(7 * 3600), state: .complete,
            sessionType: .overnight, rrSeries: RRSeries(points: points, sessionId: id, startDate: start),
            analysisResult: nil, artifactFlags: nil
        )
    }

    /// Streamed beats whose wall clock jumps `minutes` halfway: the link
    /// dropped and nothing arrived.
    private func streamWithGap(minutes: Int) -> [RRPoint] {
        (0 ..< 400).map { index in
            let t = Int64(index) * 1000
            let wall = index < 200 ? t : t + Int64(minutes) * 60_000
            return RRPoint(t_ms: t, rr_ms: 1000, wallClockMs: wall, hr: 60)
        }
    }
}

// MARK: - Host isolation

/// The app's key for the interrupted-session prompts the user dismissed
/// (`PersistedRecordingState.dismissedKey`, private there).
private let hostDismissedInterruptionsKey = "RRCollector.dismissedInterruptedSessionIds"

extension XCTestCase {
    /// Runs the rest of the test against no persisted recording and no live
    /// workout, and puts the app host's own back in teardown.
    ///
    /// The collector's recording, discard and recovery flows read and write
    /// process-global state: the persisted recording state in
    /// `UserDefaults.standard` (which `rejectSession` and
    /// `PersistedRecordingState.clear()` wipe, with the dismissed-prompt
    /// list), and the live workout recorder behind
    /// `AppDependencies.current.app.recorderBox`. On a test host holding a
    /// real interrupted night or a running workout, a test would read them
    /// and wipe the night's record.
    @MainActor
    func isolateFromHostRecordingState() {
        let savedState = PersistedRecordingState.load()
        let savedDismissed = UserDefaults.standard.stringArray(forKey: hostDismissedInterruptionsKey)
        PersistedRecordingState.clear()
        let dependencies = AppDependencies()
        dependencies.overrides.recorderBox = RecorderBox(services: WorkoutServices(.current))
        let installed = AppDependencies.install(dependencies)
        addTeardownBlock { @MainActor in
            installed.end()
            PersistedRecordingState.clear()
            if let savedState {
                PersistedRecordingState.save(savedState)
            }
            UserDefaults.standard.set(savedDismissed, forKey: hostDismissedInterruptionsKey)
        }
    }
}

extension RRCollector {
    /// A collector whose acceptance service sends nothing to iCloud: the
    /// default one uploads accepted nights and deletes the live backup of a
    /// rejected one through the host's `CloudKitSyncManager`. Its raw backups
    /// live in a folder of their own, so backups other tests left in the
    /// shared one never count as this collector's, its baseline in a file
    /// of its own, so an accepted night never joins the host's baseline, and
    /// its settings in a file of its own on fresh-install defaults, so the
    /// host's settings listeners never act on what the test does.
    static func withoutCloudAcceptance(polarManager: PolarManager, archive: SessionArchive) -> RRCollector {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("RRBackup-\(UUID().uuidString)", isDirectory: true)
        let settingsManager = SettingsManager(settingsURL: storage.deletingLastPathComponent()
            .appendingPathComponent("Settings-\(storage.lastPathComponent).json"))
        let healthKit = HealthKitManager.forTests(settingsProvider: { [settingsManager] in settingsManager.settingsSnapshot })
        let rawBackup = RawRRBackup(directory: storage)
        let baselineTracker = BaselineTracker(baselineFile: storage.deletingLastPathComponent()
            .appendingPathComponent("HRVBaseline-\(storage.lastPathComponent).json"))
        let acceptance = SessionAcceptanceService(
            archive: archive, healthKit: healthKit.service, baselineTracker: baselineTracker, rawBackup: rawBackup,
            onCloudSync: { _ in }, onCloudDelete: { _ in }
        )
        return RRCollector(
            polarManager: polarManager, healthKit: healthKit, archive: archive, rawBackup: rawBackup,
            baselineTracker: baselineTracker,
            settingsManager: settingsManager, acceptanceService: acceptance,
            services: CollectorServices(.current)
        )
    }
}

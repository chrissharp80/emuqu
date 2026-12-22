@testable import Emuqu
import PolarBleSdk
import XCTest

/// Arming the H10's own recording for a night, driven against a strap that
/// isn't there, from a field log: an H10 at 10 % refused the
/// start with Polar's BATTERY_TOO_LOW, nothing was retried or shown all
/// night, and the morning stop woke the arming loop into clearing and
/// starting the strap during the morning download.
@MainActor
final class StrapArmingTests: XCTestCase {
    private let deviceId = "H10-ARMING"
    private lazy var directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("StrapArmingTests-\(UUID().uuidString)", isDirectory: true)
    private lazy var archive = SessionArchive(directory: directory)
    private var collectors: [RRCollector] = []
    /// The host's recording state, set aside so a recording left by an
    /// earlier suite or by the app does not own the strap in these tests,
    /// and put back in `tearDown`.
    private var hostRecordingState: HostDefaults?

    override func setUp() async throws {
        try await super.setUp()
        hostRecordingState = HostDefaults.setAside(HostDefaults.recordingState)
    }

    override func tearDown() async throws {
        for collector in collectors { await collector.overnightStreaming.endDeviceRecordingArming() }
        collectors = []
        PersistedRecordingState.clear()
        hostRecordingState?.restore()
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            // swallow-ok: a test that archived nothing leaves no directory to remove.
        }
        try await super.tearDown()
    }

    private func linkedManager(_ radio: FakeStrapRadio) -> PolarManager {
        let manager = PolarManager(radio: radio)
        manager.connectForTest(id: deviceId, type: .h10)
        manager.linkState.readiness.linkEstablished()
        manager.linkState.readiness.settleWithoutSummary()
        manager.deviceRecording.downloadLedger = StrapDownloadLedger(
            defaults: UserDefaults(suiteName: "StrapArmingTests-\(UUID().uuidString)") ?? .standard
        )
        manager.deviceRecording.verityLedger = VerityRecordingLedger(
            defaults: UserDefaults(suiteName: "StrapArmingTests-verity-\(UUID().uuidString)") ?? .standard
        )
        return manager
    }

    /// A night streaming with its arming loop running.
    private func armingNight(_ radio: FakeStrapRadio, battery: Int? = nil) -> RRCollector {
        let manager = linkedManager(radio)
        manager.linkState.batteryLevel = battery
        let collector = RRCollector(
            polarManager: manager, healthKit: HealthKitManager.forTests(), archive: archive,
            rawBackup: TestCollectorStores.rawBackup(in: directory), baselineTracker: TestCollectorStores.baselineTracker(in: directory),
            settingsManager: AppDependencies.current.app.settingsManager, services: CollectorServices(.current)
        )
        collectors.append(collector)
        collector.overnightRun.armingRetryInterval = 0.05
        collector.overnightRun.usesDeviceBackup = true
        collector.streamingLifecycle.isOvernightStreaming = true
        collector.overnightStreaming.launchDeviceRecordingLoop()
        return collector
    }

    private func starts(_ radio: FakeStrapRadio) -> Int {
        radio.calls.filter { if case .startRecording = $0 { return true } else { return false } }.count
    }

    private func exerciseId(_ start: Date) -> String {
        StrapExerciseDecoder.exerciseId(at: start)
    }

    // MARK: - A low battery

    /// Polar's BATTERY_TOO_LOW (PFTP 209) ends arming for the night: the user
    /// is told at once, with the level the strap reported, and nothing is
    /// tried again until the strap reports more charge.
    func testABatteryRefusalIsShownAndNotRetriedUntilTheBatteryRises() async throws {
        let radio = FakeStrapRadio()
        radio.refuse("startRecording", times: 1, with: BlePsFtpException.responseError(errorCode: 209))
        let collector = armingNight(radio, battery: 10)

        try await waitUntil { self.starts(radio) == 1 && collector.sessionState.lastError != nil }
        guard case .strapBatteryTooLow(percent: 10)? = collector.sessionState.lastError as? PolarManager.PolarError else {
            return XCTFail("expected the low-battery notice, got \(String(describing: collector.sessionState.lastError))")
        }
        XCTAssertTrue(collector.sessionState.lastError?.localizedDescription.contains("10") == true, "the notice names the level")

        collector.polarManager.linkRuntime.signal.fire()
        await sleepQuietly(400_000_000, context: "several retry intervals")
        XCTAssertEqual(starts(radio), 1, "the strap was asked again on the same battery")

        collector.polarManager.linkState.batteryLevel = 100
        try await waitUntil { collector.overnightRun.deviceBackupActive }
        XCTAssertEqual(starts(radio), 2)
        XCTAssertNil(collector.sessionState.lastError, "the notice stayed after the strap armed")
    }

    func testTheSDKsBatteryRefusalIsRecognised() {
        XCTAssertTrue(StrapRecordingCoordinator.isBatteryTooLow(BlePsFtpException.responseError(errorCode: 209)))
        XCTAssertFalse(StrapRecordingCoordinator.isBatteryTooLow(BlePsFtpException.responseError(errorCode: 106)))
        XCTAssertFalse(StrapRecordingCoordinator.isBatteryTooLow(PolarErrors.notificationNotEnabled))
    }

    // MARK: - A refusal that clears up

    /// A refusal that can clear up is tried again on a timer, so a link that
    /// never changes does not strand the night streaming-only.
    func testATransientRefusalIsRetriedOnATimerWithAStableLink() async throws {
        let radio = FakeStrapRadio()
        radio.refuse("startRecording", times: 1, with: PolarErrors.deviceError(description: "busy"))
        let collector = armingNight(radio)

        try await waitUntil { collector.overnightRun.deviceBackupActive }

        XCTAssertEqual(starts(radio), 2, "armed on the retry, with no link change")
    }

    // MARK: - A strap that may not record to its own memory

    private func showsOwnMemoryNotice(_ collector: RRCollector) -> Bool {
        if case .strapMayNotRecordToOwnMemory? = collector.sessionState.lastError as? PolarManager.PolarError { return true }
        return false
    }

    /// An H10 refused as not offered: its offline data-type list never names
    /// what it records (exercises), so it is not asked and no notice shows.
    /// The arming keeps trying on its interval.
    func testAnH10RefusalShowsNoNoticeAndArmingKeepsTrying() async throws {
        let radio = FakeStrapRadio()
        radio.refuse("startRecording", times: 1_000, with: PolarErrors.operationNotSupported)
        radio.answerOfflineTypes([.acc])
        let collector = armingNight(radio)

        try await waitUntil { self.starts(radio) >= 3 }
        XCTAssertFalse(showsOwnMemoryNotice(collector), "an H10 was told it may not record to its own memory")
        XCTAssertEqual(radio.calls.filter { $0 == .availableOfflineTypes }.count, 0)
        XCTAssertFalse(collector.overnightRun.deviceBackupActive)
    }

    /// Only a strap whose overnight recording is offline PPI is asked for
    /// its offline data types.
    func testOnlyAVeritySenseRecordsOfflinePpi() {
        XCTAssertTrue(PolarDeviceType.veritySense.recordsOfflinePpi)
        XCTAssertFalse(PolarDeviceType.h10.recordsOfflinePpi)
    }

    /// Nothing about a strap that said "not offered" is kept: it is asked
    /// again and arms.
    func testANotOfferedAnswerIsNotKeptAcrossLinks() async throws {
        let radio = FakeStrapRadio()
        radio.refuse("startRecording", times: 1, with: PolarErrors.operationNotSupported)
        let collector = armingNight(radio)
        try await waitUntil { collector.overnightRun.deviceBackupActive }
        XCTAssertEqual(starts(radio), 2)
    }

    func testTheSDKsNotSupportedAnswerIsItsOwnRefusal() {
        XCTAssertEqual(StrapRecordingPolicy.startRefusal(for: PolarErrors.operationNotSupported), .notSupportedByStrap)
        XCTAssertEqual(StrapRecordingPolicy.startRefusal(for: PolarErrors.deviceError(description: "busy")), .retryable)
        XCTAssertTrue(StrapRecordingPolicy.strapMayNotRecordToOwnMemory(refusal: .notSupportedByStrap, offersOfflinePpi: false))
        XCTAssertFalse(StrapRecordingPolicy.strapMayNotRecordToOwnMemory(refusal: .notSupportedByStrap, offersOfflinePpi: nil))
        XCTAssertFalse(StrapRecordingPolicy.strapMayNotRecordToOwnMemory(refusal: .retryable, offersOfflinePpi: false))
    }

    // MARK: - The end of the night

    /// The morning stop changes the link signal while the night is still
    /// streaming. Once the night is marked ending, nothing arms.
    func testNothingArmsOnceTheNightIsEnding() async throws {
        let radio = FakeStrapRadio()
        radio.refuse("startRecording", times: 1_000, with: PolarErrors.deviceError(description: "busy"))
        let collector = armingNight(radio)
        try await waitUntil { self.starts(radio) >= 1 }

        await collector.overnightStreaming.endDeviceRecordingArming()
        let attempts = radio.calls.count
        collector.polarManager.linkRuntime.signal.fire()
        await sleepQuietly(300_000_000, context: "a link signal after the night began to end")

        XCTAssertEqual(radio.calls.count, attempts, "the strap was touched after the night began to end")
        XCTAssertNil(collector.overnightRun.armingTask)
    }

    /// The start itself refuses, before touching the strap, when its session
    /// no longer wants it or another transfer is using the strap. A transfer
    /// is waited out, not taken as the session ending: the refusal is one the
    /// arming's readiness wait tries again.
    func testAStartIsWithdrawnWhenTheSessionEndsAndWaitsWhileATransferRuns() async {
        let radio = FakeStrapRadio()
        let manager = linkedManager(radio)
        await assertWithdrawn { try await manager.recording.startFreshRecording(while: { false }) }
        manager.deviceRecording.transfersInFlight = 1
        do {
            try await manager.recording.startFreshRecording()
            XCTFail("a start ran over a transfer")
        } catch {
            XCTAssertTrue(StrapErrorClassifier.isNotReadyYet(error), "a busy strap ended the arming: \(error)")
            guard case .strapBusyWithTransfer? = error as? PolarManager.PolarError else {
                return XCTFail("a busy strap was reported as something else: \(error)")
            }
            XCTAssertNotEqual(
                error.localizedDescription, PolarManager.PolarError.featureNotReady("h10Recording").localizedDescription,
                "a busy strap is described as a strap that did not finish setting up"
            )
        }
        XCTAssertTrue(radio.calls.isEmpty, "the strap was touched: \(radio.calls)")
    }

    /// A workout started while a transfer holds the strap arms once the
    /// transfer is done, through the same readiness wait the arming uses:
    /// the first attempt is refused before it touches the strap, the wait
    /// holds it, and the attempt after the transfer arms.
    func testAnArmingWaitingOnATransferArmsWhenItEnds() async throws {
        let radio = FakeStrapRadio()
        let manager = linkedManager(radio)
        manager.deviceRecording.transfersInFlight = 1
        let attempts = AttemptCount()
        let arming = Task {
            try await manager.recording.link.whenFeatureUsable(.h10Recording, until: nil) {
                attempts.value += 1
                try await manager.recording.startFreshRecording()
            }
        }
        try await waitUntil { attempts.value >= 1 }
        XCTAssertFalse(radio.calls.contains { if case .startRecording = $0 { true } else { false } }, "armed over a transfer")
        manager.deviceRecording.transfersInFlight = 0
        manager.linkRuntime.signal.fire()
        try await arming.value
        XCTAssertGreaterThanOrEqual(attempts.value, 2, "armed without the refusal and the wait")
        XCTAssertTrue(radio.calls.contains { if case .startRecording = $0 { true } else { false } }, "never armed after the transfer")
    }

    // MARK: - Downloading what the strap holds while it is free

    /// Unasked, only this app's stored recording of a night the user kept
    /// is taken off the strap: one of a discarded night and one another app
    /// filed stay for the Recover card. Nothing is cleared or started.
    func testHeldRecordingsTakeOnlyKeptNightsOfThisApp() async throws {
        let radio = FakeStrapRadio()
        let keptNight = Date().addingTimeInterval(-20 * 3600)
        let discardedNight = Date().addingTimeInterval(-44 * 3600)
        radio.addExercise(entryId: exerciseId(keptNight), date: keptNight, rrMs: Array(repeating: 900, count: 700))
        radio.addExercise(entryId: exerciseId(discardedNight), date: discardedNight, rrMs: Array(repeating: 1000, count: 600))
        radio.addExercise(entryId: "polar-beat-session", date: discardedNight, rrMs: Array(repeating: 950, count: 500))
        let manager = linkedManager(radio)
        var rescued: [Int] = []
        manager.deviceRecording.onUnrecoveredDataRescued = { rescued.append($0.points.count); return UUID() }

        let saved = try await manager.recording.rescueHeldRecordings(
            belongsToKeptNight: { abs($0.timeIntervalSince(keptNight)) < 2 }
        )

        XCTAssertEqual(saved, 1)
        XCTAssertEqual(rescued, [700], "only the kept night's recording may be taken unasked")
        XCTAssertFalse(radio.calls.contains { if case .removeExercise = $0 { true } else { false } }, "the strap was cleared")
        XCTAssertEqual(starts(radio), 0, "a recording was started")
        XCTAssertEqual(manager.deviceRecording.transfersInFlight, 0)
    }

    /// A strap that is recording, perhaps for another app, is neither
    /// stopped nor downloaded from unasked, even with a kept night stored.
    func testHeldRecordingsLeaveARecordingStrapAlone() async throws {
        let radio = FakeStrapRadio()
        let keptNight = Date().addingTimeInterval(-20 * 3600)
        let now = Date().addingTimeInterval(-600)
        radio.addExercise(entryId: exerciseId(keptNight), date: keptNight, rrMs: Array(repeating: 900, count: 700))
        radio.addExercise(entryId: exerciseId(now), date: now, rrMs: Array(repeating: 1000, count: 60))
        radio.setRecording(ongoing: true, entryId: exerciseId(now))
        let manager = linkedManager(radio)
        var rescued: [Int] = []
        manager.deviceRecording.onUnrecoveredDataRescued = { rescued.append($0.points.count); return UUID() }

        let saved = try await manager.recording.rescueHeldRecordings(belongsToKeptNight: { _ in true })

        XCTAssertEqual(saved, 0)
        XCTAssertTrue(rescued.isEmpty, "a recording strap was downloaded from unasked")
        XCTAssertFalse(radio.calls.contains(.stopRecording), "a running recording was stopped unasked")
    }

    /// A strap still setting up cannot be asked anything: Discard says so at
    /// once and sends nothing, rather than waiting on commands it cannot
    /// answer yet.
    func testDiscardRefusesAStrapStillSettingUp() async {
        let radio = FakeStrapRadio()
        let lastNight = Date().addingTimeInterval(-20 * 3600)
        radio.addExercise(entryId: exerciseId(lastNight), date: lastNight, rrMs: Array(repeating: 900, count: 700))
        let manager = PolarManager(radio: radio)
        manager.connectForTest(id: deviceId, type: .h10)
        manager.linkState.readiness.linkEstablished()
        do {
            try await manager.recording.discardStoredExercises()
            XCTFail("the strap was asked to discard before it finished setting up")
        } catch {
            guard case PolarManager.PolarError.featureNotReady = error else { return XCTFail("unexpected \(error)") }
        }
        XCTAssertFalse(radio.calls.contains { if case .removeExercise = $0 { true } else { false } })
        XCTAssertFalse(radio.calls.contains(.requestRecordingStatus), "the strap was asked while still setting up")
    }

    /// Discard refuses while a download is taking recordings off the strap,
    /// which would lose the ones it has not saved yet.
    func testDiscardRefusesDuringADownload() async {
        let radio = FakeStrapRadio()
        let lastNight = Date().addingTimeInterval(-20 * 3600)
        radio.addExercise(entryId: exerciseId(lastNight), date: lastNight, rrMs: Array(repeating: 900, count: 700))
        let manager = linkedManager(radio)
        manager.deviceRecording.transfersInFlight = 1
        do {
            try await manager.recording.discardStoredExercises()
            XCTFail("the strap was cleared under a download")
        } catch {
            guard case PolarManager.PolarError.strapBusyWithTransfer = error else { return XCTFail("unexpected \(error)") }
        }
        XCTAssertFalse(radio.calls.contains { if case .removeExercise = $0 { true } else { false } })
    }

    /// A download refused while work holds the recorder runs when the last
    /// claim is released, not at the next link or foreground change.
    func testAHeldDownloadRunsWhenTheLastClaimIsReleased() async throws {
        let radio = FakeStrapRadio()
        let manager = linkedManager(radio)
        let collector = RRCollector(
            polarManager: manager, healthKit: HealthKitManager.forTests(), archive: archive,
            rawBackup: TestCollectorStores.rawBackup(in: directory), baselineTracker: TestCollectorStores.baselineTracker(in: directory),
            settingsManager: AppDependencies.current.app.settingsManager, services: CollectorServices(.current)
        )
        collectors.append(collector)
        collector.appIsInFront = { true }
        manager.deviceRecording.hasStoredExercise = true
        manager.deviceRecording.storedExerciseDate = Date().addingTimeInterval(-20 * 3600)
        XCTAssertTrue(collector.offersStrapRecovery, "the fixture expects a recording the app never saved on the strap")
        let first = collector.sessionState.claimRecorder()
        let second = collector.sessionState.claimRecorder()

        collector.downloadHeldStrapRecordings()
        XCTAssertNil(collector.heldStrapDownload, "a download started while work held the recorder")
        collector.sessionState.releaseRecorder(first)
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        XCTAssertNil(collector.heldStrapDownload, "a download started while a claim was still held")

        collector.sessionState.releaseRecorder(second)
        try await waitUntil { collector.heldStrapDownload != nil || radio.calls.contains(.listExercises) }
    }

    /// The download holds the strap as a transfer throughout, so an arming
    /// waits rather than stop, clear or start the strap under it.
    func testHeldRecordingsHoldTheStrapWhileTheyDownload() async throws {
        let radio = FakeStrapRadio()
        let lastNight = Date().addingTimeInterval(-20 * 3600)
        radio.addExercise(entryId: exerciseId(lastNight), date: lastNight, rrMs: Array(repeating: 900, count: 700))
        radio.hang("fetchExercise")
        let manager = linkedManager(radio)
        manager.deviceRecording.onUnrecoveredDataRescued = { _ in UUID() }
        let download = Task { try await manager.recording.rescueHeldRecordings(belongsToKeptNight: { _ in true }) }
        try await waitUntil { radio.calls.contains(.fetchExercise(entryId: self.exerciseId(lastNight))) }

        XCTAssertGreaterThan(manager.deviceRecording.transfersInFlight, 0, "the strap looked free mid-download")
        manager.recording.cancelShownTransfer()
        _ = await download.result
        XCTAssertEqual(manager.deviceRecording.transfersInFlight, 0)
    }

    /// The held download is one transfer for every recording it takes, so
    /// a Cancel that lands during the first one is not cleared when the next
    /// one begins, and the rest stay on the strap.
    func testACancelDuringTheFirstHeldRecordingStopsTheRest() async throws {
        let radio = FakeStrapRadio()
        let firstNight = Date().addingTimeInterval(-44 * 3600)
        let secondNight = Date().addingTimeInterval(-20 * 3600)
        radio.addExercise(entryId: exerciseId(firstNight), date: firstNight, rrMs: Array(repeating: 900, count: 700))
        radio.addExercise(entryId: exerciseId(secondNight), date: secondNight, rrMs: Array(repeating: 1000, count: 600))
        let manager = linkedManager(radio)
        manager.deviceRecording.onUnrecoveredDataRescued = { _ in UUID() }
        radio.onFetchExercise = { Task { @MainActor in manager.recording.cancelShownTransfer() } }

        do {
            _ = try await manager.recording.rescueHeldRecordings(belongsToKeptNight: { _ in true })
            XCTFail("a Cancel during the first download did not end the rescue")
        } catch {
            let fetches = radio.calls.filter { if case .fetchExercise = $0 { true } else { false } }
            XCTAssertEqual(fetches.count, 1, "the next recording was downloaded after the Cancel")
        }
        XCTAssertEqual(manager.deviceRecording.transfersInFlight, 0)
    }

    // MARK: - A recording that was never downloaded

    /// The clear before a start deletes every stored exercise, so one the app
    /// never downloaded is rescued first.
    func testAnUndownloadedRecordingIsRescuedBeforeTheClear() async throws {
        let radio = FakeStrapRadio()
        let lastNight = Date().addingTimeInterval(-20 * 3600)
        radio.addExercise(entryId: exerciseId(lastNight), date: lastNight, rrMs: Array(repeating: 900, count: 700))
        let manager = linkedManager(radio)
        var rescued: [RRPoint] = []
        manager.deviceRecording.onUnrecoveredDataRescued = { rescued = $0.points; return UUID() }

        try await manager.recording.startFreshRecording()

        XCTAssertEqual(rescued.count, 700, "an undownloaded night was deleted, not rescued")
        let id = exerciseId(lastNight)
        let fetchIndex = try XCTUnwrap(radio.calls.firstIndex(of: .fetchExercise(entryId: id)))
        let removeIndex = try XCTUnwrap(radio.calls.firstIndex(of: .removeExercise(entryId: id)))
        XCTAssertLessThan(fetchIndex, removeIndex)
    }

    /// The download worked but the rescue backup did not: the strap's copy is
    /// then the only one, so the start stops before the clear.
    func testAFailedRescueBackupStopsTheStartBeforeTheClear() async {
        let radio = FakeStrapRadio()
        let lastNight = Date().addingTimeInterval(-20 * 3600)
        radio.addExercise(entryId: exerciseId(lastNight), date: lastNight, rrMs: Array(repeating: 900, count: 700))
        let manager = linkedManager(radio)
        manager.deviceRecording.onUnrecoveredDataRescued = { _ in nil }

        do {
            try await manager.recording.startFreshRecording()
            XCTFail("armed, and cleared, over a recording whose backup failed")
        } catch {
            XCTAssertEqual(StrapRecordingPolicy.startRefusal(for: error), .undownloadedRecordingOnStrap)
        }
        XCTAssertTrue(radio.calls.contains(.fetchExercise(entryId: exerciseId(lastNight))))
        XCTAssertFalse(radio.calls.contains(.removeExercise(entryId: exerciseId(lastNight))))
        XCTAssertEqual(starts(radio), 0)
    }

    /// A recording already downloaded is the strap's backup copy and is
    /// cleared without another download.
    func testADownloadedRecordingIsClearedWithoutAnotherDownload() async throws {
        let radio = FakeStrapRadio()
        let lastNight = Date().addingTimeInterval(-20 * 3600)
        radio.addExercise(entryId: exerciseId(lastNight), date: lastNight, rrMs: Array(repeating: 900, count: 700))
        let manager = linkedManager(radio)
        manager.deviceRecording.downloadLedger.markSaved(recordingStartedAt: lastNight)

        try await manager.recording.startFreshRecording()

        XCTAssertFalse(radio.calls.contains(.fetchExercise(entryId: exerciseId(lastNight))))
        XCTAssertTrue(radio.calls.contains(.removeExercise(entryId: exerciseId(lastNight))))
    }

    /// One that cannot be downloaded is kept, and the strap is not armed.
    func testAnUndownloadableRecordingStopsTheStartInsteadOfBeingDeleted() async {
        let radio = FakeStrapRadio()
        let lastNight = Date().addingTimeInterval(-20 * 3600)
        radio.addExercise(entryId: exerciseId(lastNight), date: lastNight, rrMs: Array(repeating: 900, count: 700))
        radio.refuse("fetchExercise", times: 1_000, with: PolarErrors.deviceError(description: "transfer failed"))
        let manager = linkedManager(radio)

        do {
            try await manager.recording.startFreshRecording()
            XCTFail("armed over a recording that was never downloaded")
        } catch {
            XCTAssertEqual(StrapRecordingPolicy.startRefusal(for: error), .undownloadedRecordingOnStrap)
        }
        XCTAssertFalse(radio.calls.contains(.removeExercise(entryId: exerciseId(lastNight))))
        XCTAssertEqual(starts(radio), 0)
    }

    // MARK: - A recording the strap will not hand over

    /// From a field log: an H10 answered every download of a stored exercise
    /// with PFTP OPERATION_NOT_PERMITTED (106), which was retried for minutes
    /// at a time as a transient failure. No such file (103) means the file is
    /// not there; a timeout (108) can still clear up.
    func testTheStrapsFileAnswersAreClassifiedForWhatARetryCanChange() {
        XCTAssertEqual(StrapRecordingCoordinator.classify(BlePsFtpException.responseError(errorCode: 106)), .deterministic)
        XCTAssertEqual(StrapRecordingCoordinator.classify(BlePsFtpException.responseError(errorCode: 103)), .nothingListed)
        XCTAssertEqual(StrapRecordingCoordinator.classify(BlePsFtpException.responseError(errorCode: 108)), .transient)
        XCTAssertTrue(StrapRecordingCoordinator.strapWillNotHandOver(BlePsFtpException.responseError(errorCode: 106)))
        XCTAssertTrue(StrapRecordingCoordinator.strapWillNotHandOver(PolarManager.PolarError.noRecordingFound))
        XCTAssertFalse(StrapRecordingCoordinator.strapWillNotHandOver(PolarErrors.deviceError(description: "transfer failed")))
    }

    /// Only PFTP 103 and 106 mean the strap will not hand a file over. Any
    /// other file-transfer answer, such as 201 or 205, stays a retryable
    /// failure, so an H10 exercise is never marked refused and cleared on it.
    func testOnlyNoSuchFileAndNotPermittedMeanTheStrapWillNotHandOver() {
        XCTAssertFalse(StrapRecordingCoordinator.strapWillNotHandOver(BlePsFtpException.responseError(errorCode: 201)))
        XCTAssertFalse(StrapRecordingCoordinator.strapWillNotHandOver(BlePsFtpException.responseError(errorCode: 205)))
        XCTAssertEqual(StrapRecordingCoordinator.classify(BlePsFtpException.responseError(errorCode: 201)), .transient)
    }

    /// The SDK's `listExercises` rethrows any error as
    /// `deviceError(description: "\(error)")`, so its not-ready refusal reaches
    /// the app only as text. Built here exactly as the SDK builds it, from the
    /// SDK's own enum: an SDK version that names or describes the case
    /// differently fails this test instead of turning a retry into a failure.
    func testTheSDKsWrappedNotReadyRefusalReadsAsNotReady() {
        let wrapped = PolarErrors.deviceError(description: "\(PolarErrors.notificationNotEnabled)")
        XCTAssertTrue(StrapErrorClassifier.isNotReadyYet(wrapped))
    }

    /// The same night: the arming waited 50 minutes on that file, so the
    /// strap's own recording started late. A file the strap refuses is asked
    /// for once, and the night's recording starts over it.
    func testARecordingTheStrapRefusesDoesNotHoldUpTheNightsRecording() async throws {
        let radio = FakeStrapRadio()
        let morning = Date().addingTimeInterval(-11 * 3600)
        let id = exerciseId(morning)
        radio.addExercise(entryId: id, date: morning, rrMs: Array(repeating: 900, count: 700))
        radio.refuse("fetchExercise", times: 1_000, with: BlePsFtpException.responseError(errorCode: 106))
        let manager = linkedManager(radio)

        try await manager.recording.startFreshRecording()

        XCTAssertEqual(starts(radio), 1, "the night's recording did not start")
        XCTAssertEqual(radio.calls.filter { $0 == .fetchExercise(entryId: id) }.count, 1, "a refused file was asked for again")
        XCTAssertTrue(manager.deviceRecording.refusedExerciseIds.contains(id))
    }

    /// The unasked download leaves a refused recording on the strap, does not
    /// fail over it, and does not ask for it again this run.
    func testTheUnaskedDownloadAsksForARefusedRecordingOnce() async throws {
        let radio = FakeStrapRadio()
        let lastNight = Date().addingTimeInterval(-20 * 3600)
        let id = exerciseId(lastNight)
        radio.addExercise(entryId: id, date: lastNight, rrMs: Array(repeating: 900, count: 700))
        radio.refuse("fetchExercise", times: 1_000, with: BlePsFtpException.responseError(errorCode: 106))
        let manager = linkedManager(radio)
        manager.deviceRecording.onUnrecoveredDataRescued = { _ in UUID() }

        let first = try await manager.recording.rescueHeldRecordings(belongsToKeptNight: { _ in true })
        let second = try await manager.recording.rescueHeldRecordings(belongsToKeptNight: { _ in true })

        XCTAssertEqual(first + second, 0)
        XCTAssertEqual(radio.calls.filter { $0 == .fetchExercise(entryId: id) }.count, 1, "a refused file was asked for again")
    }

    /// Same night: Discard was refused and the arming waited because the
    /// unasked download held the strap. Both end it instead.
    func testAnArmingEndsTheUnaskedDownloadInsteadOfWaitingOnIt() async throws {
        let radio = FakeStrapRadio()
        let (manager, download) = try await managerMidUnaskedDownload(radio)

        let arming = Task { try await manager.recording.startFreshRecording() }
        try await waitUntil { download.isCancelled }
        await download.value
        radio.release("fetchExercise")
        try await arming.value

        XCTAssertEqual(starts(radio), 1, "the arming waited on the unasked download")
    }

    func testDiscardEndsTheUnaskedDownloadInsteadOfRefusing() async throws {
        let radio = FakeStrapRadio()
        let (manager, download) = try await managerMidUnaskedDownload(radio)

        let discard = Task { try await manager.recording.discardStoredExercises() }
        try await waitUntil { download.isCancelled }
        await download.value
        radio.release("fetchExercise")
        try await discard.value

        XCTAssertTrue(radio.calls.contains { if case .removeExercise = $0 { true } else { false } }, "Discard did not clear the strap")
    }

    /// A strap whose unasked download is stuck mid-transfer, registered the
    /// way RRCollector registers it.
    private func managerMidUnaskedDownload(_ radio: FakeStrapRadio) async throws -> (PolarManager, Task<Void, Never>) {
        let lastNight = Date().addingTimeInterval(-20 * 3600)
        radio.addExercise(entryId: exerciseId(lastNight), date: lastNight, rrMs: Array(repeating: 900, count: 700))
        radio.hang("fetchExercise")
        let manager = linkedManager(radio)
        manager.deviceRecording.onUnrecoveredDataRescued = { _ in UUID() }
        let recording = manager.recording
        let download = Task { _ = try? await recording.rescueHeldRecordings(belongsToKeptNight: { _ in true }) }
        manager.deviceRecording.unaskedDownload = download
        try await waitUntil { radio.calls.contains(.fetchExercise(entryId: self.exerciseId(lastNight))) }
        return (manager, download)
    }

    // MARK: - Helpers

    private func assertWithdrawn(_ start: () async throws -> Void) async {
        do {
            try await start()
            XCTFail("the start was not withdrawn")
        } catch {
            XCTAssertTrue(error is CancellationError, "unexpected \(error)")
        }
    }

    private func waitUntil(timeout: TimeInterval = 20, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(TestTiming.s(timeout))
        while !condition() {
            if Date() > deadline { XCTFail("condition not met within \(Int(timeout)) s"); return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

/// How many times an operation under the readiness wait ran.
@MainActor
private final class AttemptCount {
    var value = 0
}

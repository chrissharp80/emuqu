@testable import Emuqu
import XCTest

/// A strap workout whose stream held every beat is saved and shown without
/// waiting on the strap. On a phone the H10's status query for the stop of
/// its own recording went unanswered, and "Saving workout…" spun until the
/// 45 s deadline ran out. The strap's recording is stopped after the save,
/// holding the strap so a new workout's arming waits for it.
@MainActor
final class WorkoutSaveStrapWaitTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("WorkoutSaveStrapWaitTests-\(UUID().uuidString)", isDirectory: true)
    /// The collector behind each recorder, held for the test's length.
    private var collectors: [RRCollector] = []

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        isolateFromHostRecordingState()
    }

    override func tearDown() async throws {
        collectors = []
        try FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    /// A fresh defaults suite for the download ledger, removed when the test ends.
    private func isolatedDefaults() -> UserDefaults {
        let name = "WorkoutSaveStrapWaitTests-\(UUID().uuidString)"
        addTeardownBlock { @MainActor in UserDefaults.standard.removePersistentDomain(forName: name) }
        guard let defaults = UserDefaults(suiteName: name) else {
            XCTFail("Could not open the defaults suite \(name); the ledger would share the host's")
            return .standard
        }
        return defaults
    }

    /// An H10 linked and recording this workout's backup since `start`;
    /// `silent` never answers a status query.
    private func armedStrap(since start: Date, silent: Bool) -> (PolarManager, FakeStrapRadio) {
        let radio = FakeStrapRadio()
        radio.setRecording(ongoing: true, entryId: StrapExerciseDecoder.exerciseId(at: start))
        if silent { radio.hang("requestRecordingStatus") }
        let manager = PolarManager(radio: radio)
        manager.deviceRecording.downloadLedger = StrapDownloadLedger(defaults: isolatedDefaults())
        manager.deviceRecording.verityLedger = VerityRecordingLedger(defaults: isolatedDefaults())
        manager.connectForTest(id: "H10-SAVE", type: .h10)
        manager.linkState.readiness.linkEstablished()
        manager.linkState.readiness.settleWithoutSummary()
        manager.deviceRecording.recordingState = .recording
        manager.deviceRecording.isRecordingOnDevice = true
        return (manager, radio)
    }

    /// A strap workout of 10 minutes whose stream holds every beat, recording
    /// on `manager`, with its recorder in `.recording`.
    private func recordingWorkout(on manager: PolarManager, since start: Date) -> (WorkoutRecorder, HRVSession) {
        let collector = RRCollector(
            polarManager: manager, healthKit: HealthKitManager.forTests(),
            archive: SessionArchive(directory: directory.appendingPathComponent("archive", isDirectory: true)),
            rawBackup: TestCollectorStores.rawBackup(in: directory),
            baselineTracker: TestCollectorStores.baselineTracker(in: directory),
            settingsManager: AppDependencies.current.app.settingsManager,
            services: CollectorServices(.current)
        )
        collectors.append(collector)
        let recorder = WorkoutRecorder(core: collector.recordingCore, conversation: VoiceConversationController.shared, services: TestCollectorStores.workoutServices(in: directory))
        var session = HRVSession(sessionType: .workout)
        session.workoutMetadata = WorkoutMetadata(sport: .run)
        recorder.lifecycle.activeHRSource = .strap
        recorder.lifecycle.deviceBackupArmedAt = start
        recorder.lifecycle.currentSession = session
        recorder.lifecycle.sessionStartDate = start
        recorder.lifecycle.elapsedSeconds = 600
        recorder.lifecycle.phase = .recording
        collector.recordingCore.strapStream._streamedRRPoints = (0 ..< 600).map { RRPoint(t_ms: Int64($0) * 1000, rr_ms: 1000) }
        return (recorder, session)
    }

    func testAStreamThatHeldEveryBeatIsShownWhileTheStrapDoesNotAnswer() async throws {
        let start = Date().addingTimeInterval(-600)
        let (manager, radio) = armedStrap(since: start, silent: true)
        let (recorder, session) = recordingWorkout(on: manager, since: start)

        let stopping = Task { await recorder.stop() }
        // Well inside the 45 s the stop gives a silent strap: a save that
        // waited on it would still be finalizing here. Not tighter, since the
        // first save in a busy test process can take seconds.
        let deadline = Date().addingTimeInterval(30)
        while recorder.lifecycle.phase != .finished, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        XCTAssertEqual(recorder.lifecycle.phase, .finished, "the summary waited on a strap that does not answer")
        XCTAssertEqual(recorder.lifecycle.finishedSession?.id, session.id)
        XCTAssertEqual(
            manager.deviceRecording.transfersInFlight, 1,
            "the stop after the save holds the strap, so a new workout's arming waits for it"
        )
        XCTAssertThrowsError(try manager.recording.requireArmingAllowed { true }, "an arming started meanwhile waits")
        // The HRR write-back (nothing to capture: no heart rate at Stop) lands
        // in the archive before the test removes it.
        let written = Date().addingTimeInterval(10)
        while recorder.lifecycle.finishedSession?.workoutMetadata?.hrrSamples == nil, Date() < written {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNotNil(recorder.lifecycle.finishedSession?.workoutMetadata?.hrrSamples)
        // The strap answers at last; the stop ends here, not in a later test.
        radio.release("requestRecordingStatus")
        await stopping.value
        XCTAssertTrue(radio.calls.contains(.stopRecording))
        XCTAssertEqual(manager.deviceRecording.transfersInFlight, 0)
    }

    /// After the save the strap's recording is stopped, the strap let go,
    /// and the recording put on the saved record, so the next start does not
    /// download it again.
    func testTheStrapIsStoppedOnceTheWorkoutIsSaved() async throws {
        let start = Date().addingTimeInterval(-600)
        let (manager, radio) = armedStrap(since: start, silent: false)
        let (recorder, _) = recordingWorkout(on: manager, since: start)

        await recorder.stopAndWaitForHRR()

        XCTAssertEqual(recorder.lifecycle.saveOutcome, .saved)
        XCTAssertTrue(radio.calls.contains(.stopRecording), "the strap kept recording after the workout")
        XCTAssertFalse(manager.isRecordingOnDevice)
        XCTAssertEqual(manager.deviceRecording.transfersInFlight, 0, "the strap is let go once it has stopped")
        let recordingStart = try XCTUnwrap(StrapExerciseDecoder.recordingStart(fromExerciseId: StrapExerciseDecoder.exerciseId(at: start)))
        XCTAssertTrue(
            manager.deviceRecording.downloadLedger.wasSaved(recordingStartedAt: recordingStart),
            "a saved workout's strap recording goes on the saved record"
        )
    }
}

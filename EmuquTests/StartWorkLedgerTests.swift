@testable import Emuqu
import Foundation
import Observation
import XCTest

/// The recording view mounts its heavy cards when the start-up steps `start()`
/// handed to their own tasks have run (`WorkoutLifecycle.startWork`), not
/// after a fixed sleep.
@MainActor
final class StartWorkLedgerTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("StartWorkLedgerTests-\(UUID().uuidString)", isDirectory: true)
    private let ownedCollector = TestOwned<RRCollector>()
    private var collector: RRCollector {
        ownedCollector {
            RRCollector(
                polarManager: PolarManager(), healthKit: HealthKitManager.forTests(),
                archive: SessionArchive(directory: directory.appendingPathComponent("Archive", isDirectory: true)),
                rawBackup: RawRRBackup(directory: directory.appendingPathComponent(AppConfig.backupDirectoryName, isDirectory: true)),
                baselineTracker: BaselineTracker(baselineFile: directory.appendingPathComponent("HRVBaseline.json")),
                settingsManager: AppDependencies.current.app.settingsManager,
                services: CollectorServices(.current)
            )
        }
    }
    /// The host's recording state, put back in `tearDown`: `start()` saves a
    /// workout record over it off the main thread.
    private var hostRecordingState: HostDefaults?

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        hostRecordingState = HostDefaults.setAside(HostDefaults.recordingState)
    }

    override func tearDown() async throws {
        defer { ownedCollector.release() }
        WorkoutSessionLifecycle.recordingStateQueue.sync {}
        hostRecordingState?.restore()
        try FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private func makeRecorder() -> WorkoutRecorder {
        WorkoutRecorder(core: collector.recordingCore, conversation: VoiceConversationController.shared, services: WorkoutServices(.current))
    }

    func testTheLedgerIsLiveWhenEmpty() {
        XCTAssertTrue(StartWorkLedger(pending: []).isLive)
        XCTAssertFalse(StartWorkLedger(pending: [.tail]).isLive)
    }

    /// Right after `start()` returns the scheduled steps are pending; once
    /// they have run the ledger is live and the ticker is running.
    func testStartIsPendingUntilItsTasksRunThenLiveWithTheTicker() async throws {
        let recorder = makeRecorder()
        try recorder.start(sport: .indoorBike, source: .none)

        XCTAssertFalse(recorder.lifecycle.startWork.isLive)
        XCTAssertTrue(recorder.lifecycle.startWork.pending.contains(.tail))

        await fulfillment(of: [liveExpectation(recorder.lifecycle)], timeout: TestTiming.s(10))
        XCTAssertNotNil(recorder.ticker.tickTimer)
        await recorder.stopAndWaitForHRR()
    }

    /// The preflight screen builds the stack ahead of the tap, once.
    /// Building a `CLLocationManager` asks for nothing; only a start does.
    func testPreparingAGPSStartBuildsTheLocationStackOnce() throws {
        let recorder = makeRecorder()
        XCTAssertNil(recorder.sensors.startedLocation)
        recorder.prepareStart(for: .run)
        let built = try XCTUnwrap(recorder.sensors.startedLocation)
        recorder.prepareStart(for: .run)
        XCTAssertTrue(recorder.sensors.startedLocation === built)
    }

    /// An indoor sport builds no GPS stack.
    func testPreparingAnIndoorStartBuildsNoLocationStack() {
        let recorder = makeRecorder()
        recorder.prepareStart(for: .indoorBike)
        XCTAssertNil(recorder.sensors.startedLocation)
    }

    /// Fulfilled when `startWork` turns live, observed through
    /// `withObservationTracking` and re-armed after each change.
    private func liveExpectation(_ lifecycle: WorkoutLifecycle) -> XCTestExpectation {
        let live = expectation(description: "start work is live")
        Self.observeUntilLive(lifecycle, live)
        return live
    }

    private static func observeUntilLive(_ lifecycle: WorkoutLifecycle, _ live: XCTestExpectation) {
        guard !lifecycle.startWork.isLive else {
            live.fulfill()
            return
        }
        withObservationTracking({ _ = lifecycle.startWork }, onChange: {
            Task { @MainActor in Self.observeUntilLive(lifecycle, live) }
        })
    }
}

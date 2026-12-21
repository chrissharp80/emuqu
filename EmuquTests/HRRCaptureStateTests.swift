@testable import Emuqu
import Foundation
import XCTest

/// Every heart-rate-recovery capture ends in a terminal state the summary card
/// reads (`WorkoutLifecycle.hrrCaptures`), and the card resolves its state
/// from that rather than from a clock.
@MainActor
final class HRRCaptureStateTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("HRRCaptureStateTests-\(UUID().uuidString)", isDirectory: true)
    private let ownedCollector = TestOwned<RRCollector>()
    private var collector: RRCollector {
        ownedCollector {
            RRCollector(
                polarManager: PolarManager(), healthKit: HealthKitManager.forTests(),
                archive: SessionArchive(directory: directory),
                rawBackup: TestCollectorStores.rawBackup(in: directory),
                baselineTracker: TestCollectorStores.baselineTracker(in: directory),
                settingsManager: AppDependencies.current.app.settingsManager,
                services: CollectorServices(.current)
            )
        }
    }

    private let stopDate = Date(timeIntervalSince1970: 1_700_000_000)
    private let reading = HRRSample(offsetSec: 60, hr: 120, drop: 30, peakHR: 150, provenance: .strap)

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        defer { ownedCollector.release() }
        try FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    // MARK: - Card state

    /// A capture still running past the window and the old write grace
    /// (120 s + 30 s) is shown as capturing, not as never captured.
    func testARunningCaptureLongAfterStopIsStillCapturing() {
        let stop = Date().addingTimeInterval(-151)
        XCTAssertEqual(HRRCardState.resolve(samples: nil, capture: .capturing(stopDate: stop)), .capturing(stopDate: stop))
    }

    func testSamplesAreShownWhateverTheCaptureState() {
        XCTAssertEqual(HRRCardState.resolve(samples: [reading], capture: .capturing(stopDate: stopDate)), .readings([reading]))
        XCTAssertEqual(HRRCardState.resolve(samples: [], capture: nil), .readings([]))
    }

    func testAnUnansweredCaptureSaysSo() {
        XCTAssertEqual(HRRCardState.resolve(samples: nil, capture: .healthUnanswered), .healthUnanswered)
    }

    /// With no capture in this process none can be running, so the card does
    /// not wait for one.
    func testNoCaptureOrAFinishedOneWithoutSamplesIsNotCaptured() {
        XCTAssertEqual(HRRCardState.resolve(samples: nil, capture: nil), .notCaptured)
        XCTAssertEqual(HRRCardState.resolve(samples: nil, capture: .stored), .notCaptured)
        XCTAssertEqual(HRRCardState.resolve(samples: nil, capture: .notStored), .notCaptured)
    }

    // MARK: - Recorder exits

    private func makeRecorder() -> WorkoutRecorder {
        WorkoutRecorder(core: collector.recordingCore, conversation: VoiceConversationController.shared, services: TestCollectorStores.workoutServices(in: directory))
    }

    private func savedWorkout(in recorder: WorkoutRecorder) -> HRVSession {
        var session = HRVSession(sessionType: .workout)
        session.workoutMetadata = WorkoutMetadata(sport: .run)
        session.state = .complete
        session.endDate = stopDate
        XCTAssertEqual(recorder.session.archive(session: session), .saved)
        return session
    }

    private func unsavedWorkout() -> HRVSession {
        var session = HRVSession(sessionType: .workout)
        session.workoutMetadata = WorkoutMetadata(sport: .run)
        session.endDate = stopDate
        return session
    }

    private func run(_ samples: Task<[HRRSample]?, Never>) -> WorkoutRecorder.HRRCaptureRun {
        WorkoutRecorder.HRRCaptureRun(
            stopDate: stopDate,
            reference: HRRReference(stopHR: 150, peakHR: 160, fromWatch: false),
            samples: samples, strap: nil
        )
    }

    /// The first value the stream delivers, or nil when it finishes empty.
    private static func firstDelivery(of stream: AsyncStream<[HRRSample]?>) async -> [HRRSample]? {
        for await value in stream { return value }
        return nil
    }

    private func writeBack(_ run: WorkoutRecorder.HRRCaptureRun, recorder: WorkoutRecorder, id: UUID) async {
        recorder.lifecycle.hrrCaptures[id] = .capturing(stopDate: stopDate)
        await recorder.rearchiveCapturedHRR(run, archive: collector.archive, sessionId: id)
    }

    /// (a) A capture that resolves late stays capturing until it does, then
    /// is stored.
    func testALateCaptureIsCapturingUntilItResolvesThenStored() async {
        let recorder = makeRecorder()
        let workout = savedWorkout(in: recorder)
        let (stream, delivery) = AsyncStream<[HRRSample]?>.makeStream()
        let samples = Task<[HRRSample]?, Never> { await Self.firstDelivery(of: stream) }
        recorder.lifecycle.hrrCaptures[workout.id] = .capturing(stopDate: stopDate)
        let writeBack = Task { await recorder.rearchiveCapturedHRR(run(samples), archive: collector.archive, sessionId: workout.id) }

        XCTAssertEqual(recorder.lifecycle.hrrCaptures[workout.id], .capturing(stopDate: stopDate))
        XCTAssertTrue(recorder.lifecycle.isCapturingHRR)
        delivery.yield([reading])
        await writeBack.value

        XCTAssertEqual(recorder.lifecycle.hrrCaptures[workout.id], .stored)
        XCTAssertFalse(recorder.lifecycle.isCapturingHRR)
    }

    /// (b) Nothing read and Apple Health unanswered, the workout archived.
    func testAnUnansweredCaptureOfAnArchivedWorkoutIsHealthUnanswered() async {
        let recorder = makeRecorder()
        let workout = savedWorkout(in: recorder)
        await writeBack(run(Task { nil }), recorder: recorder, id: workout.id)
        XCTAssertEqual(recorder.lifecycle.hrrCaptures[workout.id], .healthUnanswered)
    }

    /// (c) The same with the workout not in the archive: the state is set
    /// before the archive guard, so it is never left capturing.
    func testAnUnansweredCaptureOfAWorkoutNotArchivedIsHealthUnanswered() async {
        let recorder = makeRecorder()
        let workout = unsavedWorkout()
        await writeBack(run(Task { nil }), recorder: recorder, id: workout.id)
        XCTAssertEqual(recorder.lifecycle.hrrCaptures[workout.id], .healthUnanswered)
    }

    /// (d) Samples the archive does not take are shown but not stored.
    func testSamplesTheArchiveDoesNotTakeAreNotStored() async {
        let recorder = makeRecorder()
        let workout = unsavedWorkout()
        await writeBack(run(Task { [reading] }), recorder: recorder, id: workout.id)
        XCTAssertEqual(recorder.lifecycle.hrrCaptures[workout.id], .notStored)
    }

    /// (e) The next workout's start leaves a running capture's state alone.
    func testANewWorkoutLeavesARunningCaptureIntact() {
        let recorder = makeRecorder()
        let earlier = UUID()
        recorder.lifecycle.hrrCaptures[earlier] = .capturing(stopDate: stopDate)
        recorder.session.resetPerWorkoutState(session: unsavedWorkout(), startDate: Date(), effectiveSource: .strap)
        XCTAssertEqual(recorder.lifecycle.hrrCaptures[earlier], .capturing(stopDate: stopDate))
    }
}

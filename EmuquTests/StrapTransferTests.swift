@testable import Emuqu
import PolarBleSdk
import XCTest

/// The one way a recording comes off the strap (`fetchRecording`), driven
/// against a strap that isn't there.
///
/// Every app flow that downloads — Stop, Retry, Recover, the morning, a pause,
/// a workout's end, crash recovery, the strap merge — goes through it, so
/// each scenario here is the scenario for all of them: an earlier night's
/// file is refused, the download has a deadline, Cancel reaches it, and a
/// stopped strap is no longer "recording" as far as the app knows.
@MainActor
final class StrapTransferTests: XCTestCase {
    private let deviceId = "H10-TRANSFER"

    /// Every manager gets a download ledger on its own defaults suite: the
    /// default one is the host app's standard defaults, and the stop and
    /// download paths write to it while `startFreshRecording` reads it back.
    private func linkedManager(_ radio: FakeStrapRadio, type: PolarDeviceType = .h10) -> PolarManager {
        let manager = PolarManager(radio: radio)
        manager.deviceRecording.downloadLedger = StrapDownloadLedger(defaults: isolatedDefaults())
        manager.deviceRecording.verityLedger = VerityRecordingLedger(defaults: isolatedDefaults())
        manager.connectForTest(id: deviceId, type: type)
        manager.linkState.readiness.linkEstablished()
        manager.linkState.readiness.settleWithoutSummary()
        return manager
    }

    private func exerciseId(_ start: Date) -> String {
        StrapExerciseDecoder.exerciseId(at: start)
    }

    /// An H10 armed by this app for a workout or a night, still recording.
    private func armedStrap(_ radio: FakeStrapRadio, start: Date, beats: Int) -> PolarManager {
        radio.setRecording(ongoing: true, entryId: exerciseId(start))
        radio.addExercise(entryId: exerciseId(start), date: start, rrMs: Array(repeating: 800, count: beats))
        let manager = linkedManager(radio)
        manager.deviceRecording.recordingState = .recording
        manager.deviceRecording.isRecordingOnDevice = true
        return manager
    }

    // MARK: - dfa-strap Bug 4: a stopped strap left "recording"

    /// The normal H10 workout stop (stream ≥ 95 %, no download) stopped the
    /// strap but left both flags set, and every later arm was refused as
    /// `alreadyRecording` all night.
    func testTheInlineStopReturnsTheAppToIdle() async throws {
        let radio = FakeStrapRadio()
        let manager = armedStrap(radio, start: Date().addingTimeInterval(-3600), beats: 3_000)

        await manager.recording.stopDeviceRecordingIfNeeded(streamHoldsIt: true)

        XCTAssertTrue(radio.calls.contains(.stopRecording))
        XCTAssertEqual(manager.recordingState, .idle, "the next arm is refused while this reads .recording")
        XCTAssertFalse(manager.isRecordingOnDevice)
        try await manager.recording.startFreshRecording()
        XCTAssertTrue(radio.calls.contains { if case .startRecording = $0 { return true } else { return false } },
                      "tonight's recording was refused after the workout")
    }

    /// Oct 6: a walk's stream was complete, so the stop skipped the download.
    /// At bedtime the night's start found the walk's recording, treated it as
    /// never saved, and fought the strap for 13 s to download it again. The
    /// stop now puts it on the download record, and the start just clears it.
    func testAWorkoutCoveredByItsStreamIsNotRescuedAtTheNextStart() async throws {
        let radio = FakeStrapRadio()
        let walk = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 16 * 3600).rounded(.down))
        let manager = armedStrap(radio, start: walk, beats: 3_000)

        await manager.recording.stopDeviceRecordingIfNeeded(streamHoldsIt: true)
        try await manager.recording.startFreshRecording()

        XCTAssertFalse(radio.calls.contains(.fetchExercise(entryId: exerciseId(walk))),
                       "the walk's strap copy was downloaded again at the next start")
        XCTAssertTrue(radio.calls.contains(.removeExercise(entryId: exerciseId(walk))))
    }

    /// A stop whose session did not save the beats (a skipped morning
    /// download) leaves the recording off the record, so the next start
    /// still rescues it.
    func testAStopTheStreamDidNotCoverIsStillRescued() async throws {
        let radio = FakeStrapRadio()
        let night = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 20 * 3600).rounded(.down))
        let manager = armedStrap(radio, start: night, beats: 3_000)
        var rescued: [RRPoint] = []
        manager.deviceRecording.onUnrecoveredDataRescued = { rescued = $0.points; return UUID() }

        await manager.recording.stopDeviceRecordingIfNeeded(streamHoldsIt: false)
        try await manager.recording.startFreshRecording()

        XCTAssertEqual(rescued.count, 3_000, "a night the app never saved was cleared without a rescue")
    }

    /// The same after a download that failed once the strap was stopped.
    func testAFailedDownloadAfterAStopLeavesTheAppIdle() async {
        let radio = FakeStrapRadio()
        let start = Date().addingTimeInterval(-3600)
        let manager = armedStrap(radio, start: start, beats: 3_000)
        radio.refuse("fetchExercise", times: 50, with: PolarErrors.deviceError(description: "transfer failed"))

        let recording = await manager.recording.fetchRecordingIfAvailable(recordedSince: start.addingTimeInterval(-60), transfer: manager.recording.beginTransfer())

        XCTAssertNil(recording)
        XCTAssertEqual(manager.recordingState, .idle)
        XCTAssertFalse(manager.isRecordingOnDevice, "the strap confirmed the stop")
        XCTAssertTrue(manager.hasStoredExercise, "the stopped strap holds the finished file")
        XCTAssertEqual(manager.storedExerciseDate.map { Int($0.timeIntervalSince1970) }, Int(start.timeIntervalSince1970))
    }

    /// A status read on a link that stays up corrects a stale `.recording`.
    func testAStatusReadCorrectsAStaleRecordingState() async throws {
        let radio = FakeStrapRadio()
        let manager = linkedManager(radio)
        manager.deviceRecording.recordingState = .recording
        manager.deviceRecording.isRecordingOnDevice = true

        _ = try await manager.recording.checkRecordingStatus()

        XCTAssertEqual(manager.recordingState, .idle)
        XCTAssertFalse(manager.isRecordingOnDevice)
    }

    // MARK: - An earlier night's file

    /// Stop and Retry only take a recording that started since the session
    /// began; the strap keeps the previous night until the next recording.
    func testAnAttendedFetchRefusesAnEarlierNight() async {
        let radio = FakeStrapRadio()
        let lastNight = Date().addingTimeInterval(-30 * 3600)
        radio.addExercise(entryId: exerciseId(lastNight), date: lastNight, rrMs: Array(repeating: 900, count: 20_000))
        let manager = linkedManager(radio)

        do {
            _ = try await manager.recording.fetchRecording(recordedSince: Date().addingTimeInterval(-8 * 3600), budget: .attended, transfer: manager.recording.beginTransfer())
            XCTFail("last night's file was returned as tonight's")
        } catch {
            XCTAssertEqual(StrapRecordingCoordinator.classify(error), .deterministic)
        }
        XCTAssertFalse(radio.calls.contains(.fetchExercise(entryId: exerciseId(lastNight))))
    }

    /// The download carries the recording's own start, which is what dates a
    /// recovered night.
    func testTheDownloadCarriesTheRecordingsOwnStart() async throws {
        let radio = FakeStrapRadio()
        let start = Date().addingTimeInterval(-30 * 3600).rounded()
        radio.addExercise(entryId: exerciseId(start), date: Date(), rrMs: Array(repeating: 1_000, count: 600))
        let manager = linkedManager(radio)

        let recording = try await manager.recording.fetchRecording(recordedSince: nil, budget: .attended, transfer: manager.recording.beginTransfer())

        XCTAssertEqual(recording.startedAt, start)
        XCTAssertEqual(recording.endedAt, start.addingTimeInterval(600))
    }

    // MARK: - Recover on a strap still recording

    /// The H10 lists only finished recordings, so a download that never
    /// stops a running one finds nothing.
    func testARunningRecordingIsStoppedBeforeItIsRead() async throws {
        let radio = FakeStrapRadio()
        let start = Date().addingTimeInterval(-5 * 3600)
        let manager = armedStrap(radio, start: start, beats: 1_000)

        let recording = try await manager.recording.fetchRecording(recordedSince: nil, budget: .attended, transfer: manager.recording.beginTransfer())

        XCTAssertEqual(recording.points.count, 1_000)
        let order = radio.calls.compactMap { call -> String? in
            switch call {
            case .stopRecording: "stop"
            case .fetchExercise: "fetch"
            default: nil
            }
        }
        XCTAssertEqual(order, ["stop", "fetch"])
    }

    // MARK: - The deadline, and a Cancel that cancels

    /// A strap that never answers the download is ended by Cancel at once.
    func testCancelEndsADownloadTheStrapNeverAnswers() async throws {
        let radio = FakeStrapRadio()
        let start = Date().addingTimeInterval(-3600)
        radio.addExercise(entryId: exerciseId(start), date: start, rrMs: Array(repeating: 800, count: 500))
        radio.hang("fetchExercise")
        let manager = linkedManager(radio)
        let transfer = Task { try await manager.recording.fetchRecording(recordedSince: nil, budget: .attended, transfer: manager.recording.beginTransfer()) }
        try await waitUntil { radio.calls.contains(.fetchExercise(entryId: self.exerciseId(start))) }

        let cancelledAt = Date()
        manager.recording.cancelShownTransfer()
        let result = await transfer.result

        XCTAssertLessThan(
            Date().timeIntervalSince(cancelledAt), TimeInterval(StrapRecordingPolicy.TransferBudget.attended.downloadSeconds),
            "Cancel waited for the download's deadline on a call that never answers"
        )
        guard case let .failure(error) = result else { return XCTFail("a hung download returned beats") }
        XCTAssertEqual(error.localizedDescription, PolarManager.PolarError.fetchFailed("").localizedDescription)
        XCTAssertEqual(manager.recordingState, .idle)
        XCTAssertNil(manager.deviceRecording.fetchProgress)
    }

    /// The deadline itself returns when the call never does: the race
    /// throws the deadline's error, which only the deadline throws.
    func testTheDeadlineReturnsWhenTheCallNeverDoes() async {
        do {
            _ = try await Deadline.race(seconds: 1, timeout: PolarManager.PolarError.fetchFailed("timeout")) {
                await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
            }
            XCTFail("a call that never answers returned")
        } catch {
            XCTAssertTrue(error is PolarManager.PolarError, "\(error)")
        }
    }

    // MARK: - A Skip tapped before the download began

    /// The fetch keeps a Cancel made on its flow's transfer before it
    /// starts, so a Skip tapped during the reconnect that precedes it is not
    /// erased.
    func testACancelBeforeTheDownloadIsNotErasedByIt() async {
        let radio = FakeStrapRadio()
        let start = Date().addingTimeInterval(-3600)
        radio.addExercise(entryId: exerciseId(start), date: start, rrMs: Array(repeating: 800, count: 500))
        let manager = linkedManager(radio)
        let transfer = manager.recording.beginTransfer()
        manager.recording.cancel(transfer)

        let recording = await manager.recording.fetchRecordingIfAvailable(recordedSince: start.addingTimeInterval(-60), transfer: transfer)

        XCTAssertNil(recording)
        XCTAssertFalse(radio.calls.contains(.fetchExercise(entryId: exerciseId(start))))
    }

    /// A Cancel tapped during one flow is not cleared by another flow (an
    /// unattended morning fetch, a launch recovery) beginning its transfer.
    func testACancelIsNotClearedWhenAnotherTransferBegins() async {
        let radio = FakeStrapRadio()
        let start = Date().addingTimeInterval(-3600)
        radio.addExercise(entryId: exerciseId(start), date: start, rrMs: Array(repeating: 800, count: 500))
        let manager = linkedManager(radio)
        let usersTransfer = manager.recording.beginTransfer()
        manager.recording.cancel(usersTransfer)
        let othersTransfer = manager.recording.beginTransfer()
        defer { manager.recording.endTransfer(othersTransfer) }

        let recording = await manager.recording.fetchRecordingIfAvailable(recordedSince: start.addingTimeInterval(-60), transfer: usersTransfer)

        XCTAssertNil(recording)
        XCTAssertFalse(radio.calls.contains(.fetchExercise(entryId: exerciseId(start))))
        XCTAssertFalse(othersTransfer.isCancelled, "a transfer begun after the Cancel is not marked by it")
    }

    /// The Cancel on the download progress cancels the download it shows,
    /// and leaves another flow's (an unattended morning download) running.
    /// Once that flow ends, its transfer is no longer the one shown.
    func testTheProgressCancelLeavesAnotherFlowsTransfer() {
        let manager = linkedManager(FakeStrapRadio())
        let unattended = manager.recording.beginTransfer()
        let shown = manager.recording.beginTransfer()
        manager.deviceRecording.shownTransfer = shown

        manager.recording.cancelShownTransfer()

        XCTAssertTrue(shown.isCancelled)
        XCTAssertFalse(unattended.isCancelled, "a Cancel on one download stopped another flow's")
        manager.recording.endTransfer(shown)
        XCTAssertNil(manager.deviceRecording.shownTransfer)
    }

    /// The morning Skip ends the morning download alone.
    func testTheMorningSkipCancelsOnlyTheMorningDownload() {
        let run = OvernightRunState()
        let manager = linkedManager(FakeStrapRadio())
        let morning = manager.recording.beginTransfer()
        let other = manager.recording.beginTransfer()
        run.nightFetchTransfer = morning

        run.skipNightFetch()

        XCTAssertEqual(run.deviceFetchPolicy, .skipByUser)
        XCTAssertTrue(morning.isCancelled)
        XCTAssertFalse(other.isCancelled)
    }

    // MARK: - The same night is not offered on every connect

    /// A download is on record, so the copy the strap keeps is not offered
    /// as missing data.
    func testADownloadedRecordingIsOnRecord() async throws {
        let radio = FakeStrapRadio()
        let start = Date().addingTimeInterval(-3600).rounded()
        radio.addExercise(entryId: exerciseId(start), date: start, rrMs: Array(repeating: 800, count: 500))
        let manager = linkedManager(radio)

        _ = try await manager.recording.fetchRecording(recordedSince: nil, budget: .unattended, transfer: manager.recording.beginTransfer())

        XCTAssertTrue(manager.hasStoredExercise, "the strap keeps its copy")
        XCTAssertTrue(manager.deviceRecording.downloadLedger.wasDownloaded(recordingStartedAt: start))
    }

    // MARK: - Placing beats on a session's clock

    /// A recording armed four minutes into the session counts from its own
    /// start; its beats move four minutes later.
    func testARecordingArmedLateIsPlacedOnTheSessionsClock() {
        let sessionStart = Date(timeIntervalSince1970: 1_790_000_000)
        let recording = StrapRecording(
            points: StrapExerciseDecoder.rrPoints(fromIntervalsMs: [1_000, 1_000]),
            startedAt: sessionStart.addingTimeInterval(240)
        )

        XCTAssertEqual(recording.points(onClockOf: sessionStart).map(\.t_ms), [240_000, 241_000])
        XCTAssertEqual(
            StrapRecording(points: recording.points, startedAt: nil)
                .points(onClockOf: sessionStart, fallbackStart: sessionStart.addingTimeInterval(60)).map(\.t_ms),
            [60_000, 61_000], "the arm time stands in for a recording with no start of its own"
        )
    }

    // MARK: - Helpers

    /// A fresh defaults suite, removed when the test ends.
    private func isolatedDefaults() -> UserDefaults {
        let name = "StrapTransferTests-\(UUID().uuidString)"
        addTeardownBlock { @MainActor in UserDefaults.standard.removePersistentDomain(forName: name) }
        guard let defaults = UserDefaults(suiteName: name) else {
            XCTFail("Could not open the defaults suite \(name); the ledger would share the host's")
            return .standard
        }
        return defaults
    }

    private func waitUntil(timeout: TimeInterval = 10, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(TestTiming.s(timeout))
        while !condition() {
            if Date() > deadline { XCTFail("condition not met within \(Int(timeout)) s"); return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

private extension Date {
    /// Whole seconds, as the H10's id stores them.
    func rounded() -> Date {
        Date(timeIntervalSince1970: timeIntervalSince1970.rounded(.down))
    }
}

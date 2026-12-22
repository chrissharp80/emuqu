@testable import Emuqu
import Foundation
import PolarBleSdk
import XCTest

/// What a Verity Sense start may delete from the sensor, driven against a
/// strap that isn't there.
///
/// The start rescues the recordings the app lacks, then clears. A clear that
/// deleted whatever the sensor listed lost a recording that was never read,
/// or one that grew after it was read. The clear deletes only a recording
/// whose copy on disk holds every beat the SDK's parse of it gave (some), at
/// exactly the bytes the sensor lists, and only once the sensor says it is
/// not recording.
@MainActor
final class VerityClearTests: XCTestCase {
    private let deviceId = "VERITY-CLEAR"
    private let path = "/U/0/20261219/R/220000/PPI0.REC"
    private var key: String { StrapOfflineRecordingEntries.recordingKey(forPath: path) }
    private let start = Date().addingTimeInterval(-10 * 3600)

    private func isolatedDefaults() -> UserDefaults {
        let name = "VerityClearTests-\(UUID().uuidString)"
        addTeardownBlock { @MainActor in UserDefaults.standard.removePersistentDomain(forName: name) }
        guard let defaults = UserDefaults(suiteName: name) else {
            XCTFail("Could not open the defaults suite \(name); the ledger would share the host's")
            return .standard
        }
        return defaults
    }

    /// A linked Verity Sense whose rescues land on disk.
    private func linkedVerity(_ radio: FakeStrapRadio) -> PolarManager {
        let manager = PolarManager(radio: radio)
        manager.deviceRecording.downloadLedger = StrapDownloadLedger(defaults: isolatedDefaults())
        manager.deviceRecording.verityLedger = VerityRecordingLedger(defaults: isolatedDefaults())
        manager.deviceRecording.onUnrecoveredDataRescued = { _ in UUID() }
        manager.connectForTest(id: deviceId, type: .veritySense)
        manager.linkState.readiness.linkEstablished()
        manager.linkState.readiness.settleWithoutSummary()
        return manager
    }

    private func removals(_ radio: FakeStrapRadio) -> [FakeStrapRadio.Call] {
        radio.calls.filter { if case .removeOfflineRecord = $0 { return true } else { return false } }
    }

    private func reads(_ radio: FakeStrapRadio) -> Int {
        radio.calls.filter { if case .getOfflineRecord = $0 { return true } else { return false } }.count
    }

    private func night(_ radio: FakeStrapRadio, at path: String? = nil) {
        radio.addOfflineRecording(path: path ?? self.path, date: start, ppiMs: Array(repeating: 900, count: 100))
    }

    // MARK: - What is cleared

    /// Read in full, saved, listed unchanged, sensor stopped: cleared.
    func testARecordingReadInFullAndSavedIsCleared() async throws {
        let radio = FakeStrapRadio()
        night(radio)
        let manager = linkedVerity(radio)

        try await manager.recording.startRecording()

        XCTAssertEqual(removals(radio), [.removeOfflineRecord(path: path)])
        XCTAssertTrue(radio.calls.contains(.startOfflineRecording))
    }

    /// The SDK's parse returned no samples: nothing is saved for the key,
    /// so the recording stays, however many bytes the transfer reported.
    func testAnEmptyParseKeepsTheRecording() async throws {
        let radio = FakeStrapRadio()
        radio.addOfflineRecording(path: path, date: start, ppiMs: [])
        let manager = linkedVerity(radio)

        try await manager.recording.startRecording()

        XCTAssertEqual(removals(radio), [], "a recording whose parse gave nothing was deleted")
        XCTAssertNil(manager.deviceRecording.verityLedger.saved(deviceId: deviceId)[key])
    }

    /// The copy written to disk held fewer beats than the parse gave: the
    /// recording is held, never cleared.
    func testACopyHoldingFewerBeatsThanTheParseIsNotClearable() {
        let ledger = VerityRecordingLedger(defaults: isolatedDefaults())
        let file = StrapRecordingFile(deviceId: deviceId, key: key, listedBytes: 1_024, parsedSamples: 100, beatCount: 100)

        ledger.markWritten([file], beatsWritten: 99)

        XCTAssertNil(ledger.saved(deviceId: deviceId)[key])
        XCTAssertTrue(ledger.isOnDisk(deviceId: deviceId, key: key, listedBytes: 1_024), "held, so it is not filed again")
    }

    /// No rescue backup reached disk: nothing is saved, and the recording stays.
    func testARecordingWithNoCopyOnDiskIsNotCleared() async throws {
        let radio = FakeStrapRadio()
        night(radio)
        let manager = linkedVerity(radio)
        manager.deviceRecording.onUnrecoveredDataRescued = { _ in nil }

        try? await manager.recording.startRecording()

        XCTAssertEqual(removals(radio), [])
        XCTAssertNil(manager.deviceRecording.verityLedger.saved(deviceId: deviceId)[key])
    }

    /// A held recording is not read again while it lists unchanged, so each
    /// start does not file it again.
    func testAHeldRecordingIsNotReadAgainWhileItListsUnchanged() async throws {
        let radio = FakeStrapRadio()
        night(radio)
        let manager = linkedVerity(radio)
        manager.deviceRecording.verityLedger.markHeld(deviceId: deviceId, key: key, listedBytes: 1_024)

        try await manager.recording.startRecording()

        XCTAssertEqual(reads(radio), 0)
        XCTAssertEqual(removals(radio), [])
    }

    /// Saved at one size, listed at another: the sensor holds more than was
    /// saved. It is read again, never cleared at the old size.
    func testASavedRecordingThatGrewIsReadAgainNotClearedAtTheOldSize() throws {
        let ledger = VerityRecordingLedger(defaults: isolatedDefaults())
        ledger.markWritten([StrapRecordingFile(deviceId: deviceId, key: key, listedBytes: 1_024, parsedSamples: 100, beatCount: 90)], beatsWritten: 90)

        let saved = try XCTUnwrap(ledger.saved(deviceId: deviceId)[key])
        XCTAssertTrue(saved.mayClear(listed: 1_024))
        XCTAssertFalse(saved.mayClear(listed: 2_048))
        XCTAssertFalse(ledger.isOnDisk(deviceId: deviceId, key: key, listedBytes: 2_048))
        XCTAssertNil(ledger.saved(deviceId: "OTHER")[key], "another sensor's record answered")
    }

    // MARK: - The sensor's status first

    /// The status read fails: nothing is cleared.
    func testAnUnreadableStatusClearsNothing() async throws {
        let radio = FakeStrapRadio()
        night(radio)
        radio.refuse("getOfflineRecordingStatus", times: 1)
        let manager = linkedVerity(radio)

        try await manager.recording.startRecording()

        XCTAssertEqual(removals(radio), [])
        XCTAssertTrue(radio.calls.contains(.startOfflineRecording), "a kept recording stopped the start")
    }

    // MARK: - A recording listed late after its stop

    /// A sensor lists a recording only once its stop has finished writing
    /// it. The start's rescue waits for the stopped recording to be listed,
    /// rather than a fixed pause, so it is read before the clear.
    func testTheRescueReadsAVerityRecordingListedLate() async throws {
        let radio = FakeStrapRadio()
        night(radio)
        radio.setOfflineRecordingOngoing(true)
        radio.listEntries(fromListing: 4)
        let manager = linkedVerity(radio)

        try await manager.recording.startFreshRecording()

        XCTAssertEqual(reads(radio), 1, "the stopped recording was not read before the start")
    }

    /// Cancel ends the wait for the listing at once.
    func testAVerityListingWaitEndsOnCancel() async {
        let radio = FakeStrapRadio()
        night(radio)
        radio.listEntries(fromListing: 100)
        let manager = linkedVerity(radio)
        let transfer = manager.recording.beginTransfer()
        defer { manager.recording.endTransfer(transfer) }
        manager.recording.cancel(transfer)
        let started = Date()

        await manager.recording.awaitVerityListing(api: radio, deviceId: deviceId, before: [], transfer: transfer)

        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
        XCTAssertFalse(radio.calls.contains(.listOfflineRecordings))
    }

    /// The sensor says it is still recording: nothing is cleared.
    func testASensorStillRecordingIsNotCleared() async throws {
        let radio = FakeStrapRadio()
        night(radio)
        radio.setOfflineRecordingOngoing(true)
        let manager = linkedVerity(radio)

        try? await manager.recording.startRecording()

        XCTAssertEqual(removals(radio), [])
    }

    func testOnlyAStoppedAnswerAllowsAClear() {
        XCTAssertTrue(StrapRecordingPolicy.verityMayClear(StrapRecordingPolicy.verityRecordingAnswer(ppiRunning: nil)))
        XCTAssertTrue(StrapRecordingPolicy.verityMayClear(StrapRecordingPolicy.verityRecordingAnswer(ppiRunning: false)))
        XCTAssertFalse(StrapRecordingPolicy.verityMayClear(StrapRecordingPolicy.verityRecordingAnswer(ppiRunning: true)))
        XCTAssertFalse(StrapRecordingPolicy.verityMayClear(.unanswered))
    }

    // MARK: - Recordings saved under the record by start time

    /// Saved by start time only, before this record existed: kept on the
    /// sensor, not read again (no second rescue backup) and never cleared.
    func testARecordingSavedOnlyByStartTimeIsHeldNotReadOrCleared() async throws {
        let radio = FakeStrapRadio()
        night(radio)
        let manager = linkedVerity(radio)
        manager.deviceRecording.downloadLedger.markSaved(recordingStartedAt: start)
        var rescues = 0
        manager.deviceRecording.onUnrecoveredDataRescued = { _ in rescues += 1; return UUID() }

        try await manager.recording.startRecording()

        XCTAssertEqual(removals(radio), [], "deleted on its start time alone")
        XCTAssertEqual(rescues, 0, "an already-saved night was filed again")
        XCTAssertEqual(reads(radio), 0)
    }

    // MARK: - Listing

    func testListedBytesSumEverySubFile() {
        let rows = [("/U/0/1/R/2/PPI0.REC", UInt(1_000)), ("/U/0/1/R/2/PPI1.REC", 24), ("/U/0/1/R/3/PPI0.REC", 5)]
        let bytes = StrapOfflineRecordingEntries.listedBytes(rows, path: { $0.0 }, size: { $0.1 })
        XCTAssertEqual(bytes, ["/U/0/1/R/2/PPI.REC": 1_024, "/U/0/1/R/3/PPI.REC": 5])
    }

    // MARK: - Tonight's read leaves out what was listed at the start

    /// The sensor listed an old, kept recording just before tonight's began:
    /// the device-recording read takes only tonight's.
    func testTheReadLeavesOutRecordingsListedAtTheStart() async throws {
        let radio = FakeStrapRadio()
        night(radio)
        radio.addOfflineRecording(path: "/U/0/20261220/R/010000/PPI0.REC", date: start.addingTimeInterval(3 * 3600), ppiMs: Array(repeating: 800, count: 50))
        let manager = linkedVerity(radio)
        manager.deviceRecording.verityLedger.storeArmingListing(deviceId: deviceId, keys: [key])

        let recording = try await manager.recording.fetchArmedRecording(recordedSince: nil, budget: .attended, transfer: manager.recording.beginTransfer())

        XCTAssertEqual(recording.points.count, 50)
    }

    /// Nothing beyond what was listed at the start: the read falls back to
    /// every recording since the session began, as without a listing.
    func testWithNothingNewTheReadFallsBackToEveryRecording() async throws {
        let radio = FakeStrapRadio()
        night(radio)
        let manager = linkedVerity(radio)
        manager.deviceRecording.verityLedger.storeArmingListing(deviceId: deviceId, keys: [key])

        let recording = try await manager.recording.fetchArmedRecording(recordedSince: nil, budget: .attended, transfer: manager.recording.beginTransfer())

        XCTAssertEqual(recording.points.count, 100)
    }

    /// A listing that fails just before the start keeps none and does not
    /// stop the start.
    func testAFailedListingBeforeTheStartKeepsNoneAndStillStarts() async throws {
        let radio = FakeStrapRadio()
        radio.refuse("listOfflineRecordings", times: 2)
        let manager = linkedVerity(radio)
        manager.deviceRecording.verityLedger.storeArmingListing(deviceId: deviceId, keys: ["stale"])

        try await manager.recording.startRecording()

        XCTAssertTrue(radio.calls.contains(.startOfflineRecording))
        XCTAssertNil(manager.deviceRecording.verityLedger.armingListing(deviceId: deviceId))
    }
}

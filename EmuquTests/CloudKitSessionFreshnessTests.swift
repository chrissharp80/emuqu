import CloudKit
@testable import Emuqu
import XCTest

/// Last-writer-wins between devices that hold the same session: a pull
/// replaces a held copy only with a strictly newer one (or a same-second copy
/// of a version this device does not hold), and an upload never overwrites a
/// newer iCloud copy.
final class CloudKitSessionFreshnessTests: XCTestCase {
    private let earlier = Date(timeIntervalSince1970: 1_800_000_000)
    private let later = Date(timeIntervalSince1970: 1_800_000_060)

    // MARK: - Decision

    func testRemoteWithoutStampNeverReplacesTheLocalCopy() {
        XCTAssertEqual(decide(local: nil, remote: nil), .keepLocal)
        XCTAssertEqual(decide(local: earlier, remote: nil), .keepLocal)
    }

    /// A copy never edited since stamping began is older than any edit.
    func testStampedRemoteReplacesAnUnstampedLocalCopy() {
        XCTAssertEqual(decide(local: nil, remote: earlier), .importRemote)
    }

    func testStrictlyNewerRemoteIsImported() {
        XCTAssertEqual(decide(local: earlier, remote: later), .importRemote)
    }

    /// The device that uploaded an edit sees its own copy come back equal.
    func testEqualStampsKeepTheLocalCopy() {
        XCTAssertEqual(decide(local: later, remote: later), .keepLocal)
    }

    /// An unsynced local edit is stamped when made, so it survives a pull of
    /// the older iCloud copy it has not replaced yet.
    func testLocalEditNewerThanRemoteIsKept() {
        XCTAssertEqual(decide(local: later, remote: earlier), .keepLocal)
    }

    /// ISO-8601 payload dates drop the fraction; a sub-second difference must
    /// not read as a newer copy, or each pull would re-import the same edit.
    func testSubSecondDifferenceIsNotNewer() {
        let precise = earlier.addingTimeInterval(0.75)
        XCTAssertEqual(decide(local: earlier, remote: precise), .keepLocal)
        XCTAssertEqual(decide(local: precise, remote: earlier), .keepLocal)
    }

    // MARK: - Same-second copies

    /// Two devices that edit one session in the same second: the server's
    /// copy wins on the device whose remembered version it is not, on upload
    /// and on pull, so both end on the server's copy.
    func testASameSecondCopyOfAnotherVersionGoesToTheServer() {
        let tie = CloudKitSessionFreshness.onTie(serverVersion: "from-b", heldVersion: "before")
        XCTAssertEqual(tie, .importRemote)
        XCTAssertEqual(decide(local: later, remote: later, onTie: tie), .importRemote)
    }

    /// The device's own upload comes back as the version it remembers, and a
    /// session synced before versions were kept has none: both keep the
    /// local copy rather than re-download it.
    func testTheHeldVersionOrAnUnknownOneKeepsTheLocalCopy() {
        XCTAssertEqual(CloudKitSessionFreshness.onTie(serverVersion: "v1", heldVersion: "v1"), .keepLocal)
        XCTAssertEqual(CloudKitSessionFreshness.onTie(serverVersion: "v1", heldVersion: nil), .keepLocal)
        XCTAssertEqual(CloudKitSessionFreshness.onTie(serverVersion: nil, heldVersion: "v1"), .keepLocal)
    }

    /// The tie rule only decides equal stamps; a newer copy wins either way.
    func testTheTieRuleDoesNotOverrideANewerStamp() {
        XCTAssertEqual(decide(local: later, remote: earlier, onTie: .importRemote), .keepLocal)
        XCTAssertEqual(decide(local: earlier, remote: later, onTie: .keepLocal), .importRemote)
    }

    /// The re-check inside the archive write applies the same tie rule the
    /// pull decided with, so a same-second copy of another version replaces
    /// the local one.
    func testASameSecondICloudCopyOfAnotherVersionReplacesTheLocalCopy() throws {
        let (archive, directory) = makeArchive()
        defer { removeDirectory(directory) }
        let (local, newer) = try archivedSessionWithNewerICloudCopy(in: archive)
        var remote = newer
        remote.modifiedAt = local.modifiedAt

        XCTAssertNil(try CloudKitSessionFreshness.replaceIfStillNewer(local.id, with: remote, in: archive))
        XCTAssertNotNil(try CloudKitSessionFreshness.replaceIfStillNewer(local.id, with: remote, onTie: .importRemote, in: archive))
        XCTAssertEqual(try archive.retrieve(local.id)?.notes, "from iCloud")
    }

    /// A night this device folded a second segment into, edited on another
    /// device that had not pulled the fold: the other device's note wins,
    /// and the beats only this device holds stay, stamped newer so they go
    /// up again.
    func testAnEditFromADeviceThatMissedAFoldKeepsTheFoldedBeats() throws {
        let (archive, directory) = makeArchive()
        defer { removeDirectory(directory) }
        let (local, newer) = try archivedSessionWithNewerICloudCopy(in: archive)
        var remote = newer
        remote.rrSeries = RRSeries(points: Array(local.rrSeries?.points.prefix(120) ?? []), sessionId: local.id, startDate: local.startDate)

        let result = try XCTUnwrap(try CloudKitSessionFreshness.replaceIfStillNewer(local.id, with: remote, in: archive))

        XCTAssertTrue(result.keptLocalBeats)
        let stored = try XCTUnwrap(try archive.retrieve(local.id))
        XCTAssertEqual(stored.rrSeries?.points.count, 200, "the beats only this device held were dropped")
        XCTAssertEqual(stored.notes, "from iCloud", "the other device's edit was lost")
        XCTAssertGreaterThan(try XCTUnwrap(stored.modifiedAt), try XCTUnwrap(remote.modifiedAt))
    }

    /// A window picked by hand on the other device, on a copy that had not
    /// pulled the fold made here: the beats only this device holds are put
    /// back, and the pick keeps its analysis, its score and its flag, its
    /// window pointing at the same beats in the larger series.
    func testAWindowPickedOnADeviceThatMissedAFoldKeepsItsAnalysisAndScore() throws {
        let (archive, directory) = makeArchive()
        defer { removeDirectory(directory) }
        var (local, newer) = try archivedSessionWithNewerICloudCopy(in: archive)
        local.analysisResult = Self.analysis(windowStart: 0, windowEnd: 100)
        local.recoveryScore = 4.0
        _ = try archive.archive(local, skipSameNightMerge: true)
        let localBeats = local.rrSeries?.points ?? []
        var remote = newer
        remote.rrSeries = RRSeries(points: Array(localBeats.suffix(120)), sessionId: local.id, startDate: local.startDate)
        remote.analysisResult = Self.analysis(windowStart: 20, windowEnd: 100)
        remote.windowUserAdjusted = true
        remote.recoveryScore = 8.8

        let result = try XCTUnwrap(try CloudKitSessionFreshness.replaceIfStillNewer(local.id, with: remote, in: archive))

        XCTAssertTrue(result.keptLocalBeats)
        let stored = try XCTUnwrap(try archive.retrieve(local.id))
        XCTAssertEqual(stored.rrSeries?.points.count, 200)
        XCTAssertEqual(stored.windowUserAdjusted, true)
        XCTAssertEqual(stored.recoveryScore, 8.8, "the score of the window the user picked was replaced")
        XCTAssertEqual(stored.analysisResult?.windowStart, 100, "the picked window no longer points at its first beat")
        XCTAssertEqual(stored.analysisResult?.windowEnd, 180, "the picked window no longer points at its last beat")
    }

    private static func analysis(windowStart: Int, windowEnd: Int) -> HRVAnalysisResult {
        let base = SnapshotFixtures.analysisResult()
        return HRVAnalysisResult(
            windowStart: windowStart, windowEnd: windowEnd, timeDomain: base.timeDomain,
            frequencyDomain: base.frequencyDomain, nonlinear: base.nonlinear, ansMetrics: base.ansMetrics,
            artifactPercentage: base.artifactPercentage, cleanBeatCount: windowEnd - windowStart,
            analysisDate: base.analysisDate
        )
    }

    /// A segment unlinked on the other device took its beats with it on
    /// purpose: the newer copy wins as it is, and the beats stay out.
    func testAnUnlinkFromAnotherDeviceIsNotUndone() throws {
        let (archive, directory) = makeArchive()
        defer { removeDirectory(directory) }
        var (local, newer) = try archivedSessionWithNewerICloudCopy(in: archive)
        local.linkedSessionIds = [UUID()]
        local.modifiedAt = CloudKitSessionFreshness.stamp(at: Date().addingTimeInterval(-3600), after: nil)
        _ = try archive.archive(local, skipSameNightMerge: true)
        var remote = newer
        remote.linkedSessionIds = nil
        remote.rrSeries = RRSeries(points: Array(local.rrSeries?.points.prefix(120) ?? []), sessionId: local.id, startDate: local.startDate)

        let result = try XCTUnwrap(try CloudKitSessionFreshness.replaceIfStillNewer(local.id, with: remote, in: archive))

        XCTAssertFalse(result.keptLocalBeats)
        XCTAssertEqual(try archive.retrieve(local.id)?.rrSeries?.points.count, 120, "an unlink made on another device was undone")
    }

    /// A morning answer cleared on the other device stays cleared when the
    /// beats only this device holds are put back.
    func testAnAnswerClearedOnADeviceThatMissedAFoldStaysCleared() throws {
        let (archive, directory) = makeArchive()
        defer { removeDirectory(directory) }
        var (local, newer) = try archivedSessionWithNewerICloudCopy(in: archive)
        local.morningFeeling = 2
        local.perceivedReadiness = 0.4
        _ = try archive.archive(local, skipSameNightMerge: true)
        var remote = newer
        remote.rrSeries = RRSeries(points: Array(local.rrSeries?.points.prefix(120) ?? []), sessionId: local.id, startDate: local.startDate)
        remote.morningFeeling = nil
        remote.perceivedReadiness = nil

        _ = try XCTUnwrap(try CloudKitSessionFreshness.replaceIfStillNewer(local.id, with: remote, in: archive))

        let stored = try XCTUnwrap(try archive.retrieve(local.id))
        XCTAssertNil(stored.morningFeeling, "a feeling cleared on the other device came back")
        XCTAssertNil(stored.perceivedReadiness, "a rating cleared on the other device came back")
    }

    /// A newer copy holding every beat replaces the local one as before.
    func testANewerCopyWithEveryBeatIsTakenAsItIs() throws {
        let (archive, directory) = makeArchive()
        defer { removeDirectory(directory) }
        let (local, remote) = try archivedSessionWithNewerICloudCopy(in: archive)

        let result = try XCTUnwrap(try CloudKitSessionFreshness.replaceIfStillNewer(local.id, with: remote, in: archive))

        XCTAssertFalse(result.keptLocalBeats)
        XCTAssertEqual(try archive.retrieve(local.id)?.notes, "from iCloud")
    }

    func testStampIsWholeSeconds() {
        let stamp = CloudKitSessionFreshness.stamp(at: earlier.addingTimeInterval(0.9), after: nil)
        XCTAssertEqual(stamp, earlier)
    }

    /// An edit made after this device saw a later stamp from another device's
    /// clock is stamped after it, so it wins; a stamp seen earlier than the
    /// clock changes nothing.
    func testAnEditAfterSeeingAnotherDevicesStampIsStampedAfterIt() {
        let otherClock = earlier.addingTimeInterval(3_600.4)
        XCTAssertEqual(CloudKitSessionFreshness.stamp(at: earlier, after: otherClock), earlier.addingTimeInterval(3_601))
        XCTAssertEqual(
            CloudKitSessionFreshness.decide(
                localModifiedAt: CloudKitSessionFreshness.stamp(at: earlier, after: otherClock), remoteModifiedAt: otherClock
            ),
            .keepLocal
        )
        XCTAssertEqual(CloudKitSessionFreshness.stamp(at: otherClock, after: earlier), earlier.addingTimeInterval(3_600))
    }

    // MARK: - Upload

    func testRecordCarriesTheStampOnlyWhenTheSessionHasOne() {
        var session = makeSession()
        let unstamped = makeRecord(for: session.id)
        CloudKitSessionFreshness.stampRecord(unstamped, from: session, fields: CloudOptionalFields())
        XCTAssertNil(unstamped[CloudKitSessionFreshness.modifiedAtField])

        session.modifiedAt = later
        let stamped = makeRecord(for: session.id)
        CloudKitSessionFreshness.stampRecord(stamped, from: session, fields: CloudOptionalFields())
        XCTAssertEqual(CloudKitSessionFreshness.modifiedAt(of: stamped), later)
    }

    /// A routine re-upload of an older copy must not undo an edit made on
    /// another device; the session counts as uploaded and the pull imports.
    func testUploadDoesNotOverwriteANewerServerCopy() {
        let id = UUID()
        let server = makeRecord(for: id, modifiedAt: later, probe: "server")
        let local = makeRecord(for: id, modifiedAt: earlier, probe: "local")
        var state = makeSyncState()
        state.markRemoved(id)

        XCTAssertFalse(CloudKitSessionFreshness.overwrite(server, with: local, fields: CloudOptionalFields(), yieldingIn: &state))
        XCTAssertEqual(server["probe"] as? String, "server")
        XCTAssertTrue(state.uploadedSessionIds.contains(id))
        XCTAssertFalse(state.pendingUploadIds.contains(id))
    }

    func testUnstampedUploadYieldsToAStampedServerCopy() {
        let id = UUID()
        let server = makeRecord(for: id, modifiedAt: earlier, probe: "server")
        let local = makeRecord(for: id, modifiedAt: nil, probe: "local")
        var state = makeSyncState()
        XCTAssertFalse(CloudKitSessionFreshness.overwrite(server, with: local, fields: CloudOptionalFields(), yieldingIn: &state))
        XCTAssertEqual(server["probe"] as? String, "server")
    }

    func testNewerLocalEditOverwritesTheServerCopy() {
        let id = UUID()
        let server = makeRecord(for: id, modifiedAt: earlier, probe: "server")
        let local = makeRecord(for: id, modifiedAt: later, probe: "local")
        var state = makeSyncState()
        XCTAssertTrue(CloudKitSessionFreshness.overwrite(server, with: local, fields: CloudOptionalFields(), yieldingIn: &state))
        XCTAssertEqual(server["probe"] as? String, "local")
        XCTAssertEqual(CloudKitSessionFreshness.modifiedAt(of: server), later)
        XCTAssertFalse(state.uploadedSessionIds.contains(id))
    }

    /// A restore carries no newer stamp than the tombstone it replaces; it
    /// must still override it rather than leave the deletion in iCloud.
    func testRestoreOverridesANewerTombstone() {
        let id = UUID()
        let server = makeRecord(for: id, modifiedAt: later)
        server["isDeleted"] = 1 as CKRecordValue
        let local = makeRecord(for: id, modifiedAt: earlier, probe: "local")
        local["isDeleted"] = 0 as CKRecordValue
        var state = makeSyncState()
        XCTAssertTrue(CloudKitSessionFreshness.overwrite(server, with: local, restoring: true, fields: CloudOptionalFields(), yieldingIn: &state))
        XCTAssertEqual(server["probe"] as? String, "local")
    }

    /// A routine re-upload writes `isDeleted = 0`; the restore marker already
    /// on the record must survive it.
    func testReuploadKeepsTheRestoreMarker() {
        let id = UUID()
        let server = makeRecord(for: id, modifiedAt: earlier)
        server["isDeleted"] = TrashRestoreCoordinator.restoredMarker as CKRecordValue
        let local = makeRecord(for: id, modifiedAt: later)
        local["isDeleted"] = 0 as CKRecordValue
        var state = makeSyncState()
        XCTAssertTrue(CloudKitSessionFreshness.overwrite(server, with: local, fields: CloudOptionalFields(), yieldingIn: &state))
        XCTAssertEqual(server["isDeleted"] as? Int64, TrashRestoreCoordinator.restoredMarker)
    }

    /// The reviewer's sequence: deleted and then restored on device A at
    /// `restoredAt`; deleted on device B, offline, ten minutes later; then A
    /// re-uploads the session for a tag edit, which moves the record's
    /// modification date past B's deletion. The restore keeps its own time
    /// through the re-upload, so B's deletion stays.
    func testAReuploadAfterARestoreDoesNotUndoALaterDeletionOnAnotherDevice() {
        let id = UUID()
        let restoredAt = Date(timeIntervalSince1970: 1_790_000_000)
        let deletedOnB = restoredAt.addingTimeInterval(600)
        let reuploadedAt = deletedOnB.addingTimeInterval(600)
        let server = makeRecord(for: id, modifiedAt: earlier)
        server["isDeleted"] = TrashRestoreCoordinator.restoredMarker as CKRecordValue
        server[TrashRestoreCoordinator.restoredAtField] = restoredAt as CKRecordValue
        let tagEdit = makeRecord(for: id, modifiedAt: later, probe: "tag edit")
        tagEdit["isDeleted"] = 0 as CKRecordValue
        var state = makeSyncState()

        XCTAssertTrue(CloudKitSessionFreshness.overwrite(server, with: tagEdit, fields: CloudOptionalFields(), yieldingIn: &state))

        XCTAssertEqual(TrashRestoreCoordinator.restoredAt(of: server), restoredAt, "the re-upload moved the restore's time")
        XCTAssertFalse(TrashRestoreCoordinator.restoreIsNewer(
            isRestore: (server["isDeleted"] as? Int64) == TrashRestoreCoordinator.restoredMarker,
            restoredAt: TrashRestoreCoordinator.restoredAt(of: server),
            recordModifiedAt: reuploadedAt, thanDeletionAt: deletedOnB
        ), "B's later deletion was dropped for the re-upload")
        XCTAssertTrue(TrashRestoreCoordinator.restoreIsNewer(
            isRestore: true, restoredAt: restoredAt, recordModifiedAt: reuploadedAt,
            thanDeletionAt: restoredAt.addingTimeInterval(-600)
        ), "a deletion made before the restore still yields to it")
    }

    /// A record restored by a build that kept no restore time is given its
    /// modification date before the re-upload (the latest the restore can
    /// have been), so later re-uploads do not move it either.
    func testAReuploadFixesTheRestoreTimeOfAnOlderMarkedRecord() {
        let server = makeRecord(for: UUID(), modifiedAt: earlier)
        let lastSaved = Date(timeIntervalSince1970: 1_790_000_000)

        TrashRestoreCoordinator.carryRestore(
            onto: server, serverDeleted: TrashRestoreCoordinator.restoredMarker, restoredAt: nil, modifiedAt: lastSaved,
            fields: CloudOptionalFields()
        )

        XCTAssertEqual(server["isDeleted"] as? Int64, TrashRestoreCoordinator.restoredMarker)
        XCTAssertEqual(TrashRestoreCoordinator.restoredAt(of: server), lastSaved)
    }

    /// Fields an older build wrote and this one no longer does are cleared.
    func testOverwriteClearsFieldsTheLocalRecordDoesNotCarry() {
        let id = UUID()
        let server = makeRecord(for: id, modifiedAt: earlier)
        server["recoveryScore"] = 7.5 as CKRecordValue
        let local = makeRecord(for: id, modifiedAt: later, probe: "local")
        var state = makeSyncState()
        XCTAssertTrue(CloudKitSessionFreshness.overwrite(server, with: local, fields: CloudOptionalFields(), yieldingIn: &state))
        XCTAssertNil(server["recoveryScore"])
        XCTAssertEqual(server["probe"] as? String, "local")
    }

    // MARK: - Pull

    /// What the upload strips is kept from the local copy while the sleep
    /// window is unchanged; the edit itself comes from the remote copy.
    func testReplacementKeepsLocalOnlyFields() {
        var local = makeSession()
        local.sleepSnapshot = makeSleep()
        local.vitalsSnapshot = makeVitals()
        local.healthKitExportedAt = earlier
        var remote = local
        remote.sleepSnapshot = nil
        remote.vitalsSnapshot = nil
        remote.healthKitExportedAt = nil
        remote.morningFeeling = 2
        remote.modifiedAt = later

        let merged = CloudKitSessionFreshness.replacing(local, with: remote)
        XCTAssertEqual(merged.morningFeeling, 2)
        XCTAssertEqual(merged.modifiedAt, later)
        XCTAssertNotNil(merged.sleepSnapshot)
        XCTAssertEqual(merged.vitalsSnapshot, local.vitalsSnapshot)
        XCTAssertEqual(merged.healthKitExportedAt, earlier)
    }

    /// After a sleep edit the local snapshot describes the old window; it is
    /// dropped so the pulled-session backfill re-derives it.
    func testReplacementDropsSleepSnapshotAfterASleepEdit() {
        var local = makeSession()
        local.sleepSnapshot = makeSleep()
        var remote = local
        remote.sleepSnapshot = nil
        remote.sleepStartMs = 1_800_000
        remote.sleepUserAdjusted = true

        XCTAssertNil(CloudKitSessionFreshness.replacing(local, with: remote).sleepSnapshot)
    }

    /// An iCloud copy without a sleep window (sleep stays on each device)
    /// does not take this device's sleep away.
    func testReplacementKeepsLocalSleepWhenTheICloudCopyHasNone() {
        var local = makeSession()
        local.sleepSnapshot = makeSleep()
        local.sleepStartMs = 600_000
        local.sleepEndMs = 25_000_000
        local.sleepUserAdjusted = true
        let remote = CloudSessionPayload.uploadable(local)

        let merged = CloudKitSessionFreshness.replacing(local, with: remote)
        XCTAssertEqual(merged.sleepStartMs, 600_000)
        XCTAssertEqual(merged.sleepEndMs, 25_000_000)
        XCTAssertEqual(merged.sleepUserAdjusted, true)
        XCTAssertNotNil(merged.sleepSnapshot)
    }

    // MARK: - What leaves the device

    /// Nothing read from HealthKit is in the uploaded session; the app's own
    /// measurements and scores are.
    func testUploadablePayloadCarriesNoHealthKitReadings() {
        let session = makeSessionWithHealthKitReadings()
        let payload = CloudSessionPayload.uploadable(session)

        XCTAssertNil(payload.sleepSnapshot)
        XCTAssertNil(payload.vitalsSnapshot)
        XCTAssertNil(payload.sleepStartMs)
        XCTAssertNil(payload.sleepEndMs)
        XCTAssertNil(payload.sleepUserAdjusted)
        XCTAssertNil(payload.trainingSnapshot?.vo2Max)
        XCTAssertNil(payload.trainingSnapshot?.recentWorkouts)
        XCTAssertEqual(payload.trainingSnapshot?.ctl, 50)
        XCTAssertEqual(payload.scoreBreakdown?.factors.first { $0.label == "Sleep" }?.detail, "")
        XCTAssertEqual(payload.scoreBreakdown?.factors.first { $0.label == "Sleep" }?.score, 70)
        XCTAssertEqual(payload.scoreBreakdown?.factors.first { $0.label == "HRV" }?.detail, "RMSSD 60 ms")
        XCTAssertEqual(payload.workoutMetadata?.hrrSamples?.map(\.provenance), [.strap])
        XCTAssertEqual(payload.recoveryScore, 7.5)
    }

    /// A device holding the session gets its HealthKit readings back when a
    /// newer iCloud copy replaces it.
    func testReplacementRestoresLocalHealthKitReadings() {
        let local = makeSessionWithHealthKitReadings()
        var remote = CloudSessionPayload.uploadable(local)
        remote.morningFeeling = 4

        let merged = CloudKitSessionFreshness.replacing(local, with: remote)
        XCTAssertEqual(merged.morningFeeling, 4)
        XCTAssertEqual(merged.trainingSnapshot?.vo2Max, 52)
        XCTAssertEqual(merged.trainingSnapshot?.recentWorkouts?.count, 1)
        XCTAssertEqual(merged.scoreBreakdown?.factors.first { $0.label == "Sleep" }?.detail, "7h 10m asleep")
        XCTAssertEqual(merged.workoutMetadata?.hrrSamples?.count, 2)
        XCTAssertEqual(merged.vitalsSnapshot, local.vitalsSnapshot)
    }

    /// Sessions read out of Apple Health whole are refused by the one record
    /// builder every upload goes through.
    func testHealthKitSourcedSessionsAreNeverBuiltIntoARecord() {
        var imported = makeSession()
        imported.deviceProvenance = DeviceProvenance(
            deviceId: "healthkit-import", deviceModel: "Apple Health", firmwareVersion: nil,
            recordingMode: .imported, appVersion: "1", osVersion: "1", capturedAt: earlier
        )
        let zone = CKRecordZone.ID(zoneName: "FreshnessTests", ownerName: CKCurrentUserDefaultName)
        XCTAssertTrue(CloudSessionPayload.isHealthKitSourced(imported))
        XCTAssertThrowsError(try CloudKitSyncManager.buildSessionRecord(from: imported, zoneID: zone, recordTypeName: "HRVSession", fields: CloudOptionalFields())) {
            XCTAssertTrue($0 is CloudUploadExclusion)
        }
        var breathe = makeSession()
        breathe.sessionType = .breathe
        XCTAssertTrue(CloudSessionPayload.isHealthKitSourced(breathe))
        XCTAssertFalse(CloudSessionPayload.isHealthKitSourced(makeSession()))
    }

    /// Sample nights stay on the device that made them: the builder refuses
    /// them, so the push keeps them local-only.
    func testSampleNightsAreNeverBuiltIntoARecord() {
        var sample = makeSession()
        sample.tags = [DemoSessionSeeder.demoTag]
        let zone = CKRecordZone.ID(zoneName: "FreshnessTests", ownerName: CKCurrentUserDefaultName)
        XCTAssertThrowsError(try CloudKitSyncManager.buildSessionRecord(from: sample, zoneID: zone, recordTypeName: "HRVSession", fields: CloudOptionalFields())) {
            guard case CloudUploadExclusion.sampleData? = $0 as? CloudUploadExclusion else {
                return XCTFail("expected the sample-data exclusion, got \($0)")
            }
        }
        XCTAssertFalse(DemoSessionSeeder.isSampleData(makeSession().tags))
    }

    /// The ids the importer stamps are the ones the upload refuses.
    @MainActor
    func testHealthKitDeviceIdsMatchTheImporter() {
        XCTAssertEqual(CloudSessionPayload.healthKitDeviceIds, [
            ImportedWorkoutBuilder.Source.appleHealth(sourceName: "").deviceId,
            ImportedWorkoutBuilder.Source.appleHealthSamples.deviceId
        ])
    }

    // MARK: - Stored field

    func testModifiedAtRoundTripsAndIsAbsentFromLegacyPayloads() throws {
        var session = makeSession()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let legacy = try decoder.decode(HRVSession.self, from: encoder.encode(session))
        XCTAssertNil(legacy.modifiedAt)

        session.modifiedAt = later
        let decoded = try decoder.decode(HRVSession.self, from: encoder.encode(session))
        XCTAssertEqual(decoded.modifiedAt, later)
        let entry = SessionArchiveEntry.make(from: decoded, hash: "h", filePath: "f.json")
        XCTAssertEqual(entry.modifiedAt, later)
        let entryCopy = try decoder.decode(SessionArchiveEntry.self, from: encoder.encode(entry))
        XCTAssertEqual(entryCopy.modifiedAt, later)
    }

    // MARK: - Helpers

    // MARK: - Pull: an edit made while the iCloud copy downloads

    /// The pull decides the iCloud copy is newer, then downloads it. An edit
    /// saved here meanwhile is newer still, and must survive the replacement.
    func testAnEditMadeWhileTheICloudCopyDownloadsIsKept() throws {
        let (archive, directory) = makeArchive()
        defer { removeDirectory(directory) }
        let (local, remote) = try archivedSessionWithNewerICloudCopy(in: archive)
        XCTAssertEqual(decide(local: archive.entryById(local.id)?.modifiedAt, remote: remote.modifiedAt), .importRemote)

        try archive.update(local.id) { $0.notes = "edited here" }

        XCTAssertNil(try CloudKitSessionFreshness.replaceIfStillNewer(local.id, with: remote, in: archive))
        XCTAssertEqual(try archive.retrieve(local.id)?.notes, "edited here", "the download overwrote a newer local edit")
    }

    func testANewerICloudCopyWithNoEditHereReplacesTheLocalCopy() throws {
        let (archive, directory) = makeArchive()
        defer { removeDirectory(directory) }
        let (local, remote) = try archivedSessionWithNewerICloudCopy(in: archive)

        XCTAssertNotNil(try CloudKitSessionFreshness.replaceIfStillNewer(local.id, with: remote, in: archive))
        XCTAssertEqual(try archive.retrieve(local.id)?.notes, "from iCloud")
    }

    /// Stamped in the past, so an edit made now is newer than both copies.
    private func archivedSessionWithNewerICloudCopy(in archive: SessionArchive) throws -> (HRVSession, HRVSession) {
        var local = makeSession()
        let beats = (0 ..< 200).map { RRPoint(t_ms: Int64($0) * 1000, rr_ms: $0 % 2 == 0 ? 990 : 1010) }
        local.rrSeries = RRSeries(points: beats, sessionId: local.id, startDate: local.startDate)
        local.modifiedAt = CloudKitSessionFreshness.stamp(at: Date().addingTimeInterval(-3600), after: nil)
        _ = try archive.archive(local, skipSameNightMerge: true)
        var remote = local
        remote.notes = "from iCloud"
        remote.modifiedAt = CloudKitSessionFreshness.stamp(at: Date().addingTimeInterval(-1800), after: nil)
        return (local, remote)
    }

    private func makeArchive() -> (SessionArchive, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudKitSessionFreshnessTests-\(UUID().uuidString)", isDirectory: true)
        let archive = SessionArchive(
            directory: directory,
            sleepScheduleProvider: { SleepSchedule(bedtimeHour: 22, bedtimeMinute: 0, sleepHours: 8.0) },
            sessionMergeModeProvider: { .defaultGap },
            mergeGapProvider: { 4.5 * 3600 }
        )
        return (archive, directory)
    }

    private func removeDirectory(_ directory: URL) {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            // swallow-ok: a test that archived nothing leaves no directory to remove.
        }
    }

    private func decide(
        local: Date?, remote: Date?, onTie: CloudKitSessionFreshness.Decision = .keepLocal
    ) -> CloudKitSessionFreshness.Decision {
        CloudKitSessionFreshness.decide(localModifiedAt: local, remoteModifiedAt: remote, onTie: onTie)
    }

    private func makeSession() -> HRVSession {
        HRVSession(
            id: UUID(), startDate: earlier, endDate: later, state: .complete,
            rrSeries: nil, analysisResult: nil, artifactFlags: nil
        )
    }

    private func makeRecord(for id: UUID, modifiedAt: Date? = nil, probe: String? = nil) -> CKRecord {
        let zone = CKRecordZone.ID(zoneName: "FreshnessTests", ownerName: CKCurrentUserDefaultName)
        let record = CKRecord(recordType: "HRVSession", recordID: CKRecord.ID(recordName: id.uuidString, zoneID: zone))
        if let modifiedAt { record[CloudKitSessionFreshness.modifiedAtField] = modifiedAt as CKRecordValue }
        if let probe { record["probe"] = probe as CKRecordValue }
        return record
    }

    private func makeSyncState() -> CloudKitSyncState {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudKitSessionFreshnessTests_\(UUID().uuidString).json")
        return CloudKitSyncState(syncStateURL: url)
    }

    private func makeSessionWithHealthKitReadings() -> HRVSession {
        var session = makeSession()
        session.recoveryScore = 7.5
        session.sleepSnapshot = makeSleep()
        session.vitalsSnapshot = makeVitals()
        session.sleepStartMs = 600_000
        session.sleepEndMs = 25_000_000
        session.sleepUserAdjusted = true
        session.trainingSnapshot = TrainingContext(
            atl: 40, ctl: 50, tsb: 10, yesterdayTrimp: 80, vo2Max: 52, daysSinceHardWorkout: 2,
            recentWorkouts: [WorkoutSnapshot(date: earlier, type: "Run", durationMinutes: 45, trimp: 80)]
        )
        session.scoreBreakdown = RecoveryScoreCalculator.ScoreBreakdown(
            compositeScore: 75, tier: 2,
            factors: [
                .init(label: "HRV", detail: "RMSSD 60 ms", score: 80, weight: 0.7, impact: .positive),
                .init(label: "Sleep", detail: "7h 10m asleep", score: 70, weight: 0.3, impact: .neutral)
            ],
            penalties: []
        )
        var workout = WorkoutMetadata(sport: .run)
        workout.hrrSamples = [
            HRRSample(offsetSec: 60, hr: 130, drop: 30, peakHR: 160, provenance: .strap),
            HRRSample(offsetSec: 60, hr: 132, drop: 28, peakHR: 160, provenance: .watchSamples)
        ]
        session.workoutMetadata = workout
        return session
    }

    private func makeSleep() -> SleepData {
        SleepData(
            date: earlier, totalSleepMinutes: 420, inBedMinutes: 460,
            deepSleepMinutes: 90, remSleepMinutes: 80, awakeMinutes: 20,
            sleepEfficiency: 91, boundarySource: .recordingBounds
        )
    }

    private func makeVitals() -> RecoveryVitals {
        RecoveryVitals(
            respiratoryRate: 14, respiratoryRateBaseline: 14.5, oxygenSaturation: nil,
            oxygenSaturationMin: nil, wristTemperature: nil, wristTemperatureBaseline: nil,
            restingHeartRate: 52
        )
    }
}

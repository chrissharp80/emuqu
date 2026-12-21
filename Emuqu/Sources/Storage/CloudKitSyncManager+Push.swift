import CloudKit
import CryptoKit
import Foundation

// The push half of CloudKit sync. The manager's state, configuration and the
// full-sync orchestration that drives both halves live in
// `CloudKitSyncManager.swift`.

/// Failures specific to preparing a record for upload.
enum CloudSyncError: LocalizedError {
    /// The device key is unreachable, so the payload cannot be encrypted.
    ///
    /// Fail closed. Guideline 5.1.3(ii) forbids storing personal health
    /// information in iCloud, so a plaintext fallback would upload exactly
    /// what the rule prohibits. A skipped backup can be retried; an uploaded
    /// one cannot be recalled.
    case encryptionUnavailable

    /// Shown in Settings for both session and settings backups, so it names
    /// neither.
    var errorDescription: String? {
        switch self {
        case .encryptionUnavailable:
            return String(
                localized: "The encryption key is unavailable, and data is never uploaded to iCloud unencrypted.",
                bundle: LanguageManager.appBundle
            )
        }
    }
}

/// A session that is never uploaded. Not a failure: the push keeps it on
/// this device (`CloudKitSyncState.markLocalOnly`).
enum CloudUploadExclusion: Error {
    /// Read out of Apple Health whole (`CloudSessionPayload.isHealthKitSourced`).
    case healthKitSourced
    /// A sample night (`DemoSessionSeeder.isSampleData`). Its removal and the
    /// baseline it fed are this device's only, so in iCloud it would score
    /// other devices' nights against synthetic data nothing removes there.
    case sampleData
}

/// An upload not sent because uploads stopped being allowed while it was
/// prepared (`CloudKitSyncManager.saveUpload`). Not a failure of the session:
/// nothing is counted against it, and it waits in the queue for sync to run
/// again.
struct CloudUploadStopped: Error {}

extension CloudKitSyncManager {
    // MARK: - Push (Upload Pending)

    /// Exponential-backoff ceiling: a session is never skipped for more than
    /// this many cycles in a row.
    nonisolated static let maxBackoffCycles = 32

    /// Advancing counter for the retry backoff.
    ///
    /// A deferral test built only from the session's UUID bucket and its
    /// failure count — both constant while an item is being skipped — never
    /// makes a deferred session eligible again. Something in
    /// the deferral test has to change between cycles; this is it.
    private static var pushCycleCounter = 0
    /// Shifting by more than this overflows before `maxBackoffCycles` can clamp
    /// the result.
    nonisolated static let maxBackoffExponent = 6

    // DESIGN NOTE on serial vs batched uploads.
    // CKModifyRecordsOperation would parallelise these saves into a single
    // network roundtrip, but it would also collapse per-session failure
    // handling (serverRecordChanged retry, the deleted-zone stop,
    // exponential backoff per session ID, schema-unavailable
    // circuit breaker) into a batch-level failure mode that's far harder to
    // recover from. The serial loop below intentionally keeps each save
    // independent so one bad record (e.g. malformed asset on disk) doesn't
    // poison the whole batch.
    //
    // The four decision blocks (batch selection, backoff, prep-failure
    // classification, zone recovery) are named functions rather than inline
    // so each is readable on its own.
    /// A zone found gone ends the cycle (`handleZoneGone`), and so does an
    /// account change: nothing more is uploaded once the signed-in account is
    /// no longer the confirmed one.
    ///
    /// The backoff counter advances on every cycle that gets this far, one
    /// whose whole batch is deferred included; advanced only after a
    /// non-empty batch, it would freeze while every pending session was
    /// deferred and none of them would be tried again. It advances once per
    /// sync, not once per batch: the sessions a sync tries are chosen once,
    /// before its first batch, so backoff still spaces retries across syncs.
    /// Each session's turn counts as progress for the stall watchdog, failed
    /// or not.
    func pushPendingSessions() async {
        lastPushErrorMessage = nil
        carryPushStopIntoSync(at: Date())
        guard cloudUploadsAllowed, !schemaUnavailable, pushStop == nil else { return }
        let eligible = pendingPushIds()
        Self.pushCycleCounter &+= 1
        await Self.drain(
            eligible, batchSize: CloudSyncConstants.pushBatchLimit,
            push: { await self.pushBatch($0) },
            outstanding: { self.outstandingUploadIds }
        )
    }

    /// Push `ids` a batch of `batchSize` at a time. The next batch follows
    /// only while the last one took at least one of its sessions out of the
    /// outstanding set (`outstanding`) and did not ask the push to stop
    /// (`push` returning true: the zone gone, sync off, another account, the
    /// schema missing, the watchdog fired).
    static func drain(
        _ ids: [UUID], batchSize: Int,
        push: ([UUID]) async -> Bool,
        outstanding: () -> Set<UUID>
    ) async {
        guard batchSize > 0 else { return }
        for start in stride(from: 0, to: ids.count, by: batchSize) {
            let batch = Array(ids[start ..< min(start + batchSize, ids.count)])
            let stopped = await push(batch)
            if stopped || outstanding().isSuperset(of: batch) { return }
        }
    }

    /// One batch of the push, its outcomes saved at the end. True when the
    /// push must stop.
    private func pushBatch(_ batch: [UUID]) async -> Bool {
        var stopped = false
        for sessionId in batch {
            // Sync switched off mid-batch: nothing more goes up.
            if schemaUnavailable || Task.isCancelled || !isAccountConfirmed || !cloudUploadsAllowed {
                stopped = true
                break
            }
            defer { noteSyncProgress() }
            guard let prepared = await prepareUpload(sessionId) else { continue }
            if await pushOne(prepared, sessionId: sessionId) {
                stopped = true
                break
            }
        }
        await state.saveSyncStateAsync()
        await state.savePendingQueueAsync()
        return stopped
    }

    /// Heavyweight prep (retrieve + decrypt + encode + compress + temp
    /// file write) runs off MainActor. The MainActor only does the CK
    /// save itself (which is async and yields anyway). Without this,
    /// each iteration burned 50–300 ms of main-thread time on a
    /// backlog of 100+ sessions.
    /// Gone from the archive (merged away, deduped, deleted): there is
    /// nothing to upload, so it leaves the queue instead of taking a batch
    /// slot every cycle. A Trash restore still being rebuilt (from its raw
    /// backup) is not in the archive yet: it stays queued for when it is.
    private func dropIfGoneFromArchive(_ sessionId: UUID) {
        guard !trashRestore.isRestored(sessionId) else { return }
        debugLog("[CloudKit] Push: session \(sessionId.uuidString.prefix(8)) is no longer in the archive — dropped from the queue")
        state.markDeleted(sessionId)
    }

    private func prepareUpload(_ sessionId: UUID) async -> PreparedUpload? {
        do {
            guard let prepared = try await prepareUploadOffMain(sessionId: sessionId) else {
                dropIfGoneFromArchive(sessionId)
                return nil
            }
            return prepared
        } catch is CloudUploadExclusion {
            await keepOnDevice(sessionId)
            return nil
        } catch {
            // A prep the stall watchdog abandoned reports nothing into the
            // sync that already owns the state.
            guard !Task.isCancelled else { return nil }
            if await quarantineIfNoKeyOpens(error, sessionId: sessionId) { return nil }
            await handlePrepFailure(error, sessionId: sessionId)
            return nil
        }
    }

    /// Save one prepared record. Returns true when the whole push cycle should
    /// stop (the zone is gone, the schema turned out to be unavailable, or the
    /// stall watchdog fired while the save ran); false continues with the next
    /// session.
    ///
    /// A save that returns after the watchdog fired marks nothing: the next
    /// sync already owns the state, and uploads the session again over its own
    /// record. Nor does one that returns once the account is no longer
    /// confirmed (sync stopped meanwhile, which reset the bookkeeping, or the
    /// account changed): the cycle ends, and the session is not marked
    /// uploaded into the reset state.
    ///
    /// The record's temp asset file is removed only once this session is done
    /// with — a conflict re-save reuses the same file.
    private func pushOne(_ prepared: PreparedUpload, sessionId: UUID) async -> Bool {
        defer { cleanupTempAsset(for: prepared.record) }
        do {
            let saved = try await saveUpload(prepared.record)
            guard !Task.isCancelled, isAccountConfirmed else { return true }
            state.markUploaded(sessionId)
            state.noteRecordVersion(saved.recordChangeTag, of: sessionId)
            trashRestore.clear(sessionId)
        } catch is CloudUploadStopped {
            return true
        } catch let error as CKError where error.code == .serverRecordChanged {
            return await resolveConflict(error, prepared: prepared, sessionId: sessionId)
        } catch {
            return await handleSaveFailure(error, sessionId: sessionId)
        }
        return false
    }

    /// What a failed session save does, for the batch push and the direct
    /// upload alike (a conflict is resolved by each caller first). The zone
    /// gone stops sync (`handleZoneGone`); a schema the container does not
    /// have stops CloudKit for this launch; anything else goes by its kind
    /// (`CloudErrorKind`): a retry, a stop on every upload, a session held
    /// back, or nothing. Returns true when the push cycle must stop.
    func handleSaveFailure(_ error: Error, sessionId: UUID) async -> Bool {
        // A save the stall watchdog abandoned fails into a sync that already
        // owns the state: nothing is marked, and the cycle ends.
        guard !Task.isCancelled else { return true }
        if let ckError = error as? CKError, Self.isZoneGone(ckError) {
            return await handleZoneGone(ckError, sessionId: sessionId)
        }
        CloudKitSessionFreshness.noteSaveFailure(error, uploading: sessionId)
        if Self.isPermanentSchemaError(error) {
            flagSchemaUnavailable(reason: error.localizedDescription)
            return true
        }
        return apply(CloudErrorKind.of(error), of: error, sessionId: sessionId)
    }

    /// What one kind of save failure does (`CloudErrorKind`). Returns true
    /// when the push cycle must stop.
    private func apply(_ kind: CloudErrorKind, of error: Error, sessionId: UUID) -> Bool {
        switch kind {
        case .transient:
            state.markFailed(sessionId)
            return false
        case let .containerWide(stop):
            debugLog("[CloudKit] Save of \(sessionId.uuidString.prefix(8)) failed for every upload (\((error as NSError).code)); uploads stop until \(stop.resume)", level: .warning)
            pushStop = stop
            lastPushErrorMessage = stop.message
            return true
        case .heldBack:
            debugLog("[CloudKit] iCloud refused the record of \(sessionId.uuidString.prefix(8)) (\((error as NSError).code)); held on this iPhone until it is edited or the app relaunches", level: .warning)
            heldBackByServer[sessionId] = (error as NSError).code
            return false
        case .none:
            return false
        }
    }

    /// At the start of a push: a stop that ends with the sync is dropped, and
    /// one still in force is shown as the sync's error, so Settings never
    /// reads "Up to date" or "Syncing" while nothing can go up.
    func carryPushStopIntoSync(at now: Date) {
        guard let stop = pushStop else { return }
        guard stop.survivesSyncStart(at: now) else {
            pushStop = nil
            return
        }
        lastPushErrorMessage = stop.message
    }

    /// The app's zone is not on the server: deleted with the user's iCloud
    /// data, or another account is signed in.
    nonisolated static func isZoneGone(_ error: CKError) -> Bool {
        error.code == .zoneNotFound || error.code == .userDeletedZone
    }

    // MARK: - Push helpers

    /// The outstanding sessions (`outstandingUploadIds`) this sync tries:
    /// all of them but those sitting out their backoff.
    private func pendingPushIds() -> [UUID] {
        let outstanding = outstandingUploadIds
        let eligible = outstanding.filter { !shouldDeferForBackoff($0) }
        if !outstanding.isEmpty {
            debugLog("[CloudKit] Push: \(outstanding.count) pending, \(eligible.count) tried this sync")
        }
        return Array(eligible)
    }

    /// Whether this session should sit out the current push cycle, read from
    /// its stored failure count, its stable bucket and the cycle counter.
    private func shouldDeferForBackoff(_ sessionId: UUID) -> Bool {
        Self.defersForBackoff(
            failCount: state.uploadFailureCounts[sessionId] ?? 0,
            bucket: Self.stableRetryBucket(for: sessionId),
            cycle: Self.pushCycleCounter
        )
    }

    /// Cycles between attempts for a session that has failed `failCount`
    /// times: 2^failCount, with the exponent capped before shifting (`1 << 64`
    /// is undefined) and the result capped at `maxBackoffCycles`.
    nonisolated static func backoffPeriod(failCount: Int) -> Int {
        min(1 << min(max(failCount, 0), maxBackoffExponent), maxBackoffCycles)
    }

    /// Whether a session defers on push cycle `cycle`.
    ///
    /// A session with no failures never defers. Otherwise it is tried once
    /// per backoff period, on the cycle where `(cycle + bucket) % period == 0`.
    /// The cycle counter is what makes a deferred session eligible again: the
    /// bucket and the failure count stay constant while it is skipped, so a
    /// test built from them alone would defer the same session forever. The
    /// bucket only spreads sessions that failed together across cycles.
    nonisolated static func defersForBackoff(failCount: Int, bucket: Int, cycle: Int) -> Bool {
        guard failCount > 0 else { return false }
        let period = backoffPeriod(failCount: failCount)
        return (cycle + bucket % period) % period != 0
    }

    /// Re-save a record that lost a revision race.
    ///
    /// `.serverRecordChanged` must not simply call
    /// `markUploaded`. That is wrong in the direction that loses data
    /// silently — CloudKit reports the conflict because the save did NOT
    /// happen, so the local state would say "uploaded" while the server kept the
    /// older contents. It mattered most where re-upload is the whole point:
    /// `forceReuploadSession` after a reanalysis, and the sanitation queue,
    /// both of which clear the uploaded marker precisely to overwrite an
    /// existing record.
    ///
    /// The error carries the server's record. Re-applying this device's fields
    /// onto it preserves the change tag, which is what lets the save succeed.
    /// Last writer wins, by edit time (`CloudKitSessionFreshness`): a server
    /// copy edited more recently on another device is not overwritten — the
    /// session counts as uploaded, and the pull imports the newer copy.
    ///
    /// The one exception is a deletion. A server record flagged deleted means
    /// the user removed the session on another device; copying this device's
    /// `isDeleted = 0` over it would bring the session back everywhere. The
    /// deletion wins and is applied here, the same way a pull applies it. A
    /// record marked kept on another device (`keptOnDeviceMarker`) is not
    /// overwritten either: the session counts as uploaded and the record stays
    /// a marker, as the pull leaves it.
    ///
    /// Shared by the batch push and the direct upload
    /// (`CloudKitSyncManager.resolveDirectConflict`), which persists the state
    /// afterwards. Always returns false: a conflict never stops the cycle. A
    /// re-save that returns after the stall watchdog fired marks nothing, as
    /// in `pushOne`. The server copy's edit stamp counts as seen
    /// (`CloudKitSessionFreshness.noteSeen`).
    func resolveConflict(
        _ error: CKError, prepared: PreparedUpload, sessionId: UUID
    ) async -> Bool {
        guard let serverRecord = error.serverRecord else {
            noteConflictUnresolved(sessionId, reason: "no server record in the error")
            return false
        }
        CloudKitSessionFreshness.noteSeen(CloudKitSessionFreshness.modifiedAt(of: serverRecord))
        let serverFlag = serverRecord["isDeleted"] as? Int64 ?? 0
        if serverFlag == 1, !trashRestore.isRestored(sessionId) {
            pull.applyDeletionMetDuringUpload(sessionId, deletedAt: serverRecord.modificationDate)
            return false
        }
        guard overwrites(serverRecord, with: prepared, sessionId: sessionId) else { return false }
        trashRestore.markIfReplacingTombstone(serverRecord, sessionId: sessionId)
        await saveResolved(serverRecord, sessionId: sessionId)
        return false
    }

    /// Whether this device's copy goes over `serverRecord`. Kept on another
    /// device, or yielding to a newer copy, ends the upload as done, so a
    /// Trash restore's flag goes with it: left set, this device would ignore
    /// every later deletion of the session.
    private func overwrites(_ serverRecord: CKRecord, with prepared: PreparedUpload, sessionId: UUID) -> Bool {
        let keptOnDevice = (serverRecord["isDeleted"] as? Int64) == Self.keptOnDeviceMarker
        if keptOnDevice { state.markUploaded(sessionId) }
        guard !keptOnDevice, CloudKitSessionFreshness.overwrite(
            serverRecord, with: prepared.record, restoring: trashRestore.isRestored(sessionId), yieldingIn: &state
        ) else {
            trashRestore.clear(sessionId)
            return false
        }
        return true
    }

    /// Save the server record with this device's fields on it. One that
    /// returns after the stall watchdog fired, or once the account is no
    /// longer confirmed, marks nothing.
    private func saveResolved(_ serverRecord: CKRecord, sessionId: UUID) async {
        do {
            let saved = try await saveUpload(serverRecord)
            guard !Task.isCancelled, isAccountConfirmed else { return }
            state.markUploaded(sessionId)
            state.noteRecordVersion(saved.recordChangeTag, of: sessionId)
            trashRestore.clear(sessionId)
        } catch is CloudUploadStopped {
            return
        } catch {
            noteConflictUnresolved(sessionId, reason: "\(error)", error: error)
        }
    }

    /// Leave the session pending after a conflict we could not resolve.
    ///
    /// Marked failed, never uploaded — the whole point of F2 is that a conflict
    /// is not a successful save. The backoff spaces the next attempt out rather
    /// than spinning against a device that is writing concurrently.
    private func noteConflictUnresolved(_ sessionId: UUID, reason: String, error: Error? = nil) {
        if let error { CloudKitSessionFreshness.noteSaveFailure(error) }
        state.markFailed(sessionId)
        debugLog("[CloudKit] Conflict unresolved for \(sessionId.uuidString.prefix(8)): \(reason)",
                 level: .error)
    }

    /// A held session no key on this device opens: every key was tried and
    /// none authenticated it. Retrying cannot change that, so it is
    /// quarantined, and the pull tries its iCloud copy
    /// (`CloudPullCoordinator.restoreUnopenableCopy`). True when quarantined.
    func quarantineIfNoKeyOpens(_ error: Error, sessionId: UUID) async -> Bool {
        guard Self.noKeyOpens(error) else { return false }
        state.markQuarantined(sessionId, reason: .noKeyOpens)
        await state.saveQuarantineQueueAsync()
        debugLog("[CloudKit] Push: no key on this device opens \(sessionId.uuidString.prefix(8)); held back from upload, its iCloud copy is tried at the next pull", level: .warning)
        return true
    }

    /// Whether `error` is AES-GCM refusing every key held: the key that
    /// sealed the bytes is not on this device.
    nonisolated static func noKeyOpens(_ error: Error) -> Bool {
        guard let cryptoError = error as? CryptoKitError, case .authenticationFailure = cryptoError else { return false }
        return true
    }

    /// Distinguish PERMANENT prep failures from transient ones.
    ///
    /// A hash mismatch (corrupt file) or a newer-schema payload can NEVER be
    /// fixed by retrying, yet a blanket `markFailed` keeps the id in
    /// the pending set forever, re-throwing + re-logging the same integrity
    /// error every cycle.
    ///
    /// A hash mismatch is USUALLY a stale fingerprint on good data (a write
    /// path that rewrote the file without updating its hash — see
    /// `_retrieve`), not real corruption. Repair is attempted first: if the
    /// file still decodes to a valid session, refresh the fingerprint so it
    /// syncs normally — saving the night instead of holding it back. Only
    /// quarantine when it genuinely won't decode. (`.newerSchemaVersion`
    /// isn't a hash problem, so it skips repair and quarantines directly.)
    ///
    /// Quarantine stops re-attempts (kills the spam), leaves the file on disk
    /// untouched (reversible via `state.clearQuarantine`), and surfaces via
    /// `quarantinedCount` — no silent data loss.
    ///
    /// A transient failure is retried with backoff. One the user can see the
    /// cause of (`CloudSyncError`, the encryption key being unavailable) is
    /// also kept as `lastPushErrorMessage`, which ends the full sync as an
    /// error rather than "Up to date".
    private func handlePrepFailure(_ error: Error, sessionId: UUID) async {
        guard let archiveError = error as? SessionArchive.ArchiveError,
              archiveError.isPermanentUploadFailure
        else {
            state.markFailed(sessionId)
            if let syncError = error as? CloudSyncError { lastPushErrorMessage = syncError.localizedDescription }
            debugLog("[CloudKit] Push: prep failed for \(sessionId.uuidString.prefix(8)): \(error.localizedDescription)")
            return
        }
        switch hashRepair(for: archiveError, sessionId: sessionId) {
        case .repaired:
            // Reset backoff so the now-good file uploads next cycle.
            state.clearFailureCount(sessionId)
            debugLog("[CloudKit] Push: REPAIRED stale hash for \(sessionId.uuidString.prefix(8)) — file decoded fine; will re-attempt upload next cycle", level: .warning)
        case .notNow:
            state.markFailed(sessionId)
        case .undecodable:
            state.markQuarantined(sessionId, reason: .undecodable)
            await state.saveQuarantineQueueAsync()
            debugLog("[CloudKit] Push: QUARANTINED \(sessionId.uuidString.prefix(8)) — permanent, undecodable prep failure (\(error.localizedDescription)); will not retry. File kept on disk.", level: .warning)
        }
    }

    /// A hash mismatch is repaired when the file still decodes, or left to a
    /// later retry while it cannot be read or decrypted (`.notNow`: a
    /// transient failure is never quarantined). Any other permanent failure
    /// (`.newerSchemaVersion`) is not a hash problem and counts as
    /// undecodable.
    private func hashRepair(for archiveError: SessionArchive.ArchiveError, sessionId: UUID) -> SessionArchive.HashRepair {
        guard case .hashMismatch = archiveError else { return .undecodable }
        return archive.repairSessionHashIfDecodable(sessionId: sessionId)
    }

    /// A session excluded from upload (`CloudUploadExclusion`: read out of
    /// Apple Health whole, or a sample night) stays on this device. One this
    /// device had uploaded or queued may have an iCloud copy from an earlier
    /// build; that copy's payload is removed and the record kept as a marker
    /// (`markKeptOnDevice`), not tombstoned, because a tombstone would delete
    /// the session on the user's other devices. The session is marked
    /// local-only once iCloud holds no payload of it; a failed write leaves it
    /// queued, and a later cycle tries again.
    private func keepOnDevice(_ sessionId: UUID) async {
        let mayBeInCloud = state.uploadedSessionIds.contains(sessionId) || state.pendingUploadIds.contains(sessionId)
        if mayBeInCloud {
            do {
                try await markKeptOnDevice(CKRecord.ID(recordName: sessionId.uuidString, zoneID: zoneID))
            } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
                debugLog("[CloudKit] Push: \(sessionId.uuidString.prefix(8)) has no iCloud copy to remove (\(error.code.rawValue))")
            } catch is CloudUploadStopped {
                return
            } catch {
                state.markFailed(sessionId)
                debugLog("[CloudKit] Push: could not remove the iCloud copy of \(sessionId.uuidString.prefix(8)): \(error.localizedDescription)", level: .warning)
                return
            }
        }
        state.markLocalOnly(sessionId)
        await state.saveLocalOnlyAsync()
        debugLog("[CloudKit] Push: \(sessionId.uuidString.prefix(8)) is excluded from iCloud — kept on this device only")
    }

    /// `isDeleted` value of a record whose session is kept on one device: no
    /// payload, not a deletion. Every build reads a tombstone as
    /// `isDeleted == 1` only, so an older build sees a live record without a
    /// payload and skips it.
    nonisolated static let keptOnDeviceMarker: Int64 = 2

    /// Remove the payload of a session's record and mark it kept on device,
    /// rather than delete the record. Deleted outright, the record was missing
    /// from the next listings of every other device, and one that held a copy
    /// under the same id (a stub a rebuild replaced here) uploaded it back
    /// (`reuploadSessionsMissingFromCloud`). Listed with this marker, it is
    /// left alone by the pull and counts as present. Fetched without its
    /// payload; throws `.unknownItem` when there is no record.
    ///
    /// The fetch suspends, so the write goes only while the account is still
    /// the confirmed one and the sync was not abandoned; otherwise it throws
    /// `CloudUploadStopped` with nothing written, and the session is not
    /// marked kept on device for an account that was not asked.
    func markKeptOnDevice(_ recordID: CKRecord.ID) async throws {
        let fetched = try await privateDB.records(for: [recordID], desiredKeys: ["isDeleted"])
        guard let record = try fetched[recordID]?.get() else { throw CKError(.unknownItem) }
        record["isDeleted"] = Self.keptOnDeviceMarker as CKRecordValue
        record["sessionData"] = nil
        guard isAccountConfirmed, !Task.isCancelled else { throw CloudUploadStopped() }
        _ = try await privateDB.save(record)
    }

    /// Zone gone server-side: the app's iCloud data was deleted (Delete All My
    /// Data on another device, or the iCloud settings), or the account
    /// changed. Recreating the zone and uploading into it undid the deletion,
    /// so the cycle ends here and `CloudAccountGuard.zoneWasDeleted` stops
    /// sync for the user to opt in again. When the account cannot be checked,
    /// the session stays queued and the reason ends the sync as an error.
    /// Always `true`: every remaining push would meet the same zone.
    private func handleZoneGone(_ error: CKError, sessionId: UUID) async -> Bool {
        debugLog("[CloudKit] Save: zone gone (\(error.code.rawValue)) — iCloud data was deleted, or the account changed", level: .warning)
        if let message = await accountGuard.zoneWasDeleted() {
            state.markFailed(sessionId)
            lastPushErrorMessage = message
        }
        return true
    }

    /// Stable retry-spreading bucket derived from the UUID's own bytes —
    /// unlike `hashValue`, identical across launches, so a session's place in
    /// the retry spread does not reshuffle at each launch. The failure counts
    /// themselves are kept in memory only (`CloudKitSyncState`), so every
    /// backoff starts over when the app is relaunched.
    nonisolated static func stableRetryBucket(for id: UUID) -> Int {
        let b = id.uuid
        return Int(b.0) | (Int(b.1) << 8) | (Int(b.2) << 16)
    }

    /// Bundle of everything needed to call `privateDB.save(record)`.
    struct PreparedUpload: Sendable {
        let record: CKRecord
    }

    /// Move the expensive part of upload prep off the main actor.
    /// Returns nil only when the session cannot be retrieved (e.g., deleted
    /// between scheduling and execution). Throws on encode/encrypt errors.
    func prepareUploadOffMain(sessionId: UUID) async throws -> PreparedUpload? {
        let archive = self.archive
        let zoneID = self.zoneID
        let recordTypeName = self.recordType
        return try await Task.detached(priority: .utility) { () -> PreparedUpload? in
            guard let session = try archive.retrieve(sessionId) else { return nil }
            let record = try Self.buildSessionRecord(from: session, zoneID: zoneID, recordTypeName: recordTypeName)
            return PreparedUpload(record: record)
        }.value
    }

    /// Off-main version of `createRecord(from:)`. Pure compute + temp file
    /// write, no actor-isolated state read. Marked `nonisolated` so it
    /// can run from a detached task without main-actor hops.
    ///
    /// Throws `CloudUploadExclusion` for a session read out of Apple Health
    /// whole, or a sample night: this is the one builder every upload goes
    /// through, so the refusal here covers every path.
    nonisolated static func buildSessionRecord(from session: HRVSession, zoneID: CKRecordZone.ID, recordTypeName: String) throws -> CKRecord {
        guard !CloudSessionPayload.isHealthKitSourced(session) else { throw CloudUploadExclusion.healthKitSourced }
        guard !DemoSessionSeeder.isSampleData(session.tags) else { throw CloudUploadExclusion.sampleData }
        let recordID = CKRecord.ID(recordName: session.id.uuidString, zoneID: zoneID)
        let record = CKRecord(recordType: recordTypeName, recordID: recordID)
        record["sessionId"] = session.id.uuidString as CKRecordValue
        record["startDate"] = session.startDate as CKRecordValue
        record["isDeleted"] = 0 as CKRecordValue
        CloudKitSessionFreshness.stampRecord(record, from: session)
        // `recoveryScore`, `meanRMSSD` and `sessionType` are deliberately NOT
        // written as plaintext CKRecord fields. Nothing reads them back — the
        // pull path re-derives them from the payload — so they would be health information
        // published to iCloud for no functional gain.
        record["sessionData"] = try sessionAsset(for: session)
        return record
    }

    /// The session's payload as a record carries it: without its HealthKit
    /// readings, compressed and encrypted, in a protected temp file that
    /// `cleanupTempAsset` removes after the save.
    nonisolated static func sessionAsset(for session: HRVSession) throws -> CKAsset {
        CKAsset(fileURL: try writeAssetFile(try compressedPayload(for: session), sessionId: session.id))
    }

    /// What the (encrypted) session payload contains: the session without
    /// anything read from HealthKit and without the auto-window comparison
    /// (`CloudSessionPayload.uploadable` lists what stays behind).
    ///
    /// What does go up is still health data — the strap's `rrSeries`, the
    /// app's analysis and scores (`analysisResult`, `recoveryScore`,
    /// `frozenReadiness`, `hrvDataQuality`, the score breakdown's sub-scores),
    /// the app's training-load figures, a workout's GPS track and per-second
    /// samples, `tags`, `notes` and the morning feeling. What keeps it out of
    /// reach is the encryption in `CloudPayloadCodec.sealForUpload`, not this
    /// function.
    nonisolated private static func compressedPayload(for session: HRVSession) throws -> Data {
        let sanitized = CloudSessionPayload.uploadable(session)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        let compressed = try DataCompression.compress(try encoder.encode(sanitized))
        return try CloudPayloadCodec.sealForUpload(compressed)
    }

    /// The CKAsset temp file, deleted right after the save
    /// (`cleanupTempAsset`). Its bytes are already sealed
    /// (`compressedPayload`). The class is until-first-unlock, not complete:
    /// a sync running in the background while the device is locked must
    /// still be able to read the file to upload it.
    nonisolated private static func writeAssetFile(_ compressedData: Data, sessionId: UUID) throws -> URL {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ck_\(sessionId.uuidString)_\(UUID().uuidString.prefix(8))")
            .appendingPathExtension("gz")
        try compressedData.write(to: tempURL, options: [.completeFileProtectionUntilFirstUserAuthentication])
        return tempURL
    }

    // MARK: - Zone Management

    /// Create the session zone unless this device already has. Only for the
    /// confirmed account (`CloudAccountIdentity.isConfirmed`): a zone is never
    /// created in another Apple ID's iCloud. Only while uploads are allowed
    /// (`cloudUploadsAllowed`), read here: a sync turned off while its caller
    /// waited on the network creates nothing. Otherwise it throws
    /// `CloudAccountGuard.Halt.stopped`.
    func ensureZoneExists() async throws {
        guard !zoneCreated else { return }
        guard isAccountConfirmed, cloudUploadsAllowed else { throw CloudAccountGuard.Halt.stopped }

        let zone = CKRecordZone(zoneID: zoneID)
        do {
            _ = try await privateDB.save(zone)
            noteZoneCreated()
        } catch let error as CKError where error.code == .serverRejectedRequest {
            // Usually the zone already exists. Confirmed by fetching it before
            // it counts as created; a fetch that fails throws, so a refused
            // zone is not reported as recreated.
            _ = try await privateDB.recordZone(for: zoneID)
            debugLog("[CloudKit] Zone save rejected (\(error.code.rawValue)) but the zone exists")
            noteZoneCreated()
        }
    }

    // MARK: - Record Creation

    // `buildSessionRecord` is the single source of truth for the CK payload.
    // A second builder is how records ship without the Guideline 5.1.3
    // HealthKit strip (`CloudSessionPayload`); don't add one.

    /// Remove the temp file backing a CKAsset after the record has been saved.
    func cleanupTempAsset(for record: CKRecord) {
        guard let asset = record["sessionData"] as? CKAsset,
              let url = asset.fileURL else { return }
        removeTempFileIfNeeded(at: url, context: "session asset cleanup")
    }

    // MARK: - Live Backup (Delegated)

    func uploadLiveBackup(sessionId: UUID, points: [RRPoint], recordingStart: Date, deviceId: String?, force: Bool = false) async {
        await liveBackup.upload(sessionId: sessionId, points: points, recordingStart: recordingStart, deviceId: deviceId, force: force)
    }

    func deleteLiveBackup(sessionId: UUID) async {
        await liveBackup.delete(sessionId: sessionId)
    }

    /// Sessions whose live backup in iCloud this device uploaded
    /// (`CloudKitLiveBackupManager.uploadedHereIds`).
    var liveBackupsUploadedHere: Set<UUID> {
        liveBackup.uploadedHereIds
    }

    /// iCloud's live backups; nil when sync is off, throws when iCloud
    /// could not be read (`CloudKitLiveBackupManager.fetchAll`).
    func fetchLiveBackups() async throws -> [LiveBackupSummary]? {
        try await liveBackup.fetchAll()
    }

    // MARK: - Helpers

    func removeTempFileIfNeeded(at url: URL, context: String) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let nsError as NSError where nsError.domain == NSCocoaErrorDomain &&
                                            nsError.code == NSFileNoSuchFileError {
            // swallow-ok: the file is already gone
        } catch {
            debugLog("[CloudKit] Failed \(context): \(error)")
        }
    }

    // MARK: - Error Helpers

    func cloudKitErrorMessage(_ error: Error) -> String {
        guard let ckError = error as? CKError else { return error.localizedDescription }
        switch ckError.code {
        case .networkFailure, .networkUnavailable: return CloudSyncMessages.noInternet
        case .quotaExceeded: return CloudSyncMessages.storageFull
        case .notAuthenticated: return CloudSyncMessages.notSignedIn
        case .requestRateLimited:
            return CloudSyncMessages.rateLimited(retryAfter: ckError.userInfo[CKErrorRetryAfterKey] as? Double)
        default:
            return ckError.localizedDescription
        }
    }

    /// Race an async operation against a timeout. Returns
    /// `.success(value)` if the operation finished first, `.failure(error)`
    /// if the operation threw, `.failure(SyncTimeoutError.timedOut)` if
    /// the deadline passed first, and `.failure(CancellationError())` at once
    /// if the caller was cancelled. Used to cap the remote delete
    /// (`CloudDeletionCoordinator.performDeleteAllRemoteData`) so a wedged
    /// CloudKit call can't hold it; the full sync uses the no-progress
    /// `withProgressWatchdog` instead. `Deadline.race` returns without
    /// awaiting the loser, so a call that ignores cancellation cannot hold
    /// it past the deadline.
    func withTimeoutResult<T: Sendable>(
        seconds: TimeInterval,
        operation: @Sendable @escaping () async throws -> T
    ) async -> Result<T, Error> {
        do {
            return .success(try await Deadline.race(seconds: seconds, timeout: SyncTimeoutError.timedOut, operation: operation))
        } catch {
            return .failure(error)
        }
    }

    /// Race `operation` against a NO-PROGRESS watchdog. Fails ONLY if no progress
    /// has been reported via `noteSyncProgress()` for `stuckAfter` seconds — a
    /// genuinely wedged CloudKit call — never a slow-but-progressing sync. Unlike
    /// a fixed wall-clock deadline on the whole body, the
    /// watchdog resets every time a record is pushed / a page is pulled / a remote
    /// record is processed, so a sync that legitimately takes minutes on a slow
    /// network runs to completion.
    ///
    /// Not a task group: a group waits for every child before returning, so a
    /// wedged call that ignores cancellation would hold the sync even after the
    /// watchdog fired. The first result resumes the caller; the operation is
    /// then cancelled and left to finish on its own.
    func withProgressWatchdog<T: Sendable>(
        stuckAfter: TimeInterval,
        operation: @Sendable @escaping () async throws -> T
    ) async -> Result<T, Error> {
        lastSyncProgressAt = Date() // on the MainActor here
        let raced: Result<T, Error>? = await withCheckedContinuation { continuation in
            let gate = FirstResultGate(continuation)
            let work = Task { gate.resume(await Self.captured(operation)) }
            Task { [weak self] in
                await self?.awaitProgressStall(stuckAfter: stuckAfter, unlessResolved: gate)
                gate.resume(.failure(SyncTimeoutError.stalled))
                work.cancel()
            }
        }
        return raced ?? .failure(SyncTimeoutError.stalled)
    }

    /// Run the operation, folding a throw into the Result rather than
    /// propagating it out of the task group.
    private static func captured<T: Sendable>(
        _ operation: @Sendable @escaping () async throws -> T
    ) async -> Result<T, Error> {
        do { return try .success(await operation()) } catch { return .failure(error) }
    }

    /// Sleeps until `stuckAfter` past the last progress, and returns once
    /// progress has been silent that long, or once `gate` holds a result (the
    /// operation finished). Progress noted while asleep moves the deadline,
    /// and the next sleep runs to it.
    private func awaitProgressStall<T: Sendable>(stuckAfter: TimeInterval, unlessResolved gate: FirstResultGate<T>) async {
        while !Task.isCancelled, !gate.isResolved {
            guard let wait = Self.secondsUntilStall(now: Date(), lastProgress: lastSyncProgressAt, stuckAfter: stuckAfter) else { return }
            await sleepQuietly(UInt64(wait * 1_000_000_000), context: "awaitProgressStall")
        }
    }

    /// The seconds left before progress last noted at `lastProgress` has been
    /// silent for `stuckAfter`, or nil once it has.
    nonisolated static func secondsUntilStall(now: Date, lastProgress: Date, stuckAfter: TimeInterval) -> TimeInterval? {
        let left = stuckAfter - now.timeIntervalSince(lastProgress)
        return left > 0 ? left : nil
    }
}

extension CloudKitSyncManager {
    /// Run full sync only when enough time has passed since the last successful sync.
    /// Helps avoid expensive full-history pull churn on every app activation.
    func performFullSyncIfNeeded(minInterval: TimeInterval) async {
        guard settingsManager.settings.iCloudSyncEnabled else {
            debugLog("[CloudKit] performFullSyncIfNeeded skipped — iCloud Sync setting OFF")
            await scrubHealthReadingsWhileSyncOff()
            return
        }
        guard syncState != .syncing else {
            debugLog("[CloudKit] performFullSyncIfNeeded skipped — already syncing")
            return
        }
        if let last = lastSyncDate, Date().timeIntervalSince(last) < minInterval {
            debugLog("[CloudKit] performFullSyncIfNeeded skipped — last sync \(Int(Date().timeIntervalSince(last)))s ago < minInterval \(Int(minInterval))s")
            return
        }
        debugLog("[CloudKit] performFullSyncIfNeeded triggering full sync (lastSyncDate=\(lastSyncDate.map { "\(Int(Date().timeIntervalSince($0)))s ago" } ?? "never"))")
        await performFullSync()
    }
}

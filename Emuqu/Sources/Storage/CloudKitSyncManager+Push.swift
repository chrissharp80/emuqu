import CloudKit
import CryptoKit
import Foundation

// The batch push: which pending sessions go up this cycle, their retry backoff,
// and what a failed save or a failed preparation does. The record a session goes
// up as is built in +RecordPayload, a lost revision race is settled in
// +Conflicts, and the full sync that runs the push is in +FullSync.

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
        var heldBackInARow = 0
        for sessionId in batch {
            // Sync switched off mid-batch: nothing more goes up.
            if schemaUnavailable || Task.isCancelled || !isAccountConfirmed || !cloudUploadsAllowed {
                stopped = true
                break
            }
            defer { noteSyncProgress() }
            if await pushTurn(sessionId, heldBackInARow: &heldBackInARow) {
                stopped = true
                break
            }
        }
        await state.saveSyncStateAsync()
        await state.savePendingQueueAsync()
        return stopped
    }

    /// Records iCloud refuses in a row (`CloudErrorKind.heldBack`) before the
    /// push stops for this sync. No Apple figure: a refusal of several
    /// different records in a row points at the container (a record type
    /// missing from production) more than at each record, and the pull's
    /// query that follows settles which (`CloudSchemaFault.containerSchema`
    /// pauses sync until the next launch). The rest stay queued.
    static let heldBackInARowThatStopsThePush = 3

    /// One session's turn. True when the push must stop: `pushOne` says so,
    /// or the server refused `heldBackInARowThatStopsThePush` records in a
    /// row.
    private func pushTurn(_ sessionId: UUID, heldBackInARow: inout Int) async -> Bool {
        guard let prepared = await prepareUpload(sessionId) else { return false }
        if await pushOne(prepared, sessionId: sessionId) { return true }
        heldBackInARow = heldBackByServer[sessionId] == nil ? 0 : heldBackInARow + 1
        guard heldBackInARow >= Self.heldBackInARowThatStopsThePush else { return false }
        debugLog("[CloudKit] Push: iCloud refused \(heldBackInARow) records in a row — the rest wait for this sync's schema check", level: .warning)
        return true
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
    /// gone stops sync (`handleZoneGone`); anything else goes by its kind
    /// (`CloudErrorKind`): a retry, a stop on every upload, a session held
    /// back, or nothing. A refusal that was the schema's lack of an optional
    /// field never reaches here: `saveUpload` sent the record again without
    /// it. Returns true when the push cycle must stop.
    func handleSaveFailure(_ error: Error, sessionId: UUID) async -> Bool {
        // A save the stall watchdog abandoned fails into a sync that already
        // owns the state: nothing is marked, and the cycle ends.
        guard !Task.isCancelled else { return true }
        if let ckError = error as? CKError, Self.isZoneGone(ckError) {
            return await handleZoneGone(ckError, sessionId: sessionId)
        }
        debugLog("[CloudKit] Upload failed for \(sessionId.uuidString.prefix(8)): \(error.localizedDescription)")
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
    /// queued, and a later cycle tries again. While the uploaded set is
    /// unknown (`CloudKitSyncState.uploadedSetUnknown`) every such session
    /// may be in iCloud.
    private func keepOnDevice(_ sessionId: UUID) async {
        let mayBeInCloud = state.uploadedSetUnknown || state.uploadedSessionIds.contains(sessionId) || state.pendingUploadIds.contains(sessionId)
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
}

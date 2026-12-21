import CloudKit
import Foundation

/// Fetching remote session changes and merging them into the local archive.
///
/// The pull half of CloudKit sync. Pull runs as a distinct phase after push,
/// shares only the manager's stored state, and nothing in push reaches into it.
///
/// This file holds the pull itself, `pullRemoteChanges`: listing every record,
/// tallying what each did, re-queueing what iCloud lacks and the post-pull
/// backfills. One record's import is in `CloudPullCoordinator+RecordImport.swift`,
/// a deletion made on another device in `+IncomingDeletions`, and sessions this
/// device cannot open in `+UnopenableCopies`.
///
/// It is genuinely coupled to the manager: it reads `privateDB`, `zoneID`,
/// `state`, the archive and the schema circuit breaker, among others. That
/// is why this holds a reference rather than pretending to be independent;
/// what changes is that the coupling is one explicit `manager.` instead of
/// implicit reads that looked like the type's own state. Same reasoning as
/// `SessionRecoveryCoordinator`.
///
/// A strong reference: the manager builds a fresh coordinator for each use,
/// so it never outlives the call that made it.
@MainActor
struct CloudPullCoordinator {
    let manager: CloudKitSyncManager

    /// What one remote record did to the local archive.
    struct RecordOutcome {
        var new = 0
        var deleted = 0
        /// A session archived NEW by this record, or replaced by a newer copy
        /// that arrived without its HealthKit sleep snapshot — handed to the
        /// snapshot backfill, since the upload strips those snapshots.
        var backfillId: UUID?
        /// 1 when a newer iCloud copy replaced this device's copy.
        var refreshed = 0
        /// 1 when the record is sealed with a key this device does not hold yet.
        var awaitingKey = 0
        /// The record's session id when it was left unread without an error:
        /// sealed with a key this device does not hold yet, or saved by a
        /// newer app version (`importFailure`).
        var unreadId: UUID?
    }
}

// MARK: - Pull (Fetch Remote Changes)

extension CloudPullCoordinator {
    /// The tally one pull produced.
    struct PullCounts {
        var newSessions = 0
        var deleted = 0
        /// Sessions replaced by a newer copy from iCloud.
        var refreshed = 0
        /// Ids of sessions archived NEW, or replaced without their sleep
        /// snapshot, by this pull — handed to the HK sleep/vitals backfill below.
        var backfillIds: [UUID] = []
        /// Records sealed with a key this device does not hold yet.
        var awaitingKey = 0
        /// Sessions whose records were left unread without an error
        /// (`RecordOutcome.unreadId`).
        var unreadIds: Set<UUID> = []
    }

    /// List every record and process each, noting what the pull read
    /// (`notePullRead`); then
    /// re-queue what iCloud lacks, save the sync state and run the post-pull
    /// backfills. When the stall
    /// watchdog fired, or the iCloud account changed, partway, the pull stops
    /// there: a partial pull, which the next sync redoes for the right
    /// account. A zone found gone is `handleMissingZone`'s.
    func pullRemoteChanges() async {
        manager.lastPullErrorMessage = nil
        do {
            let results = try await fetchAllRemoteRecords()
            let counts = await processRemoteRecords(results)
            guard !Task.isCancelled, manager.isAccountConfirmed else { return }
            notePullRead(counts)
            manager.recordsAwaitingKeyCount = counts.awaitingKey
            reuploadSessionsMissingFromCloud(results)
            await manager.state.saveSyncStateAsync()
            manager.state.dropUnreadableSyncState()
            await manager.state.savePendingQueueAsync()
            if counts.newSessions > 0 || counts.refreshed > 0 { await runPostPullBackfills(counts) }
            if counts.newSessions > 0 || counts.deleted > 0 || counts.refreshed > 0 {
                manager.pullVersion += 1
            }
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            await handleMissingZone(error)
        } catch {
            handlePullFailure(error)
        }
    }

    /// A pull that ran to its end with no error has read iCloud, apart from
    /// the records it left unread without one (`PullCounts.unreadIds`:
    /// awaiting their key, or from a newer app version). Noted with those ids
    /// (`CloudKitSyncManager.notePullRead`): an unread record may be another
    /// device's restore of a session this device holds deleted, which the
    /// Trash expiry then leaves alone, and expires everything else.
    func notePullRead(_ counts: PullCounts) {
        guard manager.lastPullErrorMessage == nil else { return }
        manager.notePullRead(leavingUnread: counts.unreadIds)
    }

    /// Only the fields that decide what to do with a record. The backup file
    /// (`sessionData`) is fetched separately, for the ids this device lacks or
    /// holds an older copy of (`modifiedAt` says which): listed for every
    /// record, it downloaded every session's file on every sync only to drop
    /// nearly all of them.
    private static let listingKeys: [CKRecord.FieldKey] = [
        "isDeleted", "startDate", CloudKitSessionFreshness.modifiedAtField
    ]

    /// Query CloudKit for all sessions. Uses `startDate > 0` instead of
    /// TRUEPREDICATE because CloudKit custom zones require a queryable indexed
    /// field in the predicate, and paginates because CloudKit returns only
    /// ~200-400 per batch.
    private func fetchAllRemoteRecords() async throws -> [(CKRecord.ID, Result<CKRecord, Error>)] {
        let query = CKQuery(recordType: manager.recordType, predicate: NSPredicate(format: "startDate > %@", NSDate(timeIntervalSince1970: 0)))
        query.sortDescriptors = [NSSortDescriptor(key: "startDate", ascending: false)]
        var allResults: [(CKRecord.ID, Result<CKRecord, Error>)] = []
        var (pageResults, cursor) = try await manager.privateDB.records(
            matching: query, inZoneWith: manager.zoneID,
            desiredKeys: Self.listingKeys, resultsLimit: CKQueryOperation.maximumResults
        )
        allResults.append(contentsOf: pageResults)
        manager.noteSyncProgress() // pulled a page — sync is advancing
        while let nextCursor = cursor, !Task.isCancelled {
            let (moreResults, nextNext) = try await manager.privateDB.records(
                continuingMatchFrom: nextCursor, desiredKeys: Self.listingKeys, resultsLimit: CKQueryOperation.maximumResults
            )
            allResults.append(contentsOf: moreResults)
            cursor = nextNext
            manager.noteSyncProgress() // pulled another page — still advancing
        }
        return allResults
    }

    /// A session this device believes is in iCloud but the complete remote
    /// listing does not contain goes back in the upload queue: a record lost
    /// from the zone, which nothing else ever noticed, so the archive stayed
    /// out of iCloud while Settings said everything was synced. Only after a
    /// listing with no per-record errors — a partial answer would re-upload
    /// sessions that are there — and only for a session missing from this
    /// listing and the one before it (`missingFromLastListing`): a record
    /// saved seconds ago by the push can be absent from a listing whose query
    /// index has not caught up yet.
    ///
    /// Only while the signed-in account is the recorded one
    /// (`CloudAccountIdentity.isConfirmed`): another Apple ID's listing lacks
    /// every session, and re-queueing them would upload the archive into it.
    ///
    /// While the uploaded set is unknown (`CloudKitSyncState.uploadedSetUnknown`)
    /// the same whole listing rebuilds it instead, and the re-queue waits for
    /// the next pass. The rebuild takes every record id the listing returned,
    /// one it could not fetch included: the id alone says iCloud holds it.
    private func reuploadSessionsMissingFromCloud(_ results: [(CKRecord.ID, Result<CKRecord, Error>)]) {
        guard manager.isAccountConfirmed else { return }
        let remoteIds = Set(results.compactMap { UUID(uuidString: $0.0.recordName) })
        guard !manager.state.uploadedSetUnknown else { return rebuildUploadedSet(inCloud: remoteIds) }
        guard results.allSatisfy({ if case .success = $0.1 { true } else { false } }) else { return }
        let missing = manager.state.uploadedSessionIds.filter {
            !remoteIds.contains($0) && manager.archive.store.exists($0) && !manager.archive.store.wasIntentionallyDeleted($0)
        }
        let confirmed = missing.intersection(manager.missingFromLastListing)
        manager.missingFromLastListing = missing
        guard !confirmed.isEmpty else { return }
        for id in confirmed { manager.state.markRemoved(id) }
        debugLog("[CloudKit] Pull: \(confirmed.count) session(s) marked uploaded are not in iCloud — queued to upload again", level: .warning)
    }

    /// The uploaded set from a whole iCloud listing, after `sync_state.json`
    /// could not be read (`CloudKitSyncState.rebuildUploadedSet`).
    private func rebuildUploadedSet(inCloud remoteIds: Set<UUID>) {
        manager.state.rebuildUploadedSet(inCloud: remoteIds, archived: Set(manager.archive.store.entries.map(\.sessionId)))
        manager.missingFromLastListing = []
        debugLog("[CloudKit] Pull: uploaded set rebuilt from the iCloud listing (\(manager.state.uploadedSessionIds.count) sessions)", level: .warning)
    }

    /// `processRemoteRecord` is async (the heavy decode runs in a detached
    /// task), so every iteration suspends and the main actor can interleave UI
    /// work between records — no explicit Task.yield() needed. Records are
    /// still processed strictly in order, one at a time.
    ///
    /// A record the listing could not return is not imported this pass, and
    /// the sync ends as an error rather than "Up to date" (`noteListingFailure`).
    /// The sessions deleted forever (`ForgottenSessions`) are read once per
    /// pull, not once per record. An account change during the pull stops it
    /// at the next record: nothing from another Apple ID is imported.
    func processRemoteRecords(
        _ results: [(CKRecord.ID, Result<CKRecord, Error>)]
    ) async -> PullCounts {
        var counts = PullCounts()
        let forgotten = ForgottenSessions.ids
        for (_, result) in results {
            if Task.isCancelled || !manager.isAccountConfirmed { break }
            guard let record = listedRecord(result) else { continue }
            // Seen, so an edit made here afterwards is stamped after it.
            CloudKitSessionFreshness.noteSeen(CloudKitSessionFreshness.modifiedAt(of: record))
            let outcome = await processRemoteRecord(record, forgotten: forgotten)
            manager.noteSyncProgress() // processed a remote record — sync is advancing
            counts.newSessions += outcome.new
            counts.deleted += outcome.deleted
            counts.refreshed += outcome.refreshed
            counts.awaitingKey += outcome.awaitingKey
            if let id = outcome.unreadId { counts.unreadIds.insert(id) }
            if let id = outcome.backfillId { counts.backfillIds.append(id) }
        }
        return counts
    }

    /// The listed record, or nil when that entry of the listing failed
    /// (`noteListingFailure`).
    private func listedRecord(_ result: Result<CKRecord, Error>) -> CKRecord? {
        switch result {
        case let .success(record):
            return record
        case let .failure(error):
            noteListingFailure(error)
            return nil
        }
    }

    /// One record of the listing failed. Logged, and kept as the pull's error
    /// so the full sync does not report success over a session it did not
    /// import.
    private func noteListingFailure(_ error: Error) {
        debugLog("[CloudKit] Pull: a record in the listing failed: \(error.localizedDescription)", level: .warning)
        manager.lastPullErrorMessage = String(localized: "A session from iCloud couldn't be imported: \(error.localizedDescription)", bundle: LanguageManager.appBundle)
    }

    /// Pulled sessions were archived via `processRemoteRecord` without going
    /// through the deferred-migration backfills (recovery score, end date,
    /// metrics, re-linking). Run them now so the index is consistent with
    /// locally-recorded sessions. The migrations are idempotent and per-entry,
    /// so already-migrated entries are skipped.
    ///
    /// The sessions just archived had their
    /// HK-derived `sleepSnapshot` / `vitalsSnapshot` stripped on upload
    /// (Guideline 5.1.3), so they arrive blank. `autoRefreshTodaysSleepIfImproved`
    /// only re-fills TODAY on a live HK observer bump — it never runs on a pull
    /// and is gated to today, so every synced PAST session stays blank until
    /// manually opened. Hand the ids to RRCollector (it owns `healthKit` + the
    /// bounded backfill helper) via a decoupled notification; the backfill
    /// drips a few per cycle at low priority and respects `sleepUserAdjusted`.
    private func runPostPullBackfills(_ counts: PullCounts) async {
        // Hoisted so the detached closure captures the archive, not `self`.
        let archive = manager.archive
        await Task.detached(priority: .utility) {
            archive.migrations.runDeferredMigrations()
        }.value
        guard !counts.backfillIds.isEmpty else { return }
        NotificationCenter.default.post(
            name: .cloudKitSnapshotBackfillNeeded,
            object: nil,
            userInfo: ["sessionIds": counts.backfillIds]
        )
    }

    /// Zone gone server-side. `.zoneNotFound` after this device created the
    /// zone, or `.userDeletedZone`, means the app's iCloud data was deleted:
    /// by Delete All My Data on another device, or in the iCloud settings.
    /// Recreating the zone and queueing every session again undid that
    /// deletion, so `CloudAccountGuard.zoneWasDeleted` stops sync instead,
    /// after checking the account afresh (another Apple ID's empty container
    /// looks the same). Nothing is recreated or queued; when the account
    /// cannot be checked, the reason ends the sync as an error.
    private func handleMissingZone(_ error: CKError) async {
        debugLog("[CloudKit] Pull: zone gone (\(error.code.rawValue)) — iCloud data was deleted, or the account changed", level: .warning)
        if let message = await manager.accountGuard.zoneWasDeleted() {
            manager.lastPullErrorMessage = message
        }
    }

    /// Record the failure instead of only debug-logging it, so
    /// the sync body reports `.error` rather than a false "Up to date" (see
    /// `lastPullErrorMessage`).
    private func handlePullFailure(_ error: Error) {
        if CloudSchemaFault.of(error, during: .query) == .containerSchema {
            manager.flagSchemaUnavailable(reason: error.localizedDescription)
            return
        }
        manager.lastPullErrorMessage = manager.cloudKitErrorMessage(error)
        debugLog("[CloudKit] Pull failed: \(error.localizedDescription)")
    }
}

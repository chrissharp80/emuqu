// One full sync: whether to run it, the stuck-sync recovery, push then pull under
// the serializer and the body-level watchdog, and how it ends. The timeout and
// no-progress watchdogs every phase runs under are here too.

import CloudKit
import Combine
import CryptoKit
import Foundation
import os
import UIKit

@MainActor
extension CloudKitSyncManager {
    /// Perform a full sync: push pending uploads, then pull remote changes.
    /// Called on app launch and when returning to foreground.
    ///
    /// Runs inside a `LogCorrelation` scope so the push/pull/conflict lines it
    /// emits stay distinguishable from a recording's rather than mixed into
    /// one undifferentiated stream.
    ///
    /// Diagnostic logging on every entry, so a sync that silently stops
    /// shows which of the early-bail conditions is firing. Every call logs
    /// whether it proceeded or why it didn't.
    ///
    /// The sync toggle is read again, with `PurgeGate`, once the sync's turn
    /// in the serializer comes. A sync admitted before "Delete All My Data"
    /// turned sync off and queued behind its remote delete would otherwise
    /// recreate the deleted zone and push the archive back into it.
    func performFullSync() async {
        let correlation = LogCorrelation.begin("sync")
        defer { LogCorrelation.end(correlation) }
        if let reason = fullSyncSkipReason() {
            debugLog("[CloudKit] performFullSync skipped — \(reason)")
            return
        }
        fullSyncsAdmitted += 1
        defer { fullSyncsAdmitted -= 1 }
        debugLog("[CloudKit] performFullSync entering serializer (uploaded=\(state.uploadedSessionIds.count), pending=\(state.pendingUploadIds.count), archive=\(archive.store.entries.count))")
        await syncSerializer.run { [self] in
            guard settings.iCloudSyncEnabled, !PurgeGate.isPurging, archive.hasCompleteIndexes else {
                debugLog("[CloudKit] performFullSync skipped — sync turned off, Delete All My Data started, or the archive index became unreadable, while it waited")
                return
            }
            await performFullSyncBody()
        }
    }

    /// Why this call does not run a full sync, or nil to run it.
    func fullSyncSkipReason() -> String? {
        if schemaUnavailable { return "schema unavailable (this launch)" }
        if syncState == .syncing || fullSyncsAdmitted > 0, !recoverFromStuckSync() { return "already syncing" }
        guard settings.iCloudSyncEnabled else {
            syncState = .idle
            return "iCloud Sync setting is OFF"
        }
        // Sync reads "not in the index" as "not here" (`hasCompleteIndexes`).
        if !archive.hasCompleteIndexes { return "the archive index or deleted list could not be read yet" }
        return nil
    }

    /// Stuck-state recovery. If the sync in flight has shown no sign of life
    /// — neither its start nor a pushed record, pulled page or processed
    /// remote record (`lastSyncProgressAt`) — for `syncStuckThresholdSec`, it
    /// is hung (network wedge, CloudKit wedge, record save with no timeout).
    /// Force-reset and let the caller proceed. Without this, ONE hung sync
    /// would freeze sync forever, showing "Syncing…" with no progress. A slow sync that keeps
    /// progressing is not stuck, the rule the body's watchdog follows.
    /// Returns false when the in-flight sync is still to be believed (or none
    /// has started its body).
    private func recoverFromStuckSync() -> Bool {
        guard let startedAt = syncingStartedAt,
              Date().timeIntervalSince(max(startedAt, lastSyncProgressAt)) > syncStuckThresholdSec else { return false }
        debugLog("[CloudKit] performFullSync detected stuck syncing state (\(Int(Date().timeIntervalSince(startedAt)))s old, no progress for \(syncStuckThresholdSec)s) — force-reset", level: .warning)
        syncingStartedAt = nil
        syncState = .error(CloudSyncMessages.previousSyncTimedOut)
        return true
    }

    private func performFullSyncBody() async {
        syncState = .syncing
        syncingStartedAt = Date()
        let startedAt = Date()
        debugLog("[CloudKit] Full sync body started")
        let result = await runSyncPhases()
        switch result {
        case let .success(pushed):
            finishSuccessfulSync(pushed: pushed, startedAt: startedAt)
        case .failure(CloudAccountGuard.Halt.stopped):
            debugLog("[CloudKit] Full sync stopped — iCloud sync is off for this account, or the account is no longer the one sync is enabled for")
        case let .failure(error):
            let message = cloudKitErrorMessage(error)
            syncState = .error(message)
            debugLog("[CloudKit] Full sync failed: \(message)")
        }
        endSyncBody()
    }

    /// The body's last step. A run that ended with nothing to show (sync
    /// turned off while it ran, or stopped before a stop notice was set) must
    /// not stay "Syncing…": `fullSyncSkipReason` would turn every later sync
    /// away as already running, and with `syncingStartedAt` cleared nothing
    /// would reset it.
    private func endSyncBody() {
        if syncState == .syncing { syncState = .idle }
        syncingStartedAt = nil
    }

    /// Body-level watchdog. Wraps the whole sync so a wedge
    /// anywhere inside (push, pull, subscription, deletion reconcile) can't
    /// freeze the state machine forever.
    ///
    /// A FIXED wall-clock deadline would fail a slow-but-progressing sync
    /// even while records are still moving. So it is a NO-PROGRESS watchdog:
    /// it fails ONLY if the sync stops advancing for syncStuckThresholdSec, so
    /// a slow sync runs to completion and only a genuine wedge is caught. The
    /// push/pull loops call `noteSyncProgress()` as they advance. When the
    /// watchdog fires it cancels this work, and the phases and their loops stop
    /// at the next record or page, and a save that returns after the watchdog
    /// fired marks nothing, so the stalled sync does not run on alongside the
    /// next one once its wedged call returns.
    ///
    /// The signed-in account is confirmed first
    /// (`CloudAccountGuard.requireConfirmedAccount`): no zone is created and
    /// nothing is re-queued (`healthScrub.dripReupload`), pushed, deleted or
    /// pulled for an account this device's bookkeeping does not belong to.
    /// It is confirmed again before the deletions and before the pull: a sync
    /// stopped partway (the zone found gone, another account found by an
    /// upload or the settings push meanwhile), or an account change, ends
    /// there instead of listing an account that is no longer confirmed.
    /// The body is entered only while the schema is not paused
    /// (`fullSyncSkipReason`), so the scrub's re-marking needs no check of it.
    private func runSyncPhases() async -> Result<Int, Error> {
        await withProgressWatchdog(stuckAfter: syncStuckThresholdSec) {
            try await self.accountGuard.requireConfirmedAccount()
            await self.healthScrub.dripReupload()
            try await self.ensureZoneExists()
            let beforeUploaded = await MainActor.run { self.state.uploadedSessionIds.count }
            await self.pushPendingSessions()
            try Task.checkCancellation()
            try await self.requireSyncStillOn()
            try await self.accountGuard.requireConfirmedAccount()
            await self.deletion.reconcileLocalDeletions()
            try Task.checkCancellation()
            try await self.requireSyncStillOn()
            try await self.accountGuard.requireConfirmedAccount()
            await self.pull.pullRemoteChanges()
            try self.requirePhaseNotCutShort()
            let afterUploaded = await MainActor.run { self.state.uploadedSessionIds.count }
            return afterUploaded - beforeUploaded
        }
    }

    /// A pull the watchdog or an account change cut short returns without an
    /// error; the sync it ends is not complete, and stamps nothing.
    nonisolated private func requirePhaseNotCutShort() throws {
        try Task.checkCancellation()
        guard isAccountConfirmed else { throw CloudAccountGuard.Halt.stopped }
    }

    /// Ends a sync the user switched off while it ran, before its next
    /// phase: "When OFF: nothing new goes up or comes down" holds for the
    /// sync already under way, not only the next one. It ends as a stop
    /// (`Halt.stopped`), not a failure, so no error banner follows the user
    /// switching sync off.
    private func requireSyncStillOn() async throws {
        guard await MainActor.run(body: { self.cloudUploadsAllowed }) else {
            debugLog("[CloudKit] iCloud sync was switched off during a sync — stopping it", level: .info)
            throw CloudAccountGuard.Halt.stopped
        }
    }

    /// Preserve the schema-unavailable error message instead of resetting to
    /// `.idle`. The body completes "successfully" when every step
    /// short-circuits on `schemaUnavailable`, but the user still needs to see
    /// why sync isn't happening — `syncState` already carries the schema error
    /// from `flagSchemaUnavailable`, so leave it and don't advance
    /// `lastSyncDate`.
    ///
    /// Only stamp `lastSyncDate` when records could actually
    /// move. Stamping it while `schemaUnavailable` (or after a swallowed pull
    /// failure) would make Settings show "Last Sync: just now" / "Up to date"
    /// on a device where zero records had synced, hiding that sync is broken,
    /// and the `performFullSyncIfNeeded` interval gate would then suppress
    /// retries as if the sync had worked. A push that could not
    /// prepare sessions for a reason the user can act on
    /// (`lastPushErrorMessage`) ends the same way, as does one whose deletions
    /// could not all be written to iCloud (`lastDeletionErrorMessage`). A sync that stopped itself
    /// partway (deleted iCloud data, another account) turned iCloud Sync off
    /// and left its own message; that is kept. One the user turned off while
    /// it ran stamps nothing either; `performFullSyncBody` then leaves
    /// `.syncing`. Nor does one whose bookkeeping could not be written
    /// (`CloudKitSyncState.hasUnsavedBookkeeping`): a relaunch would load the
    /// older files, so the sync is shown as failed and the next one is not
    /// held back by the interval. Nor does one that leaves sessions waiting
    /// to go up (`uploadsWaitingCount`) or ran over an index that did not
    /// load: it is not complete, Settings shows what still waits
    /// (`isUpToDate`), and the next activation syncs again.
    private func finishSuccessfulSync(pushed: Int, startedAt: Date) {
        // Turned off during this run, by `CloudAccountGuard.stopSync` (its
        // message stays) or by the user: nothing is stamped.
        // Nor does a run the account changed under after its last phase:
        // what it covered was the other account's.
        guard settings.iCloudSyncEnabled, isAccountConfirmed else { return }
        if !schemaUnavailable {
            apply(Self.completion(
                syncError: lastPullErrorMessage ?? lastPushErrorMessage ?? lastDeletionErrorMessage,
                bookkeepingUnsaved: state.hasUnsavedBookkeeping || state.uploadedSetUnknown,
                indexComplete: archive.hasCompleteIndex,
                waitingUploads: uploadsWaitingCount + heldBackCount,
                awaitingKey: recordsAwaitingKeyCount
            ))
        }
        let elapsed = Date().timeIntervalSince(startedAt)
        debugLog("[CloudKit] Full sync done — pushed=\(pushed), totalUploaded=\(state.uploadedSessionIds.count), elapsed=\(String(format: "%.1f", elapsed))s, schemaUnavailable=\(schemaUnavailable), pullError=\(lastPullErrorMessage ?? "none")")
    }

    /// How a full sync that ran every phase ended.
    enum SyncCompletion: Equatable {
        /// Everything it covers is done: `lastSyncDate` is stamped.
        case upToDate
        /// A phase failed in a way the user is shown.
        case failed(String)
        /// It ran, but sessions still wait to go up, or the archive's index
        /// did not load: nothing is stamped.
        case incomplete
        /// Everything else is done, but records in iCloud wait for a key this
        /// device does not hold: the sync is stamped, so the next one keeps
        /// its interval, and Settings says what waits (`isUpToDate`).
        case waitingForKeys(Int)
    }

    /// The one rule for how a full sync ends: up to date only when no phase
    /// failed, its bookkeeping was saved, the index it pushed from was
    /// complete, no session waits to go up and no pulled record waits for
    /// its key.
    static func completion(
        syncError: String?, bookkeepingUnsaved: Bool, indexComplete: Bool, waitingUploads: Int, awaitingKey: Int
    ) -> SyncCompletion {
        if let syncError { return .failed(syncError) }
        if bookkeepingUnsaved { return .failed(CloudSyncMessages.progressNotSaved) }
        if awaitingKey > 0, indexComplete, waitingUploads == 0 { return .waitingForKeys(awaitingKey) }
        return indexComplete && waitingUploads == 0 ? .upToDate : .incomplete
    }

    private func apply(_ completion: SyncCompletion) {
        switch completion {
        case .upToDate:
            lastSyncDate = Date()
            syncState = .idle
        case let .waitingForKeys(count):
            debugLog("[CloudKit] Full sync done with \(count) iCloud record(s) waiting for their key on this device", level: .warning)
            lastSyncDate = Date()
            syncState = .idle
        case let .failed(message):
            debugLog("[CloudKit] Full sync ran but did not complete, not stamped: \(message)", level: .warning)
            syncState = .error(message)
        case .incomplete:
            debugLog("[CloudKit] Full sync ran with \(uploadsWaitingCount) session(s) still waiting to upload (index complete: \(archive.hasCompleteIndex)), not stamped", level: .warning)
            syncState = .idle
        }
    }
}

extension CloudKitSyncManager {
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

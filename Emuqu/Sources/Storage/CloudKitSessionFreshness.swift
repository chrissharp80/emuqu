import CloudKit
import Foundation
import os

/// Last-writer-wins for a session that more than one device holds.
///
/// An edit uploaded from one device (a feeling, tags or notes, a trim, a
/// picked window) has to reach a device that already holds that session. A sleep
/// edit does not travel: sleep comes from HealthKit and stays on each device
/// (`CloudSessionPayload`).
/// Each edit stamps `HRVSession.modifiedAt`; the stamp travels inside the
/// encrypted payload and, so a pull can compare without downloading every
/// backup file, as one plain date field on the record. A date is not health
/// information — `check_no_health_data_in_cloudkit.sh` keeps it that way.
///
/// The rule is the same in both directions. A pull replaces the local copy
/// only when the iCloud copy is strictly newer; an upload that meets a newer
/// iCloud copy does not overwrite it, and the pull imports it instead. An
/// unsynced local edit carries its own stamp, so it is kept exactly when it is
/// newer than what iCloud holds. A copy with no stamp was never edited since
/// stamping began and counts as older than any stamped one: a routine
/// re-upload (the sanitising drip, a migration) must not undo a real edit.
///
/// Two copies stamped in the same second are told apart by the server
/// record's version (`CKRecord.recordChangeTag`), which this device remembers
/// for each session it saved or imported (`CloudKitSyncState.recordVersions`).
/// When the server holds a version this device's copy does not match, the
/// server's copy wins the tie in both directions: the upload yields and the
/// pull imports, so every device ends on the server's copy. Without that, two
/// devices editing one session within a second each kept their own copy for
/// good. A session with no remembered version (one synced before versions
/// were kept) keeps the local copy on a tie, as before, rather than
/// downloading the whole archive once. A record rewritten without a new stamp
/// (the health scrub, a routine re-upload) is a new version, so each other
/// device downloads it once.
///
/// Stamps come from each device's own clock, and clocks differ. So a stamp is
/// never earlier than one second after the latest stamp this device has seen
/// on an iCloud copy (`stamp`, `noteSeen`): an edit made after seeing another
/// device's edit wins over it, whichever clock runs behind. Edits made without
/// either device seeing the other's are ordered by their clocks.
///
/// The stamp picks whose edits win, never whose beats: the beats of either
/// copy are kept by what each holds (`FullerCopy`). A newer copy replacing
/// this one keeps the beats only this one holds (`keepingBeatsOnlyHere`), and
/// an older copy in a version this device has not seen (`isUnseen`) is read
/// for the beats only it holds before this device's copy goes over it.
enum CloudKitSessionFreshness {
    /// The plain CKRecord field carrying `HRVSession.modifiedAt`.
    static let modifiedAtField = "modifiedAt"

    enum Decision: Equatable {
        case importRemote
        case keepLocal
    }

    /// Whether the iCloud copy should replace this device's copy.
    ///
    /// Compared in whole seconds — the precision every copy of the stamp keeps
    /// (the payload's ISO-8601 dates drop the fraction) — so a device never
    /// sees its own upload as newer than itself.
    ///
    /// `onTie` decides two stamps in the same second (`onTie(serverVersion:heldVersion:)`).
    static func decide(localModifiedAt: Date?, remoteModifiedAt: Date?, onTie: Decision = .keepLocal) -> Decision {
        guard let remote = remoteModifiedAt.map(wholeSeconds) else { return .keepLocal }
        guard let local = localModifiedAt.map(wholeSeconds) else { return .importRemote }
        if remote == local { return onTie }
        return remote > local ? .importRemote : .keepLocal
    }

    /// Whether this device's copy carries an edit stamped after the iCloud
    /// copy's: a change that has not gone up. Unknown when either copy has
    /// no stamp (never edited, or uploaded while the schema refused the
    /// field), which is not counted as one.
    static func holdsUnsentEdit(localModifiedAt: Date?, remoteModifiedAt: Date?) -> Bool {
        guard let local = localModifiedAt, let remote = remoteModifiedAt else { return false }
        return wholeSeconds(local) > wholeSeconds(remote)
    }

    /// The same-second rule: the server's copy wins when it is a version other
    /// than the one this device's copy matches. Equal versions are the same
    /// copy; with no version remembered (or none on the record) the local copy
    /// is kept, as it was before versions were kept.
    static func onTie(serverVersion: String?, heldVersion: String?) -> Decision {
        guard let serverVersion, let heldVersion, serverVersion != heldVersion else { return .keepLocal }
        return .importRemote
    }

    /// Whether the server holds a version of the record this device has not
    /// seen. The edit stamp says which copy the user changed last, not which
    /// holds the night: an unseen version can carry beats this copy lacks (a
    /// fold, the recording device's full night over a fragment recovered
    /// here). So this device's copy does not go over it until the pull has
    /// read it and kept its beats (`CloudPullCoordinator.keepRemoteBeats`),
    /// which marks the version seen.
    static func isUnseen(serverVersion: String?, heldVersion: String?) -> Bool {
        guard let serverVersion else { return false }
        return serverVersion != heldVersion
    }

    /// Whether the pull downloads an older-stamped iCloud copy to keep the
    /// beats only it holds: a version this device has not seen, of a record
    /// it has read before or is uploading over (`pendingUpload`). A record
    /// it never read and is not uploading over is left alone, so the first
    /// pull after versions were kept does not download the whole archive.
    static func readsOlderCopy(serverVersion: String?, heldVersion: String?, pendingUpload: Bool) -> Bool {
        guard isUnseen(serverVersion: serverVersion, heldVersion: heldVersion) else { return false }
        return heldVersion != nil || pendingUpload
    }

    /// The stamp for an edit made now, already at the precision it is
    /// compared in: the clock's second, or one second after `seen` (the
    /// latest stamp this device has seen on an iCloud copy, `noteSeen`) when
    /// that is later, so the edit counts as made after everything this device
    /// had seen.
    static func stamp(at now: Date = Date(), after seen: Date? = CloudKitSessionFreshness.latestSeenStamp) -> Date {
        let clock = wholeSeconds(now)
        guard let seen else { return Date(timeIntervalSince1970: clock) }
        return Date(timeIntervalSince1970: max(clock, wholeSeconds(seen) + 1))
    }

    /// The latest edit stamp this device has seen on an iCloud copy of any
    /// session, kept across launches; nil before the first.
    static var latestSeenStamp: Date? {
        UserDefaults.standard.object(forKey: latestSeenKey) as? Date
    }

    private static let latestSeenKey = "cloudkit.latestSeenEditStamp"
    private static let seenLock = OSAllocatedUnfairLock()

    /// An iCloud copy carries `stamp`: kept as the latest seen when it is
    /// later than the one kept, so this device's next edit stamps after it.
    static func noteSeen(_ stamp: Date?) {
        guard let stamp else { return }
        seenLock.withLock { _ in
            if let kept = latestSeenStamp, kept >= stamp { return }
            UserDefaults.standard.set(stamp, forKey: latestSeenKey)
        }
    }

    private static func wholeSeconds(_ date: Date) -> TimeInterval {
        date.timeIntervalSince1970.rounded(.down)
    }

    static func modifiedAt(of record: CKRecord) -> Date? {
        record[modifiedAtField] as? Date
    }

    // MARK: - Upload

    /// Set once per launch when the production schema rejects the field (it is
    /// added in Development and must be deployed). Uploads then go without it:
    /// edits stop propagating, but backups keep working instead of every
    /// stamped session failing on every sync.
    private static let fieldRejected = OSAllocatedUnfairLock(initialState: false)

    /// Write the session's edit time onto its record.
    static func stampRecord(_ record: CKRecord, from session: HRVSession) {
        guard let modifiedAt = session.modifiedAt, !fieldRejected.withLock({ $0 }) else { return }
        record[modifiedAtField] = modifiedAt as CKRecordValue
    }

    /// Stamp an edit that reaches the archive without `requestingReupload`
    /// (a restore from the Trash) but is then force-uploaded, so a device
    /// holding the older copy takes it. A rescore or a repair is not stamped
    /// (`CloudKitSyncManager.forceReuploadSession`). Off the main actor: the write
    /// re-encodes the whole session.
    static func stampEdit(of sessionId: UUID, in archive: SessionArchive) async {
        await Task.detached(priority: .utility) {
            Self.stampEditNow(of: sessionId, in: archive)
        }.value
    }

    private static func stampEditNow(of sessionId: UUID, in archive: SessionArchive) {
        do {
            try archive.update(sessionId, requestingReupload: false) { $0.modifiedAt = Self.stamp() }
        } catch {
            debugLog("[CloudKit] Could not stamp the edit time on \(sessionId.uuidString.prefix(8)): \(error.localizedDescription) — other devices keep their copy", level: .warning)
        }
    }

    /// Notice a save the production schema refused because of this field, so
    /// the next attempt leaves it out. With `sessionId`, the failed upload is
    /// logged too.
    static func noteSaveFailure(_ error: Error, uploading sessionId: UUID? = nil) {
        let text = (error as NSError).localizedDescription
        if let sessionId {
            debugLog("[CloudKit] Upload failed for \(sessionId.uuidString.prefix(8)): \(text)")
        }
        TrashRestoreCoordinator.noteRejection(ofFieldIn: text, isSchemaRejection: isSchemaRejection(error))
        guard text.contains(modifiedAtField), text.contains("production schema") || isSchemaRejection(error) else { return }
        fieldRejected.withLock { $0 = true }
        debugLog("[CloudKit] Session record field \(modifiedAtField) is not in the production schema — uploading without it; edits will not propagate until it is deployed", level: .error)
    }

    /// The error codes CloudKit gives a save the schema refuses. With the
    /// field's name in the message (an identifier, the same in every
    /// language), they identify the rejection without relying on the
    /// English wording "production schema".
    private static func isSchemaRejection(_ error: Error) -> Bool {
        guard let ckError = error as? CKError else { return false }
        return ckError.code == .serverRejectedRequest || ckError.code == .invalidArguments
    }

    /// Copy this device's record onto the server's, keeping the server's change
    /// tag — unless the server's copy was edited more recently, or in the same
    /// second as a version this device does not hold (`onTie`). Returns false
    /// then: the record is left alone, the session counts as uploaded (there
    /// is nothing newer to send), and the pull imports the server's copy.
    ///
    /// `restoring` (the session was restored from the Trash on this device)
    /// overrides a server tombstone whatever its stamp: a restore does not
    /// stamp an edit, and yielding to the tombstone would leave it in iCloud
    /// with nothing for the pull to import. A server record already carrying
    /// the restore marker keeps it and the restore's time
    /// (`TrashRestoreCoordinator.carryRestore`), since every upload writes
    /// `isDeleted = 0` and no time: losing the marker would let a device that
    /// deleted the session earlier delete it again, and a time moved to this
    /// upload would let a restore undo a deletion made after it.
    /// Other server fields this build does not write (older builds wrote
    /// plaintext health values) are cleared, so the record holds only what
    /// `local` holds.
    static func overwrite(
        _ server: CKRecord, with local: CKRecord, restoring: Bool = false, yieldingIn state: inout CloudKitSyncState
    ) -> Bool {
        let serverDeleted = server["isDeleted"] as? Int64
        let serverRestoredAt = TrashRestoreCoordinator.restoredAt(of: server)
        let sessionId = UUID(uuidString: server.recordID.recordName)
        let tie = onTie(serverVersion: server.recordChangeTag, heldVersion: sessionId.flatMap { state.recordVersions[$0] })
        let decision = decide(localModifiedAt: modifiedAt(of: local), remoteModifiedAt: modifiedAt(of: server), onTie: tie)
        guard decision == .keepLocal || (restoring && serverDeleted == 1) else {
            if let sessionId { state.markUploaded(sessionId) }
            debugLog("[CloudKit] \(server.recordID.recordName.prefix(8)) was edited more recently (or in the same second) on another device — not overwritten; the pull imports it")
            return false
        }
        guard restoring || !waitsForUnseenVersion(server, held: sessionId.flatMap { state.recordVersions[$0] }) else { return false }
        copyFields(of: local, onto: server)
        TrashRestoreCoordinator.carryRestore(
            onto: server, serverDeleted: serverDeleted, restoredAt: serverRestoredAt, modifiedAt: server.modificationDate
        )
        return true
    }

    /// Puts every field of `local` on `server`, and clears the server's
    /// fields `local` does not carry.
    private static func copyFields(of local: CKRecord, onto server: CKRecord) {
        for key in server.allKeys() where local[key] == nil {
            server[key] = nil
        }
        for key in local.allKeys() {
            server[key] = local[key]
        }
    }

    /// An older-stamped server copy in a version this device has not seen
    /// (`isUnseen`) is not overwritten yet: the session stays queued, and the
    /// pull keeps the beats only that copy holds before the next upload.
    private static func waitsForUnseenVersion(_ server: CKRecord, held: String?) -> Bool {
        guard isUnseen(serverVersion: server.recordChangeTag, heldVersion: held) else { return false }
        debugLog("[CloudKit] \(server.recordID.recordName.prefix(8)) is a version this device has not read; the upload waits for the pull to keep its beats")
        return true
    }

    // MARK: - Pull

    /// The newer iCloud copy, keeping what never travels with it.
    ///
    /// The upload leaves out every HealthKit reading (`CloudSessionPayload`)
    /// and the auto-window comparison; this device's copies of them are kept.
    /// Sleep is kept whole — boundaries, segments, the adjusted flag and the
    /// snapshot — when the iCloud copy carries no sleep window. A record
    /// written before sleep was stripped does carry one: its window wins, and
    /// the local snapshot is kept only while the window is the one it was
    /// derived for; otherwise the pulled-session backfill re-derives it. Not
    /// over a sleep the user adjusted here, unless the user adjusted it there
    /// too (`takesRemoteSleep`). A HealthKit export recorded here is kept, so
    /// the workout is not written to Health twice.
    static func replacing(_ local: HRVSession, with remote: HRVSession) -> HRVSession {
        var merged = remote
        CloudSessionPayload.restoringLocalOnlyFields(into: &merged, from: local)
        if !takesRemoteSleep(local: local, remote: remote) {
            keepSleep(of: local, in: &merged)
        } else if sameSleepWindow(local, remote) {
            merged.sleepSnapshot = remote.sleepSnapshot ?? local.sleepSnapshot
        }
        if remote.windowUserAdjusted == true, remote.autoWindowResult == nil {
            merged.autoWindowResult = local.autoWindowResult
            merged.autoWindowScore = local.autoWindowScore
        }
        if remote.healthKitExportedAt == nil {
            merged.healthKitExportedAt = local.healthKitExportedAt
            merged.healthKitExportFailureCount = local.healthKitExportFailureCount
        }
        return merged
    }

    /// Replaces the archived copy with `remote` only if `remote` still wins
    /// when the write happens (`onTie` as the pull decided it). The check and
    /// the write run inside one `SessionArchive.update`, under the archive's
    /// lock, so an edit saved while the iCloud copy was downloading is seen
    /// and kept. Nil when the local copy now wins; the archive is then
    /// rewritten unchanged.
    ///
    /// Beats only this copy holds survive the replacement
    /// (`keepingBeatsOnlyHere`): the result then carries a new stamp, is
    /// uploaded again, and `keptLocalBeats` is true.
    static func replaceIfStillNewer(
        _ sessionId: UUID, with remote: HRVSession, onTie: Decision = .keepLocal, in archive: SessionArchive
    ) throws -> (session: HRVSession, keptLocalBeats: Bool)? {
        var replacement: (session: HRVSession, keptLocalBeats: Bool)?
        var scoreBeforeEdit: Double?
        try archive.update(sessionId, requestingReupload: false) { session in
            let decision = decide(localModifiedAt: session.modifiedAt, remoteModifiedAt: remote.modifiedAt, onTie: onTie)
            guard decision == .importRemote else { return }
            scoreBeforeEdit = session.recoveryScore
            var merged = replacing(session, with: remote)
            let kept = keepingBeatsOnlyHere(session, in: &merged)
            if kept {
                merged.modifiedAt = stamp()
                archive.noteReuploadIntent([sessionId])
            }
            session = merged
            replacement = (merged, kept)
        }
        if let replacement, replacement.keptLocalBeats {
            archive.postReuploadRequest(for: sessionId)
            NightBeatsEdit.requestReanalysis(of: replacement.session, detail: "beats only this device held were kept", scoreBeforeEdit: scoreBeforeEdit)
        }
        return replacement
    }

    /// The beats of `local` that `merged` (the newer copy from iCloud) lacks,
    /// put back into it. A same-night fold made here adds a second segment's
    /// beats to the session; another device that edits the session (a tag, a
    /// feeling) before it pulls the fold uploads a copy without them, and
    /// last-writer-wins alone would drop those beats on every device. The
    /// other device's edit is kept: the user's content (tags, notes, the
    /// morning feeling, the perceived readiness) and imported metrics stay as
    /// that copy has them, so a tag removed there is not added back, and a
    /// window picked there keeps its analysis and score
    /// (`SessionMerger.shouldAdoptImportedAnalysis`). True when beats were put back.
    ///
    /// Only when the other copy keeps every segment this one links: an
    /// unlink there (`ReanalysisService` unlinking a segment) removed that
    /// segment's beats on purpose and drops it from `linkedSessionIds`, while
    /// a fold never touches them.
    static func keepingBeatsOnlyHere(_ local: HRVSession, in merged: inout HRVSession) -> Bool {
        guard !FullerCopy.covers(merged.rrSeries?.points.count ?? 0, local.rrSeries?.points.count ?? 0),
              Set(local.linkedSessionIds ?? []).isSubset(of: Set(merged.linkedSessionIds ?? []))
        else { return false }
        let edits = merged
        guard SessionMerger.mergeSessionData(from: local, into: &merged) else { return false }
        keepUserContent(of: edits, in: &merged)
        debugLog("[CloudKit] Pull: kept the beats only one copy held", level: .info)
        return true
    }

    /// The beats only `remote`, an older-stamped iCloud copy in a version
    /// this device had not seen, holds, put into the archived copy, which
    /// keeps its own edits (`keepingBeatsOnlyHere` the other way round).
    /// Read and written under the archive's lock; the result is stamped and
    /// queued to upload again. True when beats were put in.
    static func keepBeatsOnlyThere(_ remote: HRVSession, in sessionId: UUID, archive: SessionArchive) throws -> Bool {
        var kept = false
        var scoreBeforeEdit: Double?
        try archive.update(sessionId, requestingReupload: false) { session in
            scoreBeforeEdit = session.recoveryScore
            var merged = session
            guard keepingBeatsOnlyHere(remote, in: &merged) else { return }
            merged.modifiedAt = stamp()
            archive.noteReuploadIntent([sessionId])
            session = merged
            kept = true
        }
        if kept {
            archive.postReuploadRequest(for: sessionId)
            NightBeatsEdit.requestReanalysis(of: remote, detail: "beats only the iCloud copy held were put in", scoreBeforeEdit: scoreBeforeEdit)
        }
        return kept
    }

    /// The user's content and imported metrics as `edited` has them.
    private static func keepUserContent(of edited: HRVSession, in merged: inout HRVSession) {
        merged.tags = edited.tags
        merged.notes = edited.notes
        merged.morningFeeling = edited.morningFeeling
        merged.morningFeelingTags = edited.morningFeelingTags
        merged.perceivedReadiness = edited.perceivedReadiness
        merged.importedMetrics = edited.importedMetrics
    }

    /// Whether the iCloud copy's sleep replaces this device's: only a copy
    /// that carries a sleep window, and never one the user did not adjust
    /// over a sleep the user adjusted here.
    static func takesRemoteSleep(local: HRVSession, remote: HRVSession) -> Bool {
        guard remote.sleepStartMs != nil || remote.sleepEndMs != nil || remote.sleepSegments != nil else { return false }
        return local.sleepUserAdjusted != true || remote.sleepUserAdjusted == true
    }

    private static func keepSleep(of local: HRVSession, in merged: inout HRVSession) {
        merged.sleepStartMs = local.sleepStartMs
        merged.sleepEndMs = local.sleepEndMs
        merged.sleepSegments = local.sleepSegments
        merged.sleepUserAdjusted = local.sleepUserAdjusted
        let adjustedHere = local.sleepUserAdjusted == true ? local.sleepSnapshot : nil
        merged.sleepSnapshot = adjustedHere ?? merged.sleepSnapshot ?? local.sleepSnapshot
    }

    private static func sameSleepWindow(_ lhs: HRVSession, _ rhs: HRVSession) -> Bool {
        lhs.sleepStartMs == rhs.sleepStartMs
            && lhs.sleepEndMs == rhs.sleepEndMs
            && lhs.sleepSegments == rhs.sleepSegments
            && lhs.sleepUserAdjusted == rhs.sleepUserAdjusted
    }
}

extension CloudPullCoordinator {
    /// A session this device already holds: replaced by the iCloud copy only
    /// when that copy was edited more recently, or in the same second as a
    /// version this device does not hold (`CloudKitSessionFreshness.onTie`).
    /// The decision reads the record's date field and change tag and the
    /// index, so an unchanged session costs no download.
    func refreshIfRemoteIsNewer(_ record: CKRecord, sessionId: UUID) async -> RecordOutcome {
        if manager.state.quarantinedSessionIds.contains(sessionId) {
            guard case let .handled(outcome) = await restoreUnopenableCopy(record, sessionId: sessionId) else {
                manager.state.clearQuarantine(sessionId)
                await manager.state.saveQuarantineQueueAsync()
                return await refreshIfRemoteIsNewer(record, sessionId: sessionId)
            }
            return outcome
        }
        let remoteModifiedAt = CloudKitSessionFreshness.modifiedAt(of: record)
        let localModifiedAt = manager.archive.entryById(sessionId)?.modifiedAt
        let tie = CloudKitSessionFreshness.onTie(
            serverVersion: record.recordChangeTag, heldVersion: manager.state.recordVersions[sessionId]
        )
        let decision = CloudKitSessionFreshness.decide(localModifiedAt: localModifiedAt, remoteModifiedAt: remoteModifiedAt, onTie: tie)
        guard manager.archive.store.exists(sessionId), decision == .importRemote || readsUnseenVersion(record, sessionId: sessionId),
              let fetched = await assetFile(for: record) else { return RecordOutcome() }
        guard decision == .importRemote else { return await keepRemoteBeats(from: fetched, sessionId: sessionId) }
        return await replaceLocalCopy(from: fetched.url, sessionId: sessionId, remote: remoteCopy(of: fetched.record, sessionId: sessionId))
    }

    /// An older-stamped iCloud copy is still read when it may hold beats this
    /// copy lacks (`CloudKitSessionFreshness.readsOlderCopy`).
    private func readsUnseenVersion(_ record: CKRecord, sessionId: UUID) -> Bool {
        CloudKitSessionFreshness.readsOlderCopy(
            serverVersion: record.recordChangeTag, heldVersion: manager.state.recordVersions[sessionId],
            pendingUpload: manager.state.pendingUploadIds.contains(sessionId)
        )
    }

    /// Keeps this device's copy and its edits, with the beats only the
    /// downloaded iCloud copy held put in (`keepBeatsOnlyThere`). Its version
    /// then counts as seen, so a waiting upload goes over it. When the stall
    /// watchdog fired, or the account changed, while it downloaded, nothing
    /// is changed or marked.
    private func keepRemoteBeats(from fetched: (url: URL, record: CKRecord), sessionId: UUID) async -> RecordOutcome {
        do {
            let remote = try await Task.detached(priority: .utility) { [archiveKey = manager.archive.encryption, url = fetched.url] in try Self.decodeSessionAsset(at: url, archiveKey: archiveKey) }.value
            guard !Task.isCancelled, manager.isAccountConfirmed else { return RecordOutcome() }
            let kept = try CloudKitSessionFreshness.keepBeatsOnlyThere(remote, in: sessionId, archive: manager.archive)
            manager.state.noteRecordVersion(fetched.record.recordChangeTag, of: sessionId)
            return RecordOutcome(refreshed: kept ? 1 : 0)
        } catch SessionArchive.ArchiveError.fileNotFound {
            return RecordOutcome()
        } catch {
            return importFailure(error, sessionIdString: sessionId.uuidString)
        }
    }

    /// The date and change tag of the revision that was downloaded, which
    /// may be newer than the listed one the decision read.
    func remoteCopy(of fetched: CKRecord, sessionId: UUID) -> RemoteCopy {
        let tie = CloudKitSessionFreshness.onTie(
            serverVersion: fetched.recordChangeTag, heldVersion: manager.state.recordVersions[sessionId]
        )
        return RemoteCopy(modifiedAt: CloudKitSessionFreshness.modifiedAt(of: fetched), version: fetched.recordChangeTag, onTie: tie)
    }

    /// What `replaceLocalCopy` needs from the pulled record besides its file.
    struct RemoteCopy {
        let modifiedAt: Date?
        let version: String?
        let onTie: CloudKitSessionFreshness.Decision
    }

    /// Written without a re-upload request and marked uploaded: the copy came
    /// from iCloud, and sending it back would start a loop. A pending local
    /// upload is dropped with it — it was older.
    ///
    /// The newer-copy decision was made before the download. An edit saved
    /// here while it ran is newer than the iCloud copy, so the decision is
    /// made again where the replacement is written
    /// (`CloudKitSessionFreshness.replaceIfStillNewer`); the edit, and its
    /// pending upload, are then kept.
    ///
    /// When the stall watchdog fired, or the account changed, while it
    /// downloaded, nothing is replaced: the next sync decides again.
    private func replaceLocalCopy(from assetURL: URL, sessionId: UUID, remote copy: RemoteCopy) async -> RecordOutcome {
        do {
            var remote = try await Task.detached(priority: .utility) { [archiveKey = manager.archive.encryption] in try Self.decodeSessionAsset(at: assetURL, archiveKey: archiveKey) }.value
            guard !Task.isCancelled, manager.isAccountConfirmed else { return RecordOutcome() }
            // The record's date is the one the next pull compares against.
            remote.modifiedAt = copy.modifiedAt
            guard let (replacement, keptLocalBeats) = try CloudKitSessionFreshness.replaceIfStillNewer(sessionId, with: remote, onTie: copy.onTie, in: manager.archive) else {
                debugLog("[CloudKit] Pull: kept \(sessionId.uuidString.prefix(8)) — it was edited here while the iCloud copy downloaded")
                return RecordOutcome()
            }
            // With beats put back, this copy is newer than iCloud's and goes up again.
            if !keptLocalBeats { manager.state.markUploaded(sessionId) }
            manager.state.noteRecordVersion(copy.version, of: sessionId)
            debugLog("[CloudKit] Pull: replaced \(sessionId.uuidString.prefix(8)) with the newer copy from iCloud")
            return RecordOutcome(backfillId: replacement.sleepSnapshot == nil ? sessionId : nil, refreshed: 1)
        } catch SessionArchive.ArchiveError.fileNotFound {
            // Deleted here while the iCloud copy downloaded: nothing to replace.
            return RecordOutcome()
        } catch {
            return importFailure(error, sessionIdString: sessionId.uuidString)
        }
    }
}

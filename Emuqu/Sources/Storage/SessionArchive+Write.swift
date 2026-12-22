// Writing sessions through the archive: archiving one (with the same-night fold and
// the change announcement), changing fields of the stored copy in place, and the
// re-upload requests an edit makes.

import CryptoKit
import Foundation
import os

extension SessionArchive {
    /// Archive a completed session
    /// - Parameter session: The session to archive
    /// - Returns: Archive entry with file hash
    @discardableResult
    func archive(_ session: HRVSession) throws -> SessionArchiveEntry {
        try archive(session, skipSameNightMerge: false)
    }

    /// Internal archive variant with optional same-night merge skip.
    ///
    /// A CloudKit full-sync pull can trigger dozens of
    /// `sameNightMerge` operations in seconds, each one
    /// re-archiving (full retrieve + merge + re-encode + re-encrypt +
    /// write + hash + index save) on the main thread, freezing the app
    /// for the duration. CloudKit-pulled sessions are already the
    /// authoritative cross-device-merged version of that session-id;
    /// folding them into a same-night local entry is double-merging
    /// and wasted work. The pull path sets `skipSameNightMerge: true`
    /// and we just write the file as-is.
    /// The existing `removeDuplicates` migration handles genuine
    /// stale-night cleanup after the 24-hour safety window.
    ///
    /// Broadcasts on every successful archive so open
    /// surfaces (Dashboard, History, Recovery Report sheet) refresh
    /// automatically. A writer contract requiring each caller to fire
    /// `archiveSignal.notifyChanged()` after archiving is easy to miss:
    /// a call site (sleep refresh, vitals refresh, morning-feeling
    /// persist, etc.) that archives without propagating leaves an open
    /// Recovery Report sheet showing stale numbers until dismissed.
    /// Posting at the archive layer removes that contract and makes
    /// propagation automatic for every writer.
    ///
    /// `ArchiveSignal` (an @MainActor `@Observable`) listens for
    /// this notification and bumps its `version`, which triggers the
    /// SwiftUI `.onChange(of: archiveSignal.version)` observers.
    ///
    /// `requestingReupload: true` is for a change the user made to a session
    /// already in the archive (a feeling, a trim, a sleep edit). CloudKit sync
    /// uploads each id once, so without it the edit never reaches iCloud. A
    /// sleep edit's own values stay on the device (`CloudSessionPayload`).
    /// It also stamps `modifiedAt`, which is how another device that already
    /// holds the session knows this copy is newer and takes it on its next
    /// pull (last writer wins, `CloudKitSessionFreshness`).
    /// Routine rewrites (refreshes, stamps, migrations, re-encryption) leave
    /// it false: a second device rewriting its older copy must not replace
    /// the newer one in iCloud.
    ///
    /// A recording folded into a same-night session (`sameNightMerge`, the
    /// entry then has the other id) changed that session, whatever
    /// `requestingReupload` says: the merge stamped it, and it is queued to
    /// upload again, since its id was uploaded before the merge and the push
    /// takes each id once. The fold is remembered, across launches
    /// (`archivedId(of:)`), so the direct upload that follows, and an edit
    /// made on a screen holding the recording, finds the session the
    /// recording went into. The change is announced under that session's id,
    /// whose beats changed, and under the recording's, which the archive does
    /// not hold, so per-session caches and the baseline drop what they kept
    /// for either.
    @discardableResult
    func archive(_ session: HRVSession, skipSameNightMerge: Bool, requestingReupload: Bool = false) throws -> SessionArchiveEntry {
        var session = session
        if requestingReupload { session.modifiedAt = CloudKitSessionFreshness.stamp() }
        archiveLock.lock()
        let entry: SessionArchiveEntry
        let wasArchived = state.index.contains { $0.sessionId == session.id }
        if requestingReupload && wasArchived { state.reuploadRequests.record([session.id]) }
        do {
            entry = try store._archive(session, skipSameNightMerge: skipSameNightMerge)
        } catch {
            archiveLock.unlock()
            throw error
        }
        let folded = entry.sessionId != session.id
        if folded { state.recordFold(of: session.id, into: entry.sessionId) }
        archiveLock.unlock()
        NotificationCenter.default.post(name: .flowRecoveryArchiveChanged, object: entry.sessionId)
        if folded { NotificationCenter.default.post(name: .flowRecoveryArchiveChanged, object: session.id) }
        if folded || (requestingReupload && wasArchived) { postReuploadRequest(for: entry.sessionId) }
        return entry
    }

    /// Change fields of the archived copy in place: read, change and write
    /// under one lock, so the change lands on the newest version of the
    /// session. Writing back a copy a screen held changed only the edited
    /// fields in intent, but put back every other field as that screen last
    /// saw it, undoing a score or sleep update made since.
    ///
    /// `requestingReupload: false` is for a change iCloud payloads leave out
    /// (the HealthKit snapshots), or a routine stamp. `true` also stamps
    /// `modifiedAt`, as `archive(_:skipSameNightMerge:requestingReupload:)` does.
    ///
    /// `id` is written exactly: a caller holding an id from before the
    /// archive folded or retired that session (a report, the review card, a
    /// History detail) passes `archivedId(of:)` of it, so the user's edit
    /// lands on the night that holds it. Writers of one copy's own content
    /// (an iCloud copy, a rescore, a stamp) keep their id, so a session
    /// retired while they ran is never written over its keeper.
    func update(_ id: UUID, requestingReupload: Bool = true, _ change: (inout HRVSession) -> Void) throws {
        try updateIfChanged(id, requestingReupload: requestingReupload) { change(&$0); return true }
    }

    /// `update`, for a change that can decide, on the stored copy, to change
    /// nothing: `change` returns whether it changed the session. When it
    /// returns false nothing is written, `modifiedAt` keeps its value and no
    /// re-upload is asked for, so a refused write cannot make an unchanged
    /// copy look like the newest edit to iCloud. Returns whether it wrote.
    @discardableResult
    func updateIfChanged(_ id: UUID, requestingReupload: Bool = true, _ change: (inout HRVSession) -> Bool) throws -> Bool {
        try writeInPlace(id, keeping: nil, requestingReupload: requestingReupload, change)
    }

    /// `updateIfChanged`, for a change that puts the beats of the recording
    /// `recordingId` names into `id`. When it wrote, that recording is kept
    /// under `id` from then on (`archivedId(of:)`), recorded under the same
    /// lock as the write: its backup is then no lost session, and deleting
    /// the night for good deletes that backup with it (`idsKept(under:)`).
    @discardableResult
    func updateIfChanged(
        _ id: UUID, keepingRecording recordingId: UUID, requestingReupload: Bool = true, _ change: (inout HRVSession) -> Bool
    ) throws -> Bool {
        try writeInPlace(id, keeping: recordingId, requestingReupload: requestingReupload, change)
    }

    private func writeInPlace(
        _ id: UUID, keeping recordingId: UUID?, requestingReupload: Bool, _ change: (inout HRVSession) -> Bool
    ) throws -> Bool {
        archiveLock.lock()
        do {
            guard var session = try store._retrieve(id) else { throw ArchiveError.fileNotFound }
            guard change(&session) else {
                archiveLock.unlock()
                return false
            }
            if requestingReupload { stampForReupload(&session) }
            _ = try store._archive(session, skipSameNightMerge: true)
            if let recordingId { state.recordFold(of: recordingId, into: id) }
        } catch {
            archiveLock.unlock()
            throw error
        }
        archiveLock.unlock()
        NotificationCenter.default.post(name: .flowRecoveryArchiveChanged, object: id)
        if let recordingId { NotificationCenter.default.post(name: .flowRecoveryArchiveChanged, object: recordingId) }
        if requestingReupload { postReuploadRequest(for: id) }
        return true
    }

    /// An edit's stamp, and its upload-again request recorded before the
    /// write. Caller holds `archiveLock`.
    private func stampForReupload(_ session: inout HRVSession) {
        session.modifiedAt = CloudKitSessionFreshness.stamp()
        state.reuploadRequests.record([session.id])
    }

    /// Ask CloudKit sync to upload this session again
    /// (`ArchiveStore.requestReupload`).
    func postReuploadRequest(for id: UUID) {
        store.requestReupload(of: [id])
    }

    /// Records, on disk, that these sessions are to be uploaded again: called
    /// before the write that changes them, by writers that post the request
    /// once it is done. Does not take `archiveLock`.
    func noteReuploadIntent(_ ids: Set<UUID>) {
        state.reuploadRequests.record(ids)
    }
}

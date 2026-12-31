import CloudKit
import Foundation
import os

/// Sessions this device holds but cannot open, and their iCloud copies.
///
/// The push quarantines a held session whose upload can never succeed, with
/// why (`QuarantineReason`): no key here opens it (a night sealed with a key
/// that never reached this phone), or it does not decode. The pull then reads
/// the session's iCloud copy. When the held copy still fails, the iCloud copy
/// decodes, and the held entry is not from a newer build, the held file is
/// first copied into `QuarantinedDuplicates/` (`ArchiveStore.keepHeldFileAside`)
/// and then replaced. A held copy that may open once the phone is unlocked is
/// left as it is.
extension CloudPullCoordinator {
    /// Whether this device can read its own copy of a session.
    enum HeldCopy {
        case opens
        /// The keychain refuses keys, or data protection refuses the file,
        /// until the device is unlocked: the copy may be intact.
        case mayOpenLater
        case stillFails(Error)
        /// The archive does not list the session.
        case notHeld
    }

    /// What became of a quarantined session's iCloud record.
    enum UnopenableRestore {
        case handled(RecordOutcome)
        /// The session is not held here, so quarantine does not apply: the
        /// caller clears it and takes its usual freshness decision.
        case notQuarantinable
    }

    /// The held copy's state, read through the archive as every reader does.
    func heldCopy(_ sessionId: UUID) -> HeldCopy {
        do {
            return try manager.archive.retrieve(sessionId) == nil ? .notHeld : .opens
        } catch where JSONFileSeal.isKeyLocked(error) || ArchiveAccessFailure.isPermissionDenied(error) {
            return .mayOpenLater
        } catch {
            return .stillFails(error)
        }
    }

    /// A quarantined session. A held copy that opens leaves quarantine and is
    /// uploaded as usual; one that may open later is left, and its record is
    /// tried again at the next pull. One that still fails is replaced by an
    /// iCloud copy that decodes (`replaceUnopenableCopy`).
    func restoreUnopenableCopy(_ record: CKRecord, sessionId: UUID) async -> UnopenableRestore {
        switch heldCopy(sessionId) {
        case .notHeld:
            return .notQuarantinable
        case .mayOpenLater:
            return .handled(RecordOutcome())
        case .opens:
            await leaveQuarantine(sessionId)
            return .handled(RecordOutcome())
        case let .stillFails(error):
            return .handled(await restoreFailingCopy(record, sessionId: sessionId, heldError: error))
        }
    }

    /// Downloads the iCloud copy of a held copy that still fails, once per
    /// record version per launch, unless the held copy is from a newer
    /// build (`isFromNewerBuild`): its file is never written over, whatever
    /// the stored reason.
    private func restoreFailingCopy(_ record: CKRecord, sessionId: UUID, heldError: Error) async -> RecordOutcome {
        let reason = manager.state.quarantineReason(of: sessionId)
        guard Self.notTriedThisLaunch(sessionId, version: record.recordChangeTag) else { return RecordOutcome() }
        guard !isFromNewerBuild(sessionId) else {
            debugLog("[CloudKit] Pull: \(sessionId.uuidString.prefix(8)) (\(reason.rawValue)) is from a newer build; the held file is kept", level: .warning)
            return RecordOutcome()
        }
        debugLog("[CloudKit] Pull: held copy of \(sessionId.uuidString.prefix(8)) (\(reason.rawValue)) still fails: \(heldError.localizedDescription)", level: .warning)
        guard let fetched = await assetFile(for: record) else { return RecordOutcome() }
        return await replaceUnopenableCopy(sessionId, from: fetched)
    }

    /// Whether a newer build owns the held copy: its index entry was written
    /// by one (`isFromNewerSchema`), or its session file states a schema
    /// newer than this build's (`ArchiveStore.statedSchemaVersion`), read on
    /// its own because the rest of such a file may not decode here while the
    /// entry is current.
    func isFromNewerBuild(_ sessionId: UUID) -> Bool {
        if manager.archive.entryById(sessionId)?.isFromNewerSchema == true { return true }
        return (manager.archive.store.statedSchemaVersion(sessionId) ?? 0) > HRVSession.currentSchemaVersion
    }

    /// Writes the downloaded iCloud copy over the held copy when it decodes,
    /// after the held file was copied aside. Nothing is written when it does
    /// not decode (the record version then counts as tried this launch), when
    /// the held file could not be copied aside, or when the stall watchdog
    /// fired or the account changed while it downloaded.
    private func replaceUnopenableCopy(_ sessionId: UUID, from fetched: (url: URL, record: CKRecord)) async -> RecordOutcome {
        let version = fetched.record.recordChangeTag
        do {
            var remote = try await Task.detached(priority: .utility) { [archiveKey = manager.archive.encryption, url = fetched.url] in
                try Self.decodeSessionAsset(at: url, archiveKey: archiveKey)
            }.value
            guard !Task.isCancelled, manager.isAccountConfirmed, manager.archive.store.keepHeldFileAside(sessionId) else { return RecordOutcome() }
            remote.modifiedAt = CloudKitSessionFreshness.modifiedAt(of: fetched.record)
            try manager.archive.archive(remote, skipSameNightMerge: true)
            Self.markTriedThisLaunch(sessionId, version: version)
            await markRestored(sessionId, version: version)
            return RecordOutcome(backfillId: sessionId, refreshed: 1)
        } catch {
            Self.markTriedThisLaunch(sessionId, version: version)
            debugLog("[CloudKit] Pull: \(sessionId.uuidString.prefix(8)) does not open on the phone or in iCloud: \(error.localizedDescription)", level: .warning)
            return RecordOutcome()
        }
    }

    /// The restored session is what iCloud holds.
    private func markRestored(_ sessionId: UUID, version: String?) async {
        await leaveQuarantine(sessionId)
        manager.state.markUploaded(sessionId)
        manager.state.noteRecordVersion(version, of: sessionId)
        debugLog("[CloudKit] Pull: restored \(sessionId.uuidString.prefix(8)) from iCloud; the held copy did not open and is kept in QuarantinedDuplicates", level: .warning)
    }

    /// Each version of a quarantined session's iCloud record is tried once
    /// per launch, counted only once it came to an outcome (replaced, or the
    /// iCloud copy failed too): a copy that does not open is not downloaded
    /// again on every sync, and a key that reaches this device later
    /// (through iCloud Keychain) is tried at the next launch.
    private static let tried = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    private static func triedKey(_ sessionId: UUID, version: String?) -> String {
        "\(sessionId.uuidString)|\(version ?? "")"
    }

    static func notTriedThisLaunch(_ sessionId: UUID, version: String?) -> Bool {
        let key = triedKey(sessionId, version: version)
        return tried.withLock { !$0.contains(key) }
    }

    static func markTriedThisLaunch(_ sessionId: UUID, version: String?) {
        let key = triedKey(sessionId, version: version)
        tried.withLock { _ = $0.insert(key) }
    }

    private func leaveQuarantine(_ sessionId: UUID) async {
        manager.state.clearQuarantine(sessionId)
        await manager.state.saveQuarantineQueueAsync()
    }
}

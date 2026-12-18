import CloudKit
import Foundation
import os

/// Sessions this device holds but no key here opens, and their iCloud copies.
///
/// A night sealed with a key that never reached this phone (a key kept
/// this-device-only by builds before the keyring, left behind on the old
/// phone) is listed in the archive and fails every read with an
/// authentication failure. Its upload can never succeed, so the push
/// quarantines it (`CloudKitSyncManager.quarantineIfNoKeyOpens`, in the push) instead of
/// retrying it every sync. The pull then reads the session's iCloud copy,
/// which may be sealed with the synced cloud key, and when that copy opens
/// it replaces the file no key opens. When it does not open either, the file
/// on the phone is left exactly as it is.
extension CloudPullCoordinator {
    /// Whether this device can read its own copy of a session.
    enum HeldCopy {
        case opens
        /// The keychain refuses keys until the device is unlocked: the copy
        /// may be intact, so nothing is replaced.
        case keyLocked
        case unopenable
    }

    /// The held copy's state, read through the archive as every reader does.
    func heldCopy(_ sessionId: UUID) -> HeldCopy {
        do {
            return try manager.archive.retrieve(sessionId) == nil ? .unopenable : .opens
        } catch where JSONFileSeal.isKeyLocked(error) {
            return .keyLocked
        } catch {
            return .unopenable
        }
    }

    /// A quarantined session: its iCloud copy replaces the held copy when
    /// the held copy cannot be opened here and the iCloud copy can. A held
    /// copy that opens leaves quarantine and is uploaded as usual.
    func restoreUnopenableCopy(_ record: CKRecord, sessionId: UUID) async -> RecordOutcome {
        guard Self.firstTryThisLaunch(sessionId, version: record.recordChangeTag) else { return RecordOutcome() }
        switch heldCopy(sessionId) {
        case .keyLocked:
            return RecordOutcome()
        case .opens:
            await leaveQuarantine(sessionId)
            return RecordOutcome()
        case .unopenable:
            guard let fetched = await assetFile(for: record) else { return RecordOutcome() }
            return await replaceUnopenableCopy(sessionId, from: fetched)
        }
    }

    /// Writes the downloaded iCloud copy over the held copy when it opens.
    /// Nothing is written when it does not open, or when the stall watchdog
    /// fired or the account changed while it downloaded.
    private func replaceUnopenableCopy(_ sessionId: UUID, from fetched: (url: URL, record: CKRecord)) async -> RecordOutcome {
        do {
            var remote = try await Task.detached(priority: .utility) { [archiveKey = manager.archive.encryption, url = fetched.url] in
                try Self.decodeSessionAsset(at: url, archiveKey: archiveKey)
            }.value
            guard !Task.isCancelled, manager.isAccountConfirmed else { return RecordOutcome() }
            remote.modifiedAt = CloudKitSessionFreshness.modifiedAt(of: fetched.record)
            try manager.archive.archive(remote, skipSameNightMerge: true)
            await markRestored(sessionId, version: fetched.record.recordChangeTag)
            return RecordOutcome(backfillId: sessionId, refreshed: 1)
        } catch {
            debugLog("[CloudKit] Pull: no key here opens \(sessionId.uuidString.prefix(8)), on the phone or in iCloud: \(error.localizedDescription)", level: .warning)
            return RecordOutcome()
        }
    }

    /// The restored session is what iCloud holds.
    private func markRestored(_ sessionId: UUID, version: String?) async {
        await leaveQuarantine(sessionId)
        manager.state.markUploaded(sessionId)
        manager.state.noteRecordVersion(version, of: sessionId)
        debugLog("[CloudKit] Pull: restored \(sessionId.uuidString.prefix(8)) from iCloud; no key here opened the copy on this phone", level: .warning)
    }

    /// Each version of a quarantined session's iCloud record is tried once
    /// per launch: a copy no key opens is not downloaded again on every
    /// sync, and a key that reaches this device later (through iCloud
    /// Keychain) is tried at the next launch.
    private static let tried = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    static func firstTryThisLaunch(_ sessionId: UUID, version: String?) -> Bool {
        let key = "\(sessionId.uuidString)|\(version ?? "")"
        return tried.withLock { $0.insert(key).inserted }
    }

    private func leaveQuarantine(_ sessionId: UUID) async {
        manager.state.clearQuarantine(sessionId)
        await manager.state.saveQuarantineQueueAsync()
    }
}

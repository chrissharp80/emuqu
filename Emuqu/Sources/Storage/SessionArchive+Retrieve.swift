// Reading sessions back: the full read counted for read health, the lightweight
// read without beats, and the variants that log a failure and return nil.

import CryptoKit
import Foundation
import os

extension SessionArchive {
    /// Retrieve an archived session
    /// - Parameter id: Session ID
    /// - Returns: The session, or nil if not found
    func retrieve(_ id: UUID) throws -> HRVSession? {
        try store.retrieveCounted(id)
    }

    /// Retrieve a session, logging and returning nil on failure instead of throwing.
    /// Use when the caller cannot meaningfully handle the error (e.g., optional enrichment).
    func retrieveOrLog(_ id: UUID, caller: String = #function) -> HRVSession? {
        do {
            return try retrieve(id)
        } catch {
            debugLog("[SessionArchive] \(caller): failed to retrieve \(id.uuidString.prefix(8)): \(error)")
            SessionReadWatch.failures?.record()
            return nil
        }
    }

    /// Lightweight retrieve, logging and returning nil on failure instead of throwing.
    func retrieveLightweightOrLog(_ id: UUID, caller: String = #function) -> HRVSession? {
        do {
            return try retrieveLightweight(id)
        } catch {
            debugLog("[SessionArchive] \(caller): failed to retrieve lightweight \(id.uuidString.prefix(8)): \(error)")
            SessionReadWatch.failures?.record()
            return nil
        }
    }

    /// Retrieve a session without deserializing the heavyweight `rrSeries` field.
    /// Use this for dashboard/list views that only need metadata and analysis results.
    /// Skips hash verification since this is a read-only performance path.
    ///
    /// Holds `archiveLock` ONLY for the index lookup, NOT across
    /// the file read + decrypt + decode. Those touch no shared mutable state
    /// (the file path is captured; decrypt/decode are pure), so keeping the
    /// lock across them would needlessly serialize every retrieve: the
    /// dashboard cold-load fan-out (`recentSessionsAsync`, ~35 sessions) would
    /// decrypt one-at-a-time under this lock, leaving the dashboard on empty
    /// placeholders. Releasing the lock before the file work lets those
    /// decrypts run in PARALLEL. A concurrent delete just makes the read below
    /// throw `fileNotFound`, which `retrieveLightweightOrLog` already handles.
    ///
    /// Same dual-format detection as `_retrieve`.
    /// The lightweight path doesn't verify the index hash (perf-only path,
    /// hence "lightweight"), but it still needs to handle both encrypted and
    /// legacy-plaintext files. Routed through the shared plaintext resolver
    /// so the legacy Format 2 / Format 3 fallback is picked up here too.
    func retrieveLightweight(_ id: UUID) throws -> HRVSession? {
        let fileURL: URL
        do {
            archiveLock.lock()
            defer { archiveLock.unlock() }
            guard let entry = store.entryById(id) else { return nil }
            fileURL = state.resolveFileURL(for: entry)
        }
        do {
            guard fileManager.fileExists(atPath: fileURL.path) else {
                throw ArchiveError.fileNotFound
            }
            let plaintext = try ArchiveStore.plaintextBytes(try Data(contentsOf: fileURL), id: id, encryption: encryption)
            let session = try Self.lightweightSessionDecoder.decode(HRVSession.self, from: plaintext)
            archiveLock.withLock { state.countRead(failure: nil) }
            return session
        } catch {
            archiveLock.withLock { state.countRead(failure: error) }
            throw error
        }
    }
}

import CryptoKit
import Foundation
import os

/// The persistence mechanics behind the archive: writing a session to disk,
/// reading one back, maintaining the index, and the deleted-session tombstones
/// that stop a deleted night reappearing from a CloudKit pull.
///
/// ## Why this is not on `SessionArchive`
///
/// The split makes `SessionArchive` a facade over a store: the type callers
/// hold keeps the API (`entries`, `delete`, `exists`, `updateTags`) and this
/// owns how any of it reaches the filesystem. The encryption fallback, the
/// index rollback and the tombstones all live here, and none of them are the
/// archive's interface.
///
/// It is given the archive's index state (`ArchiveIndexState`: the directory,
/// the lock, the key, the merge settings and the in-memory index), not the
/// archive, so it depends on that small set and nothing else, and the archive
/// is not reachable from here.
///
/// Lookups on the in-memory index live here; writing a session is in
/// `+Write`, reading one in `+Read`, the split-night ranges in
/// `+SplitNightSegments`, deleting and the deletion times in `+Deletion`.
/// The underscored members and `entryById` expect the caller to hold
/// `state.archiveLock`; the other entry points (`exists`, `delete`, …) and
/// `archiveBatch` (`+Batch`) take it themselves.
struct ArchiveStore {
    let state: ArchiveIndexState

    /// A full read under the lock, counted for the read-health card
    /// (`ArchiveIndexState.countRead`). `SessionArchive.retrieve` is this.
    func retrieveCounted(_ id: UUID) throws -> HRVSession? {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        do {
            let session = try _retrieve(id)
            state.countRead(failure: nil)
            return session
        } catch {
            state.countRead(failure: error)
            throw error
        }
    }

    /// The `schemaVersion` the held session file states, read on its own, so
    /// a file a newer build wrote still answers when the rest of it does not
    /// decode here. Nil (logged) when the session is not indexed or its file
    /// cannot be read, opened or parsed; 0 when it states none.
    func statedSchemaVersion(_ id: UUID) -> Int? {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        guard let entry = entryById(id) else { return nil }
        do {
            let plaintext = try Self.plaintextBytes(try readSessionBytes(for: entry, id: id), id: id, encryption: state.encryption)
            return try JSONDecoder().decode(StatedSchemaVersion.self, from: plaintext).schemaVersion ?? 0
        } catch {
            debugLog("[Archive] Could not read the schema version of session \(id.uuidString.prefix(8)): \(error)", level: .warning)
            return nil
        }
    }

    /// Only the top-level `schemaVersion` of a session file.
    private struct StatedSchemaVersion: Decodable {
        let schemaVersion: Int?
    }
}

// MARK: - Index lookups

extension ArchiveStore {
    /// O(1) lookup of an archive entry by session ID. Caller must hold state.archiveLock.
    func entryById(_ id: UUID) -> SessionArchiveEntry? {
        if let lookup = state.sessionIdLookup {
            return lookup[id]
        }
        let built = Dictionary(state.index.map { ($0.sessionId, $0) }, uniquingKeysWith: { _, last in last })
        state.sessionIdLookup = built
        return built[id]
    }

    /// Get all archive entries (cached sort, invalidated on every `state.saveIndex()`)
    var entries: [SessionArchiveEntry] {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        if let cached = state.sortedEntriesCache {
            return cached
        }
        let sorted = state.index.sorted { $0.date > $1.date }
        state.sortedEntriesCache = sorted
        return sorted
    }

    /// Get entries filtered by tags
    /// - Parameters:
    ///   - includeTags: Only include entries with at least one of these tags (empty = include all)
    ///   - excludeTags: Exclude entries with any of these tags
    func entries(includingTags includeTags: [ReadingTag], excludingTags excludeTags: [ReadingTag] = []) -> [SessionArchiveEntry] {
        let includeIds = Set(includeTags.map(\.id))
        let excludeIds = Set(excludeTags.map(\.id))

        return entries.filter { entry in
            // Check exclusion first
            let entryTagIds = Set(entry.tags.map(\.id))
            if !excludeIds.isEmpty, !excludeIds.isDisjoint(with: entryTagIds) {
                return false
            }

            // Check inclusion
            if includeIds.isEmpty {
                return true
            }
            return !includeIds.isDisjoint(with: entryTagIds)
        }
    }

    /// Get entries for a specific date range
    func entries(from startDate: Date, to endDate: Date) -> [SessionArchiveEntry] {
        entries.filter { $0.date >= startDate && $0.date <= endDate }
    }

    /// Whether the archive holds the session: its index lists it, or, while
    /// `index.json` is unread, its file is on disk ("not listed" then does not
    /// mean "not here": a recovery would rebuild over it).
    func exists(_ id: UUID) -> Bool {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        if state.index.contains(where: { $0.sessionId == id }) { return true }
        guard state.indexReadFailed || state.indexDecodeFailed else { return false }
        let file = state.archiveDirectory.appendingPathComponent("\(id.uuidString).json")
        return state.fileManager.fileExists(atPath: file.path)
    }

    /// Check if a session exists near a given date (within tolerance window)
    /// Used to determine if H10 data has already been archived
    func hasSessionNear(date: Date, toleranceMinutes: Int = 30) -> Bool {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        let tolerance = TimeInterval(toleranceMinutes * 60)
        let windowStart = date.addingTimeInterval(-tolerance)
        let windowEnd = date.addingTimeInterval(tolerance)
        return state.index.contains { $0.date >= windowStart && $0.date <= windowEnd }
    }
}

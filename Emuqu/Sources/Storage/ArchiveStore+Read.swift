// Reading one session back: the hash-checked read, the encrypted-or-legacy-plaintext
// decode the migrations share, and the linked segments of a split night. The
// underscored members run with the caller holding state.archiveLock.

import CryptoKit
import Foundation
import os

extension ArchiveStore {
    /// Internal retrieve: the caller holds state.archiveLock.
    func _retrieve(_ id: UUID) throws -> HRVSession? {
        guard let entry = entryById(id) else {
            return nil
        }
        let rawBytes = try readSessionBytes(for: entry, id: id)
        try verifyHash(of: rawBytes, against: entry, id: id)
        let plaintext = try Self.plaintextBytes(rawBytes, id: id, encryption: state.encryption)
        do {
            return try SessionArchive.sessionDecoder.decode(HRVSession.self, from: plaintext)
        } catch {
            debugLog("[Archive] ERROR: Could not decode session \(id): \(error)", level: .error)
            throw error
        }
    }

    /// The session file's bytes as stored. Resolves both relative (new) and
    /// absolute (legacy) index paths.
    func readSessionBytes(for entry: SessionArchiveEntry, id: UUID) throws -> Data {
        let fileURL = state.resolveFileURL(for: entry)
        guard state.fileManager.fileExists(atPath: fileURL.path) else {
            debugLog("[Archive] ERROR: File not found for session \(id)", level: .error)
            debugLog("[Archive] Session date: \(entry.date)")
            throw SessionArchive.ArchiveError.fileNotFound
        }
        do {
            return try Data(contentsOf: fileURL)
        } catch {
            debugLog("[Archive] ERROR: Could not read file for session \(id): \(error)", level: .error)
            throw error
        }
    }

    /// Detect encrypted vs legacy-plaintext via
    /// EncryptionManager's magic prefix (0x46 0x52 = "FR"). Encrypted
    /// files are decrypted to plaintext JSON; legacy files are passed
    /// through unchanged. Re-encryption-on-next-write handles
    /// forward migration without a one-shot batch step.
    ///
    /// Also accepts legacy Format 2 / Format 3 files that
    /// pre-date the `"FR"` magic prefix (see `loadAndDecodeSessionFile`
    /// for the full breakdown). If the file doesn't start with JSON
    /// whitespace, try decrypt before declaring it corrupt.
    static func plaintextBytes(_ rawBytes: Data, id: UUID, encryption: EncryptionManager) throws -> Data {
        if looksEncrypted(rawBytes) {
            do {
                return try encryption.decrypt(rawBytes)
            } catch {
                debugLog("[Archive] ERROR: decrypt failed for session \(id): \(error)", level: .error)
                throw error
            }
        }
        return jsonOrLegacyPlaintext(rawBytes, name: id.uuidString, encryption: encryption)
    }

    /// JSON as it is. Anything else is tried as a legacy ciphertext without
    /// the `"FR"` magic (Formats 2 and 3, see `loadAndDecodeSessionFile`);
    /// when that fails too the bytes are handed on unchanged, logged, so the
    /// decoder reports the corruption.
    private static func jsonOrLegacyPlaintext(_ rawBytes: Data, name: String, encryption: EncryptionManager) -> Data {
        if looksLikeJSON(rawBytes) { return rawBytes }
        do {
            return try encryption.decrypt(rawBytes)
        } catch {
            debugLog("[Archive] \(name) is neither JSON nor a ciphertext the key opens: \(error)", level: .warning)
            return rawBytes
        }
    }

    /// Detect EncryptionManager-versioned encrypted files via the "FR"
    /// magic prefix. Used as a fast-path hint by `loadAndDecodeSessionFile`;
    /// the actual decode path also falls back to a decrypt attempt for
    /// pre-magic legacy formats whose first byte happens to not be `{`/`[`.
    static func looksEncrypted(_ data: Data) -> Bool {
        data.count >= 2 && data[0] == 0x46 && data[1] == 0x52
    }

    /// JSON always starts with `{`, `[`, whitespace, or BOM. If the first
    /// non-whitespace byte is anything else, the file is almost certainly
    /// binary-encoded — either the new "FR" format OR one of the two
    /// legacy AES-GCM formats (Format 2 version-prefixed, Format 3 bare).
    /// Used to drive the legacy-decrypt fallback in `loadAndDecodeSessionFile`.
    static func looksLikeJSON(_ data: Data) -> Bool {
        for byte in data.prefix(8) {
            switch byte {
            case 0x09, 0x0A, 0x0D, 0x20: continue // tab, LF, CR, space
            case 0xEF: continue // BOM first byte
            case 0x7B, 0x5B: return true // '{' or '['
            default: return false
            }
        }
        return false
    }

    /// Shared by `_retrieve`/`retrieveLightweight` and the migration paths in
    /// `ArchiveMigrations+IndexBackfills.swift` and `+Relink.swift`, so migrations read the same dual-format
    /// files those paths handle rather than JSON-decoding ciphertext.
    ///
    /// Wider than `looksEncrypted`, which only matches Format 1 (the `"FR"`
    /// magic prefix); `EncryptionManager.decrypt` supports three formats
    /// (see `extractVersion`):
    ///   1. Magic-prefixed   `[0x46, 0x52, version, ...AES-GCM]` — current
    ///   2. Version-prefixed `[version(1-127), ...AES-GCM]` — legacy v1
    ///   3. Bare             `[...AES-GCM]` — legacy v0
    /// Formats 2 and 3 carry no magic, so a file that is not JSON is tried as
    /// one of them before it is declared corrupt (`jsonOrLegacyPlaintext`).
    static func loadAndDecodeSessionFile(at fileURL: URL, decoder: JSONDecoder, encryption: EncryptionManager) throws -> HRVSession {
        let rawBytes = try Data(contentsOf: fileURL)
        let plaintext = looksEncrypted(rawBytes)
            ? try encryption.decrypt(rawBytes)
            : jsonOrLegacyPlaintext(rawBytes, name: fileURL.lastPathComponent, encryption: encryption)
        return try decoder.decode(HRVSession.self, from: plaintext)
    }

    /// Load linked session time ranges for split-night display: the
    /// segments whose beats `session` holds, which Unlink can strip from it.
    /// A paused night's link to the segment resumed from it is a reference
    /// back (`SessionLinks.holds`), so that segment is not listed.
    /// Returns nil if the session has no linked sessions.
    func linkedSegments(for session: HRVSession) -> [LinkedSegmentInfo]? {
        guard let linkedIds = session.linkedSessionIds, !linkedIds.isEmpty else { return nil }
        let holder = SessionLinks.Node(session)
        let segments = linkedIds.compactMap { segmentInfo(forLinked: $0, heldBy: holder) }
        let normalized = Self.normalizedSplitNightSegments(
            currentSessionId: session.id,
            currentStartDate: session.startDate,
            currentEndDate: session.endDate ?? session.startDate,
            linkedSegments: segments
        )
        // Preserve existing API contract: linked ranges only (exclude current session).
        let linkedOnly = normalized.filter { $0.id != session.id }
        return linkedOnly.isEmpty ? nil : linkedOnly
    }

    /// One linked session's span. Nil when it can't be read, when `holder`
    /// does not hold its beats, or when its end doesn't advance past its
    /// start (nothing to contribute to the night).
    private func segmentInfo(forLinked linkedId: UUID, heldBy holder: SessionLinks.Node) -> LinkedSegmentInfo? {
        do {
            guard let linked = try retrieveCounted(linkedId),
                  !SessionLinks.isResumeParent(holder, of: SessionLinks.Node(linked)) else { return nil }
            let end = linked.endDate ?? linked.startDate
            guard end > linked.startDate else { return nil }
            return LinkedSegmentInfo(id: linked.id, startDate: linked.startDate, endDate: end)
        } catch {
            debugLog("[Archive] linkedSegments: failed to retrieve linked session \(linkedId.uuidString.prefix(8)): \(error)", level: .warning)
            return nil
        }
    }
}

// MARK: - File-scope helpers
//
// Names no member of ArchiveStore and calls nothing inside it, so it does not
// need to be one. `private` at file scope is fileprivate, so the call in
// `_retrieve` resolves.

/// Verify hash against the bytes-as-stored (whether they're encrypted
/// ciphertext or legacy plaintext JSON). This preserves the existing
/// tamper/integrity contract regardless of format.
///
/// Fails loudly on mismatch rather than silently "auto-repairing" by
/// accepting whatever decodes — that hides file corruption. Every
/// writer (including `relinkSameNightSessions`) recomputes the hash as
/// part of the write, so a mismatch here indicates real corruption or
/// tampering.
private func verifyHash(of rawBytes: Data, against entry: SessionArchiveEntry, id: UUID) throws {
    let hashString = SessionArchive.SessionFileCodec.sha256Hex(rawBytes)
    guard hashString != entry.fileHash else { return }
    debugLog("[Archive] ERROR: Hash mismatch for session \(id)", level: .error)
    debugLog("[Archive] Expected: \(entry.fileHash)")
    debugLog("[Archive] Actual:   \(hashString)")
    debugLog("[Archive] File size: \(rawBytes.count) bytes")
    throw SessionArchive.ArchiveError.hashMismatch
}

// Reading an append-format backup back: its points file and any points files
// set aside from it, each beat once, in time order.

import CryptoKit
import Foundation

extension RawRRBackup {
    /// Read a backup stored in append-only format (header + JSONL points)
    func retrieveAppendFormat(sessionId: UUID, indexEntry: BackupIndex) throws -> BackupEntry {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let header = try Self.decodedHeader(at: headerURL(for: sessionId))
        let points = try readAllPointLines(sessionId: sessionId, decoder: decoder)
        guard !points.isEmpty else {
            throw BackupError.noDataToBackup
        }
        checkRecoveredCount(points.count, against: indexEntry, sessionId: sessionId)
        return BackupEntry(
            id: header.id,
            captureDate: header.captureDate,
            deviceId: header.deviceId,
            points: points,
            // Hash over the recovered points, for BackupEntry compatibility.
            hash: try Self.integrityHash(of: points)
        )
    }

    /// Decode the JSONL points file line by line, skipping corrupted lines
    /// (e.g. a truncated write from a crash).
    /// The live points file plus any `.corrupted_*` sibling an earlier append
    /// set aside, merged in time order. Those siblings hold the beats from
    /// before the append failed; reading the live file alone recovered only
    /// what came after.
    ///
    /// Always merged in time order, so a beat written twice (an append
    /// retried after a partial write) is recovered once: a beat is the same
    /// beat only when every field matches. Two beats may share a timestamp
    /// (a stored composite can stamp a streamed batch's beats with its one
    /// arrival time), so the timestamp alone would keep only one of them. Beats with one timestamp keep the order they were written in.
    /// Without siblings the live file must exist. Only files are read: a
    /// folder set aside in a points file's place holds no beats
    /// (`BackupFiles.isFile`).
    ///
    /// Throws when any part cannot be read: the directory listing that names
    /// the siblings, or a sibling itself. What the other parts hold is not the
    /// backup, and returned as if it were, the index count was lowered to it
    /// (`checkRecoveredCount`) and recovery archived part of the night as
    /// recovered. The backup stays as it is for a later read.
    func readAllPointLines(sessionId: UUID, decoder: JSONDecoder) throws -> [RRPoint] {
        let livePath = pointsURL(for: sessionId)
        let siblings = try listedCorruptedSiblingNames(of: livePath)
            .filter { BackupFiles.isFile(backupDirectory.appendingPathComponent($0), using: fileManager) }
        var written: [RRPoint] = []
        for name in siblings {
            let url = backupDirectory.appendingPathComponent(name)
            for point in try readPointLines(at: url, sessionId: sessionId, decoder: decoder) {
                written.append(point)
            }
        }
        if siblings.isEmpty || fileManager.fileExists(atPath: livePath.path) {
            written += try readPointLines(at: livePath, sessionId: sessionId, decoder: decoder)
        }
        return Self.onceEachInTimeOrder(written)
    }

    /// `points` without repeats of a beat (every field equal), in timestamp
    /// order, ties in the order given.
    static func onceEachInTimeOrder(_ points: [RRPoint]) -> [RRPoint] {
        var seen = Set<RRPoint>()
        let unique = points.filter { seen.insert($0).inserted }
        return unique.enumerated().sorted { ($0.element.t_ms, $0.offset) < ($1.element.t_ms, $1.offset) }.map(\.element)
    }

    /// Lines that do not decode (a torn write, or a sealed line whose key is
    /// not on this device) are skipped and counted in one log line.
    func readPointLines(at pointsPath: URL, sessionId: UUID, decoder: JSONDecoder) throws -> [RRPoint] {
        let pointsString = try String(contentsOf: pointsPath, encoding: .utf8)
        let lines = pointsString.split(separator: "\n", omittingEmptySubsequences: true)
        var points: [RRPoint] = []
        points.reserveCapacity(lines.count)
        var skipped = 0
        for line in lines {
            do {
                points.append(try decodePointLine(line, decoder: decoder))
            } catch {
                skipped += 1
            }
        }
        if skipped > 0 {
            debugLog("[RawRRBackup] Skipped \(skipped) unreadable line(s) in \(sessionId.uuidString.prefix(8))")
        }
        return points
    }

    /// Integrity check. Reconcile a permanently-truncated backup
    /// instead of warning about it on every single launch. When the on-disk
    /// points are FEWER than the index claims and this backup is not the live
    /// recording (its last write is old), the missing beats were lost to a
    /// torn write long ago and will never arrive. Rewriting the stored count
    /// down to what actually survived on disk stops the once-per-launch
    /// "Count mismatch" warning (the bulk of the recurring errors the user
    /// sees) AND lets the recovery archiver's beat-count guard — which refuses
    /// to retire a backup whose index count dwarfs the archived beats — finally
    /// retire these orphans instead of re-failing them forever.
    func checkRecoveredCount(_ recovered: Int, against indexEntry: BackupIndex, sessionId: UUID) {
        guard let expectedCount = indexEntry.backedUpCount, recovered != expectedCount else { return }
        let isStaleClosedBackup = indexEntry.lastBackupTime.map { Date().timeIntervalSince($0) > 600 } ?? true
        guard recovered < expectedCount, isStaleClosedBackup else {
            // Live recording, or the file somehow has MORE than claimed —
            // don't touch the count; just surface it.
            debugLog("[RawRRBackup] Count mismatch for \(sessionId.uuidString.prefix(8)): expected \(expectedCount), got \(recovered)", level: .warning)
            return
        }
        reconcileBeatCount(sessionId: sessionId, to: recovered, claimed: expectedCount)
    }
}

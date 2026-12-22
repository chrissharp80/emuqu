// Writing the append-only backup format: starting it, encoding point lines,
// appending them, and keeping the session's index row in step.

import CryptoKit
import Foundation

extension RawRRBackup {
    /// Append only new points since the last backup. Constant cost per call.
    /// Returns once the points and the session's index row are both on disk;
    /// throws otherwise.
    ///
    /// Switching a one-shot backup to this format replaces it, so the switch
    /// follows `backup()`'s rule: never over a backup that holds more beats.
    ///
    /// `captureDate` is when the recording began, and dates the header and
    /// the index row as `backup()`'s does: a caller that knows it wins, then
    /// the date the backup already has, and the moment of the first append
    /// only when neither is known. Recovery takes it as the session start.
    func appendBackup(points: [RRPoint], sessionId: UUID, deviceId: String? = nil, captureDate: Date? = nil) throws {
        try mergeIndexIfLaunchReadFailed()
        indexLock.lock()
        let existingEntry = index.first { $0.id == sessionId }
        indexLock.unlock()
        let previousCount = existingEntry?.backedUpCount ?? 0
        // Nothing new to write: only an index save a failed write left owed.
        guard points.count > previousCount else { return try saveIndexIfOwed() }
        let pointsPath = pointsURL(for: sessionId)
        let start = captureDate ?? existingEntry?.captureDate
        let switchesFormat = try startAppendFormatIfNew(existingEntry, sessionId: sessionId, deviceId: deviceId, captureDate: start, newCount: points.count)
        try writeAppendData(try encodedLines(points[previousCount...], sessionId: sessionId), to: pointsPath, sessionId: sessionId) {
            try encodedLines(points[...], sessionId: sessionId)
        }
        try updateAppendIndex(sessionId: sessionId, existingEntry: existingEntry, beatCount: points.count, captureDate: start)
        if switchesFormat, let legacyName = existingEntry?.fileName { removeReplacedLegacyFile(legacyName) }
    }

    /// The one-shot backup a format switch replaced, removed once the
    /// streaming copy and its index row are written. A failed removal leaves
    /// a file the index no longer names, which costs space; one still queued
    /// for re-encryption keeps the session queued, and
    /// `RawBackupSealer.reencrypt` removes it.
    private func removeReplacedLegacyFile(_ legacyName: String) {
        do {
            try fileManager.removeItem(at: backupDirectory.appendingPathComponent(legacyName))
        } catch {
            debugLog("[RawRRBackup] ⚠️ Failed to remove legacy file during format switch: \(error)", level: .warning)
        }
    }

    /// First backup for this session, or the first since a one-shot backup:
    /// write the header and start the points file, and return true. A
    /// one-shot backup it replaces stays on disk, and in the index, until the
    /// new file holds every point and the index names it (`appendBackup`):
    /// deleted first, a failed write or a crash in between left neither copy.
    private func startAppendFormatIfNew(
        _ existingEntry: BackupIndex?, sessionId: UUID, deviceId: String?, captureDate: Date?, newCount: Int
    ) throws -> Bool {
        guard existingEntry == nil || existingEntry?.backedUpCount == nil else { return false }
        try refuseReplacingLargerBackup(existingEntry, newCount: newCount)
        try startAppendFormat(sessionId: sessionId, deviceId: deviceId, existingEntry: existingEntry, captureDate: captureDate)
        return true
    }

    /// Throws when the one-shot backup a format switch would replace holds
    /// more beats than the points about to replace it.
    private func refuseReplacingLargerBackup(_ existing: BackupIndex?, newCount: Int) throws {
        guard let existing, !FullerCopy.covers(newCount, existing.beatCount) else { return }
        throw BackupError.wouldReplaceLargerBackup(existing: existing.beatCount, new: newCount)
    }

    /// Write the session header and start the points file. A legacy
    /// single-file backup being replaced is left in place; `appendBackup`
    /// removes it once the new copy is written and indexed.
    ///
    /// Both files are written with `BackupProtection.appendable` named
    /// explicitly, so the overnight appends keep working while the device is
    /// locked.
    ///
    /// The header is dated by the recording's start (`captureDate`), else
    /// keeps a replaced one-shot backup's capture date: recovery uses it as
    /// the session start, and the moment of the switch is not that.
    func startAppendFormat(
        sessionId: UUID, deviceId: String?, existingEntry: BackupIndex?, captureDate: Date? = nil
    ) throws {
        let header = BackupHeader(id: sessionId, captureDate: captureDate ?? existingEntry?.captureDate ?? Date(), deviceId: deviceId)
        try writeHeaderUnlessReadable(header)
        try keepOrStartPointsFile(sessionId)
    }

    /// A header already on disk that decodes is kept: it was written by this
    /// session's first append, whose index save never happened, and its date
    /// is the session's real start.
    private func writeHeaderUnlessReadable(_ header: BackupHeader) throws {
        let url = headerURL(for: header.id)
        if fileManager.fileExists(atPath: url.path),
           attempt("RawRRBackup.readExistingHeader", { try Self.decodedHeader(at: url) }) != nil {
            return
        }
        try lineEncoder.encode(header).write(to: url, options: [.atomic, BackupProtection.appendable])
    }

    /// Starts an empty points file, or keeps the one already there: a first
    /// append killed before its index save, or a session resumed after a
    /// relaunch, left beats in it that no row counts. The batch is appended
    /// after them and a read merges the two by time (`readAllPointLines`).
    /// One that does not read is set aside first, as `rewriteKeepingExisting`
    /// does, and throws when it cannot be.
    private func keepOrStartPointsFile(_ sessionId: UUID) throws {
        let url = pointsURL(for: sessionId)
        if fileManager.fileExists(atPath: url.path) {
            guard attempt("RawRRBackup.readExistingPoints", { try String(contentsOf: url, encoding: .utf8) }) == nil else { return }
            try preserveCorruptedPointsFile(at: url, sessionId: sessionId)
        }
        try Data().write(to: url, options: [BackupProtection.appendable])
    }

    /// The header file at `url`, decoded.
    static func decodedHeader(at url: URL) throws -> BackupHeader {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(BackupHeader.self, from: Data(contentsOf: url))
    }

    /// Encode points as JSONL, one line per point, each sealed with
    /// `EncryptionManager` and base64-encoded (`SealedJSONLines`), the
    /// app-layer encryption one-shot backups and archived sessions get. When
    /// the key cannot be reached, or sealing throws, the rest of the batch is
    /// plain JSON lines: that is logged and the session is queued in
    /// `PendingEncryptionLedger` before anything is written, and
    /// `RawBackupSealer.reencrypt` seals them later. Both kinds read back
    /// (`decodePointLine`).
    func encodedLines(_ points: ArraySlice<RRPoint>, sessionId: UUID) throws -> Data {
        let encoded = try SealedJSONLines.encode(points, with: lineEncoder, manager: SealedJSONLines.availableManager(encryption))
        if !encoded.allSealed {
            debugLog("[RawRRBackup] \(points.count) streamed beats of \(sessionId.uuidString.prefix(8)) appended WITHOUT app-layer encryption", level: .error)
            PendingEncryptionLedger.record(sessionId, in: .rawBackup)
        }
        return encoded.data
    }

    /// One point from a line of the points file, sealed or plain.
    func decodePointLine(_ line: Substring, decoder: JSONDecoder) throws -> RRPoint {
        try decoder.decode(RRPoint.self, from: SealedJSONLines.open(line, with: encryption))
    }

    /// Append to the points file through `JSONLinesFile.append`, which cuts
    /// off a line torn by a kill mid-write before appending, so the batch
    /// does not fuse with that fragment into a line no read decodes. A failed
    /// write throws to the caller, which logs it and retries on the next
    /// interval with the beats still buffered.
    ///
    /// A file that is missing, or that would not open or read and was set
    /// aside, is replaced by a fresh one holding every point so far
    /// (`allLines`), so the count the caller then indexes is what the file
    /// holds.
    func writeAppendData(
        _ appendData: Data, to pointsPath: URL, sessionId: UUID, allLines: () throws -> Data
    ) throws {
        switch JSONLinesFile.append(appendData, toExisting: pointsPath) {
        case .appended: return
        case let .writeFailed(error): throw error
        case .couldNotOpen: break
        }
        if fileManager.fileExists(atPath: pointsPath.path),
           try rewriteKeepingExisting(appendData, at: pointsPath, sessionId: sessionId) {
            return
        }
        do {
            try allLines().write(to: pointsPath, options: [BackupProtection.appendable])
        } catch {
            debugLog("[RawRRBackup] ERROR: Fallback write failed for \(sessionId.uuidString.prefix(8)): \(error); the beats stay buffered for the next attempt", level: .error)
            throw error
        }
    }

    /// The handle would not open but the bytes may still read: carry their
    /// complete lines (`JSONLinesFile.completeLines`) into the rewrite so the
    /// night so far is not left behind in a file only recovery knows to look
    /// for. False when they don't read either; the file is then set aside for
    /// recovery and the caller writes a fresh one. Throws when it cannot be
    /// set aside, so nothing is written over it.
    private func rewriteKeepingExisting(_ appendData: Data, at pointsPath: URL, sessionId: UUID) throws -> Bool {
        guard let existing = attempt("RawRRBackup.readForRewrite", { try Data(contentsOf: pointsPath) }) else {
            try preserveCorruptedPointsFile(at: pointsPath, sessionId: sessionId)
            return false
        }
        try (JSONLinesFile.completeLines(of: existing) + appendData).write(to: pointsPath, options: [.atomic, BackupProtection.appendable])
        return true
    }

    /// File exists, won't open and won't read. Preserved for recovery:
    /// `readAllPointLines` reads these alongside the live file. Named
    /// `.corrupted_<ms>`, raised past any name taken, so a second failure in
    /// the same moment does not collide with the first. Throws when the move
    /// fails: the caller must not write over the file, and the batch stays
    /// buffered for the next interval.
    func preserveCorruptedPointsFile(at pointsPath: URL, sessionId: UUID) throws {
        let prefix = pointsPath.lastPathComponent + ".corrupted_"
        var stamp = Int64((Date().timeIntervalSince1970 * 1000).rounded(.down))
        while fileManager.fileExists(atPath: backupDirectory.appendingPathComponent(prefix + "\(stamp)").path) { stamp += 1 }
        debugLog("[RawRRBackup] WARNING: FileHandle failed on existing points file for \(sessionId.uuidString.prefix(8)); renaming to \(prefix)\(stamp) for recovery", level: .warning)
        do {
            try fileManager.moveItem(at: pointsPath, to: backupDirectory.appendingPathComponent(prefix + "\(stamp)"))
        } catch {
            debugLog("[RawRRBackup] WARNING: Failed to preserve corrupted points file for \(sessionId.uuidString.prefix(8)): \(error)", level: .warning)
            throw BackupError.couldNotSetAside(pointsPath.lastPathComponent)
        }
    }

    /// No per-backup hash in the append format — integrity is count-based.
    func updateAppendIndex(
        sessionId: UUID, existingEntry: BackupIndex?, beatCount: Int, captureDate: Date? = nil
    ) throws {
        let now = Date()
        let updatedEntry = BackupIndex(
            id: sessionId,
            captureDate: captureDate ?? existingEntry?.captureDate ?? now,
            fileName: nil,
            beatCount: beatCount,
            hash: "",
            archived: existingEntry?.archived ?? false,
            lastBackupTime: now,
            backedUpCount: beatCount,
            leftOutOf: existingEntry?.leftOutOf
        )
        indexLock.lock()
        index.removeAll { $0.id == sessionId }
        index.append(updatedEntry)
        indexLock.unlock()
        try saveIndex()
    }
}

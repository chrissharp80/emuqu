// The log as the user shares it: flushed, scrubbed again on the way out, with a header,
// written to the temporary export folder; and the error catalog for Troubleshooting.

import Foundation
import os
import UIKit

@MainActor
extension DebugLogger {
    /// Every caller runs off `queue` (a detached export task), so the
    /// synchronous flush cannot deadlock. Without it the export read the file
    /// before the timer's next flush and left out up to five seconds of the
    /// newest lines — the ones describing whatever the user just saw.
    ///
    /// With Persistent Logging off nothing is written to disk, so the export
    /// comes from the in-memory ring buffer instead. A log file that exists
    /// but cannot be read also exports the in-memory buffer, and its header
    /// says the file could not be read, so a failed read never passes for a
    /// log with no entries.
    nonisolated func exportLogs() -> String {
        guard persistentBox.withLock({ $0 }) else {
            return exportMemoryLogs(source: "in-memory buffer, last 7 days (Persistent Logging is off)")
        }
        flushToDiskSync()
        // Read directly from disk for completeness — memory may be a subset
        let rawContent: String
        do {
            rawContent = try Self.readLogFile(at: logFileURL)
        } catch {
            NSLog("[DebugLogger] reading the log file for export failed: %@", error.localizedDescription)
            return exportMemoryLogs(source: Self.unreadableFileSource(error))
        }
        let diskContent = Self.scrubbedLines(rawContent)
        // Count newlines instead of `components(separatedBy:)`
        // which builds an array of every line (1MB log → 14k+ String
        // allocations, multi-second hang on main thread). A single pass
        // count of "\n" chars is O(n) without allocations.
        let entryCount = diskContent.reduce(0) { $0 + ($1 == "\n" ? 1 : 0) }
        let source = "log file (trimmed by size, up to 2 MB)"
        return Self.exportHeader(entryCount: entryCount, source: source) + diskContent
    }

    /// The log file's text: empty when there is no file yet (nothing has
    /// been flushed since Persistent Logging was turned on); throws when a
    /// file is there but cannot be read as UTF-8 text.
    nonisolated static func readLogFile(at url: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return "" }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The export header's source line when the log file could not be read.
    nonisolated static func unreadableFileSource(_ error: Error) -> String {
        "in-memory buffer, last 7 days (the log file could not be read: \(error.localizedDescription))"
    }

    /// Every line of `content` scrubbed again on the way out: lines an
    /// earlier build flushed went through its narrower scrubber. Redaction is
    /// idempotent, so a line already scrubbed comes through unchanged. Off
    /// the main thread, as every caller is.
    nonisolated private static func scrubbedLines(_ content: String) -> String {
        content
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { scrubPHI(String($0)) }
            .joined(separator: "\n")
    }

    /// The in-memory ring buffer (last 7 days, at most `maxMemoryEntries`)
    /// plus the entries not yet moved into it, scrubbed like the disk path,
    /// under a header naming `source`.
    nonisolated private func exportMemoryLogs(source: String) -> String {
        let buffered = exportBuffer.withLock { $0 }
        let pending = pendingEntries.withLock { $0 }
        let lines = (buffered + pending).map { Self.scrubPHI($0.formatted) }
        let body = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        return Self.exportHeader(entryCount: lines.count, source: source) + body
    }

    nonisolated private static func exportHeader(entryCount: Int, source: String) -> String {
        """
        Emuqu Debug Log
        Exported: \(Date())
        Device: \(DeviceInfo.model)
        iOS: \(DeviceInfo.systemVersion)
        App Version: \(Bundle.main.appVersion)
        Build: \(Bundle.main.appBuild)
        Source: \(source)
        Entries: \(entryCount)
        ========================================

        """
    }

    func exportErrorCatalog() -> String {
        let header = """
        Emuqu Error Catalog (Since App Launch)
        Exported: \(Date())
        Device: \(DeviceInfo.model)
        iOS: \(DeviceInfo.systemVersion)
        Total Errors Recorded: \(errorCatalog.count)
        ========================================

        """
        // Scrub PHI before this leaves the device (share sheet). The in-memory
        // catalog holds raw `.warning`/`.error` lines — several embed health
        // values (recovery score, HRV sample presence, session UUIDs) — so it
        // must go through the same redaction as the main log export (the one
        // the disk-flush path applies).
        return header + errorCatalog.map { Self.scrubPHI($0.formatted) }.joined(separator: "\n")
    }

    /// Share the log from a TEMP subdirectory, NEVER from
    /// Documents. `.noFileProtection` on a Documents file does NOT fix
    /// the share-sheet stall, because the real trigger is
    /// the LOCATION, not the protection. Documents is an iCloud-eligible,
    /// backed-up container, so the share sheet (sharingd) probes every
    /// file there for a CloudKit share mode and then fails to open it
    /// across the sandbox, logging:
    ///   Failed to request default share mode for fileURL:...Documents/...
    ///   Only support loading options for CKShare and SWY types.
    ///   NSCocoaErrorDomain Code=256 "The file couldn't be opened."
    /// sharingd retry-loops ~500 ms per attempt before the sheet finally
    /// works. The
    /// temp dir is not iCloud-backed, so none of that probing happens
    /// and the file opens on the FIRST try. The RR/CSV/all-data exports
    /// use tmp for the same reason.
    ///
    /// NOTE: the LaunchServices lines (`-10814`, "Failed to locate
    /// container app bundle record", "canmaplsdatabase domain 8") are
    /// iOS-internal share-sheet noise unrelated to our file and are not
    /// something app code can suppress; the openability failure above is
    /// the part that actually blocks the share, and the temp location
    /// avoids it.
    ///
    /// The temporary folder is the export folder (`ExportFile`): the file
    /// gets complete protection like every export (the share sheet reads it
    /// while the phone is unlocked), each export replaces the previous one,
    /// and the next launch removes the last. Nil, logged, when the file
    /// cannot be written.
    nonisolated func exportToFile() -> URL? {
        let fileName = "\(Self.exportFilePrefix)\(Int(Date().timeIntervalSince1970)).txt"
        guard let data = exportLogs().data(using: .utf8) else { return nil }
        do {
            return try ExportFile.write(data, named: fileName, replacingPrefix: Self.exportFilePrefix)
        } catch {
            NSLog("[DebugLogger] writing the log export failed: %@", error.localizedDescription)
            return nil
        }
    }

    /// The start of every log export's file name.
    nonisolated private static let exportFilePrefix = "hrv_debug_log_"

    /// Async export. The sync version runs all work on
    /// the calling thread (typically main): a 14k-line log is a
    /// multi-second hang. This version reads the disk file, builds
    /// the header, and writes the temp file all on a background
    /// queue and returns the URL on main when done. Drop-in
    /// replacement for `exportToFile()` in any await-friendly
    /// caller.
    nonisolated func exportToFileAsync() async -> URL? {
        await Task.detached(priority: .userInitiated) {
            self.exportToFile()
        }.value
    }
}

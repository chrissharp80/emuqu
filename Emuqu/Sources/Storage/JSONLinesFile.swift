// Appending to a JSON Lines file and reading only its complete lines.

import CryptoKit
import Foundation

/// Appending to a newline-terminated JSON Lines file that a process killed
/// mid-write may have left ending in part of a line: the raw RR points file,
/// the workout streams and the diagnostics logs. Appended after such a
/// fragment, the next line fuses with it into one line that decodes as
/// neither, so the fragment is cut off first; the writer's own count of
/// complete lines on disk then says the cut line is written again.
enum JSONLinesFile {
    enum AppendOutcome {
        case appended
        /// No read/write handle opened; nothing was written.
        case couldNotOpen
        /// Cutting the torn tail, seeking or writing threw.
        case writeFailed(any Error)
    }

    private static let newline = UInt8(ascii: "\n")

    /// Appends `data` to the file at `url` through a read/write handle,
    /// after cutting off a torn last line (`dropTornTail`). The throwing
    /// `FileHandle` calls: `seekToEndOfFile()` / `write(_:)` raise an
    /// Objective-C exception on a full disk, which Swift cannot catch. A
    /// write that throws is cut back to where it started, so the batch the
    /// caller retries is not in the file twice.
    static func append(_ data: Data, toExisting url: URL) -> AppendOutcome {
        guard let handle = attempt("JSONLinesFile.open", { try FileHandle(forUpdating: url) }) else { return .couldNotOpen }
        defer { attempt("JSONLinesFile.close") { try handle.close() } }
        let start: UInt64
        do {
            try dropTornTail(handle)
            start = try handle.seekToEnd()
        } catch {
            return .writeFailed(error)
        }
        do {
            try handle.write(contentsOf: data)
            return .appended
        } catch {
            attempt("JSONLinesFile.truncateFailedAppend") { try handle.truncate(atOffset: start) }
            return .writeFailed(error)
        }
    }

    /// Truncates the file after its last newline when it does not end with
    /// one. The usual case reads one byte; only a torn file reads its tail
    /// (a line is far shorter than 64 KB).
    static func dropTornTail(_ handle: FileHandle) throws {
        let end = try handle.seekToEnd()
        guard end > 0 else { return }
        try handle.seek(toOffset: end - 1)
        guard try handle.read(upToCount: 1)?.first != newline else { return }
        let tailStart = end > 65_536 ? end - 65_536 : 0
        try handle.seek(toOffset: tailStart)
        let tail = try handle.readToEnd() ?? Data()
        guard let lastNewline = tail.lastIndex(of: newline) else {
            if tailStart == 0 { try handle.truncate(atOffset: 0) }
            return
        }
        try handle.truncate(atOffset: tailStart + UInt64(lastNewline - tail.startIndex + 1))
    }

    /// `data` up to and including its last newline: all of it when it ends
    /// with one, nothing when it holds none.
    static func completeLines(of data: Data) -> Data {
        guard let last = data.last, last != newline else { return data }
        guard let lastNewline = data.lastIndex(of: newline) else { return Data() }
        return data[data.startIndex ... lastNewline]
    }
}

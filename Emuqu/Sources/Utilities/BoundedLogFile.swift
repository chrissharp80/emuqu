// The size-bounded debug log file the logger writes through.

import Foundation
import os
import UIKit

/// The persisted debug log file, kept at or under `bound` bytes while the app
/// runs, not only at launch. Each write adds its byte count to a running total
/// (read from the file's attributes when it is not known), so checking the
/// size costs nothing per flush. A write that takes the file over the bound
/// cuts it to its newest `trimTarget` bytes at a line boundary; trimming well
/// below the bound keeps that rewrite rare. Every call runs on the logger's
/// serial queue.
///
/// NSLog on failure, never `attempt`/`debugLog`: this IS the logger, and
/// routing a write failure back through it would append to the buffer whose
/// flush just failed. NSLog goes straight to the system log and cannot
/// re-enter.
///
/// Protection class `.completeUntilFirstUserAuthentication` on the new file
/// and after each trim (the atomic rewrite is a new file), not `.complete`:
/// the log must stay writable while the device is locked, during an overnight
/// recording or a screen-locked workout.
final class BoundedLogFile: Sendable {
    let url: URL
    /// The most bytes the file holds once a write returns.
    let bound: Int
    /// What a trim keeps: the newest whole lines that fit in this many bytes.
    let trimTarget: Int
    /// The file's size as this object last wrote it; nil when not known.
    private let trackedBytes = OSAllocatedUnfairLock<Int?>(initialState: nil)

    init(url: URL, bound: Int, trimTarget: Int) {
        self.url = url
        self.bound = bound
        self.trimTarget = min(trimTarget, bound)
    }

    /// Appends `data`, creating the file when there is none, then trims the
    /// file when the write took it over the bound.
    func write(_ data: Data) {
        let existed = FileManager.default.fileExists(atPath: url.path)
        let known = existed ? trackedBytes.withLock { $0 } : 0
        guard existed ? append(data) : create(with: data) else {
            forgetSize()
            return
        }
        let size = known.map { $0 + data.count } ?? Self.fileSize(at: url)
        trackedBytes.withLock { $0 = size }
        if let size, size > bound { trim() }
    }

    /// Trims the file when it is over the bound, whoever wrote it.
    func trimIfOverBound() {
        guard let size = Self.fileSize(at: url) else { return }
        trackedBytes.withLock { $0 = size }
        if size > bound { trim() }
    }

    /// Drops the tracked size, after the file was removed or a write failed;
    /// the next write reads it from the file.
    func forgetSize() {
        trackedBytes.withLock { $0 = nil }
    }

    /// Throwing calls: the legacy `write(_:)` raises an uncatchable exception
    /// on a full disk.
    private func append(_ data: Data) -> Bool {
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: url)
        } catch {
            NSLog("[DebugLog] opening the log file failed, batch dropped: %@", error.localizedDescription)
            return false
        }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            try handle.close()
            return true
        } catch {
            NSLog("[DebugLog] append failed: %@", error.localizedDescription)
            do { try handle.close() } catch { NSLog("[DebugLog] close failed: %@", error.localizedDescription) }
            return false
        }
    }

    private func create(with data: Data) -> Bool {
        let fitted = data.count > bound ? Self.newestLines(of: data, atMost: trimTarget) : data
        return replaceContents(with: fitted)
    }

    /// Rewrites the file with its newest whole lines that fit in `trimTarget`.
    private func trim() {
        let content: Data
        do {
            content = try Data(contentsOf: url)
        } catch {
            NSLog("[DebugLogger] reading the log file to trim it failed: %@", error.localizedDescription)
            forgetSize()
            return
        }
        _ = replaceContents(with: Self.newestLines(of: content, atMost: trimTarget))
    }

    private func replaceContents(with data: Data) -> Bool {
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            NSLog("[DebugLogger] writing the log file failed, it may stay over its size bound: %@", error.localizedDescription)
            forgetSize()
            return false
        }
        DebugLogger.relaxFileProtection(at: url)
        trackedBytes.withLock { $0 = data.count }
        return true
    }

    /// The newest whole lines of `data` that fit in `limit` bytes. The cut
    /// lands after a newline, so no partial line is kept.
    static func newestLines(of data: Data, atMost limit: Int) -> Data {
        guard data.count > limit else { return data }
        let tail = data.suffix(max(0, limit))
        guard let newline = tail.firstIndex(of: UInt8(ascii: "\n")) else { return Data() }
        return Data(tail[tail.index(after: newline)...])
    }

    private static func fileSize(at url: URL) -> Int? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int
        } catch {
            NSLog("[DebugLogger] reading the log file size failed: %@", error.localizedDescription)
            return nil
        }
    }
}

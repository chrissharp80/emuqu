import Foundation
import os
import UIKit

/// Debug logger with configurable disk persistence.
///
/// In **Debug** builds disk logging is always on. In **Release/TestFlight** builds
/// disk logging is **off by default** and can be enabled by the user via
/// Settings → More settings → Troubleshooting → "Persistent Logging". When off, entries are kept
/// only in a bounded in-memory ring buffer (`maxMemoryEntries`) for the error catalog
/// and export UI.
///
/// When disk persistence is enabled, logs are appended to a file in the App
/// Group container that is kept at or under `maxFileSize` as it is written
/// (`BoundedLogFile`).
///
/// The scrubber that takes health values out of every line is in
/// DebugLogger+PHIRedaction; the shared export is in DebugLogger+Export.
@Observable
@MainActor
final class DebugLogger {
    nonisolated static let shared = DebugLogger()

    nonisolated private static let maxFileSize = 2 * 1024 * 1024 // 2 MB — ~7 days of normal logging
    nonisolated private static let maxMemoryEntries = 5000 // In-memory cap for export UI
    nonisolated private static let flushInterval: TimeInterval = 5 // Seconds between disk flushes
    @ObservationIgnored private let queue: DispatchQueue

    /// Whether log entries are written to disk. Always true in DEBUG builds.
    /// In Release builds, defaults to false; user can opt in via Settings.
    var persistentLoggingEnabled: Bool {
        didSet {
            UserDefaults.standard.set(persistentLoggingEnabled, forKey: UserDefaultsKeys.persistentLoggingEnabled)
            let enabled = persistentLoggingEnabled
            persistentBox.withLock { $0 = enabled }
        }
    }

    /// Lock-backed mirror of `persistentLoggingEnabled` for the flush path,
    /// which runs on `queue`.
    @ObservationIgnored let persistentBox: OSAllocatedUnfairLock<Bool>

    private(set) var entries: [LogEntry] = []
    /// Lock-backed copy of `entries` for `exportLogs`, which runs off the main
    /// actor. With Persistent Logging off nothing reaches disk, so the export
    /// is built from this copy. Every change to `entries` goes through
    /// `mutateRingBuffer`, which applies it to both.
    @ObservationIgnored let exportBuffer = OSAllocatedUnfairLock<[LogEntry]>(initialState: [])
    private(set) var errorCatalog: [LogEntry] = []

    nonisolated static let significantLogPosted = Notification.Name("DebugLogger.SignificantLog")

    /// Log severity levels — only `.warning` and `.error` appear in the
    /// user-facing "Recent Problems" section of Troubleshooting.
    enum LogLevel: Int, Comparable, Sendable {
        case debug = 0
        case info = 1
        case warning = 2
        case error = 3

        static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    struct LogEntry: Identifiable, Sendable {
        let id = UUID()
        let timestamp: Date
        let message: String
        let category: String
        let level: LogLevel

        var formatted: String {
            "[\(DebugLogger.lineDateStyle.format(timestamp))] [\(category)] \(message)"
        }
    }

    /// Shared formatter — creating DateFormatter on every log entry is expensive
    /// `yyyy-MM-dd HH:mm:ss.SSS` in local time; a value type, so it is safe
    /// to use from any isolation.
    nonisolated static let lineDateStyle = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits).\(secondFraction: .fractional(3))",
        timeZone: .current,
        calendar: .current
    )

    // Disk persistence
    @ObservationIgnored private let pendingLines = OSAllocatedUnfairLock<[String]>(initialState: [])
    /// Entries logged since the last main-actor hop, recorded together.
    @ObservationIgnored let pendingEntries = OSAllocatedUnfairLock<[LogEntry]>(initialState: [])
    @ObservationIgnored private var flushTimer: Timer?
    let logFileURL: URL
    /// The file the flushes write, held under `maxFileSize`.
    private let logFile: BoundedLogFile

    nonisolated private init() {
        queue = DispatchQueue(label: "com.hrv.debuglogger", qos: .utility)

        // Disk persistence: always on in DEBUG, opt-in in Release
        #if DEBUG
            let enabled = true
        #else
            let enabled = UserDefaults.standard.bool(forKey: UserDefaultsKeys.persistentLoggingEnabled)
        #endif
        _persistentLoggingEnabled = enabled
        persistentBox = OSAllocatedUnfairLock(initialState: enabled)

        logFileURL = Self.resolveLogFileURL()
        logFile = BoundedLogFile(url: logFileURL, bound: Self.maxFileSize, trimTarget: Self.maxFileSize / 2)
        Self.relaxFileProtection(at: logFileURL)
        if enabled { deferDiskLoad() }
        Task { @MainActor in self.startFlushTimer() }
        observeAppLifecycle()
    }

    /// A logger holding `entries` in memory and nothing else: no log file is
    /// read or written, no flush timer runs, no app-lifecycle observer is
    /// added. The error catalog is the entries the app would catalog. For a
    /// preview or test that shows the log screens fixed lines in place of the
    /// process's own log.
    nonisolated init(inMemory entries: [LogEntry]) {
        queue = DispatchQueue(label: "com.hrv.debuglogger.inmemory", qos: .utility)
        _persistentLoggingEnabled = false
        persistentBox = OSAllocatedUnfairLock(initialState: false)
        logFileURL = FileManager.default.temporaryDirectory.appendingPathComponent("debug_log-\(UUID().uuidString).txt")
        logFile = BoundedLogFile(url: logFileURL, bound: Self.maxFileSize, trimTarget: Self.maxFileSize / 2)
        _entries = entries
        _errorCatalog = entries.filter { Self.shouldCatalog(level: $0.level) }
    }

    /// Resolve the log file path once: `logFileLocation`, with a log left at
    /// the container's top level moved there first.
    nonisolated private static func resolveLogFileURL() -> URL {
        let url = logFileLocation
        let legacy = legacyLogFileLocation
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: legacy.path), !fm.fileExists(atPath: url.path) {
                try fm.moveItem(at: legacy, to: url)
            }
        } catch {
            // NSLog, as in `relaxFileProtection`: this runs inside the
            // logger's own initialiser.
            NSLog("[DebugLogger] preparing the log location failed: %@", error.localizedDescription)
        }
        return url
    }

    /// The log file: in the shared app-group container, so extensions write
    /// to the same file, under its `Library/Logs`, the part of the container
    /// a Mac can copy from a cabled iPhone (`xcrun devicectl device copy from
    /// --domain-type appGroupDataContainer`); the container's top level
    /// cannot be copied.
    nonisolated static var logFileLocation: URL {
        AppConfig.sharedContainerURL().appendingPathComponent("Library/Logs/debug_log.txt")
    }

    /// A log at the container's top level, which launch moves into
    /// `logFileLocation`.
    nonisolated static var legacyLogFileLocation: URL {
        AppConfig.sharedContainerURL().appendingPathComponent("debug_log.txt")
    }

    /// Not `.complete`. The log file MUST be writable while the
    /// device is locked (overnight HRV recording, screen-locked workout) —
    /// otherwise every log write fails with "Operation not permitted" while the
    /// user sleeps, and any diagnostic captures from that period are empty. Use
    /// `.completeUntilFirstUserAuthentication` so the file is still encrypted at
    /// rest but stays accessible after first unlock.
    nonisolated static func relaxFileProtection(at url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: url.path
            )
        } catch {
            // NSLog, never `attempt`/`debugLog`: this runs inside
            // `DebugLogger.shared`'s own initialiser, and logging the failure
            // through the logger would re-enter that initialiser and hang the
            // launch.
            NSLog("[DebugLogger] relaxing file protection failed: %@", error.localizedDescription)
        }
    }

    /// Not sync on the calling thread (DebugLogger is initialised
    /// eagerly at app launch). For a busy 7-day log file (~5 MB+), the combined
    /// read + line-split + write is a 1–3 s main-thread hang at every cold start
    /// — and the same hang re-triggers if anyone touches the shared logger
    /// before the file exists.
    ///
    /// Both calls are idempotent and self-contained: the trim checks file size
    /// and cuts the file under the bound; load reads the file into the in-memory ring buffer used by the
    /// export UI. Deferring both to the logger's serial queue is safe because the
    /// flush timer and write path don't depend on either having completed (writes
    /// append; reads only matter for the export sheet, which already runs async).
    /// The in-memory entries appearing "after a moment" on first
    /// Settings → More settings → Troubleshooting open is invisible to the user.
    nonisolated private func deferDiskLoad() {
        queue.async { [weak self] in
            self?.logFile.trimIfOverBound()
            self?.loadFromDisk()
        }
    }

    /// Periodic flush timer (only flushes when `persistentLoggingEnabled`).
    private func startFlushTimer() {
        flushTimer = Timer.scheduledTimer(withTimeInterval: Self.flushInterval, repeats: true) { [weak self] _ in
            self?.flushToDisk()
        }
    }

    /// Flush on background / termination so we never lose foreground logs.
    nonisolated private func observeAppLifecycle() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(appWillResignActive),
            name: UIApplication.willResignActiveNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(appWillTerminate),
            name: UIApplication.willTerminateNotification, object: nil
        )
    }

    @objc private func appWillResignActive() {
        flushToDisk()
    }

    @objc private func appWillTerminate() {
        flushToDiskSync()
    }

    // MARK: - Logging

    nonisolated func log(_ message: String, category: String = "App", level: LogLevel = .info) {
        let entry = LogEntry(timestamp: Date(), message: message, category: category, level: level)
        let line = entry.formatted
        pendingLines.withLock { $0.append(line) }
        let startsBatch = pendingEntries.withLock { pending -> Bool in
            pending.append(entry)
            return pending.count == 1
        }
        guard startsBatch else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.recordPendingEntries() }
        }
    }

    /// Main-actor half of `log`: appends everything logged since the last
    /// hop to the in-memory ring buffer, posts the significant-event
    /// notification, and files genuine problems into the user-facing "Recent
    /// Problems" catalog.
    ///
    /// One hop per burst, not one per line. A strap connect or a sync logs
    /// hundreds of lines in a few seconds, and a hop per line would mutate the
    /// observed `entries` array and rescan all of it for week-old lines each
    /// time, main-thread work landing exactly when the Polar SDK's readiness check,
    /// which runs on the main run loop against a ten-second deadline, needs
    /// the thread.
    private func recordPendingEntries() {
        let batch = pendingEntries.withLock { pending -> [LogEntry] in
            defer { pending.removeAll() }
            return pending
        }
        guard !batch.isEmpty else { return }
        appendToRingBuffer(batch)
        if batch.contains(where: { Self.isSignificant(level: $0.level) }) {
            NotificationCenter.default.post(name: DebugLogger.significantLogPosted, object: nil)
        }
        let problems = batch.filter { Self.shouldCatalog(level: $0.level) }
        guard !problems.isEmpty else { return }
        errorCatalog.append(contentsOf: problems)
        if errorCatalog.count > 1000 {
            errorCatalog.removeFirst(errorCatalog.count - 1000)
        }
    }

    /// Keeps a week of entries, capped at `maxMemoryEntries`. The age scan
    /// runs only when the oldest entry has actually aged out.
    private func appendToRingBuffer(_ batch: [LogEntry]) {
        let sevenDaysAgo = Date().addingTimeInterval(-7 * 24 * 60 * 60)
        let cap = Self.maxMemoryEntries
        mutateRingBuffer { buffer in
            Self.append(batch, to: &buffer, droppingOlderThan: sevenDaysAgo, cap: cap)
        }
    }

    /// One ring-buffer step: drop entries older than `cutoff` (only scanned
    /// when the oldest has aged out), append `batch`, keep the newest `cap`.
    nonisolated private static func append(
        _ batch: [LogEntry], to buffer: inout [LogEntry], droppingOlderThan cutoff: Date, cap: Int
    ) {
        if let oldest = buffer.first, oldest.timestamp < cutoff {
            buffer.removeAll { $0.timestamp < cutoff }
        }
        buffer.append(contentsOf: batch)
        if buffer.count > cap {
            buffer.removeFirst(buffer.count - cap)
        }
    }

    /// Applies one change to `entries` and to its lock-backed export copy, so
    /// the two always hold the same lines.
    private func mutateRingBuffer(_ change: @Sendable (inout [LogEntry]) -> Void) {
        change(&entries)
        exportBuffer.withLock { change(&$0) }
    }

    /// Worth waking the Diagnostics badge for: a `.warning` or `.error`
    /// line. The level alone decides; the text is never read for it
    /// (`scripts/check_log_level_markers.sh` keeps a marker from standing in
    /// for a level).
    nonisolated private static func isSignificant(level: LogLevel) -> Bool {
        level >= .warning
    }

    /// Error catalog (user-facing "Recent Problems"): the `.warning` and
    /// `.error` lines, by level alone.
    nonisolated private static func shouldCatalog(level: LogLevel) -> Bool {
        level >= .warning
    }

    // MARK: - Disk I/O

    /// Flush pending lines to disk (async, off main thread)
    nonisolated private func flushToDisk() {
        queue.async { [weak self] in
            self?.flushPendingLines()
        }
    }

    /// Flush synchronously — used during termination and export. Must not be
    /// called on `queue` itself, which would deadlock.
    nonisolated func flushToDiskSync() {
        queue.sync { [weak self] in
            self?.flushPendingLines()
        }
    }

    /// Must be called on `queue`
    ///
    /// Scrub PHI before persisting. The
    /// in-memory ring buffer is debug-only and per-process, but once a
    /// line lands on disk the user can export it (Settings →
    /// Troubleshooting → Export logs) and the file leaves the device.
    /// We must not bake HRV / heart rate / sleep / location values
    /// into a shareable artefact. The scrubber keeps the metric *name* so
    /// the line stays diagnostic ("RMSSD: <redacted>" is still useful
    /// triage), and replaces the *value* and any unit after it with
    /// `<redacted>` so the export carries no PHI.
    nonisolated private func flushPendingLines() {
        let lines = pendingLines.withLock { lines -> [String] in
            defer { lines.removeAll() }
            return lines
        }
        guard !lines.isEmpty, persistentBox.withLock({ $0 }) else { return }
        let batch = lines.map { Self.scrubPHI($0) }.joined(separator: "\n") + "\n"
        guard let data = batch.data(using: .utf8) else { return }
        logFile.write(data)
    }

    // MARK: - Load from disk

    /// Load existing log entries from disk into memory (called once at init)
    nonisolated private func loadFromDisk() {
        guard let content = try? String(contentsOf: logFileURL, encoding: .utf8),
              !content.isEmpty else { return }
        let lines = content.components(separatedBy: "\n").filter { !$0.isEmpty }
        let sevenDaysAgo = Date().addingTimeInterval(-7 * 24 * 60 * 60)
        var parsed = lines.compactMap { Self.parseLogLine($0, notBefore: sevenDaysAgo) }
        // Cap to maxMemoryEntries (keep most recent)
        if parsed.count > Self.maxMemoryEntries {
            parsed = Array(parsed.suffix(Self.maxMemoryEntries))
        }
        let loaded = parsed
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.prependLoaded(loaded) }
        }
    }

    /// Put the lines read from disk in front of the ones logged since launch,
    /// instead of replacing them. A loaded line at or after the first live
    /// entry was already flushed from this run, so it is dropped as a duplicate.
    private func prependLoaded(_ loaded: [LogEntry]) {
        let older = entries.first.map { first in loaded.filter { $0.timestamp < first.timestamp } } ?? loaded
        let cap = Self.maxMemoryEntries
        mutateRingBuffer { buffer in buffer = Array((older + buffer).suffix(cap)) }
    }

    /// Parse one persisted line back into a LogEntry, or nil when it doesn't
    /// have the shape we wrote or is older than `notBefore`.
    /// Format: [YYYY-MM-DD HH:mm:ss.SSS] [Category] [line] message
    /// A line in another format (an older log, a foreign line) parses as nil.
    nonisolated private static func parseLineDate(_ text: String) -> Date? {
        do { return try lineDateStyle.parseStrategy.parse(text) } catch { return nil }
    }

    nonisolated private static func parseLogLine(_ line: String, notBefore: Date) -> LogEntry? {
        // Extract timestamp: first [...] block
        guard line.hasPrefix("["),
              let closeBracket = line.firstIndex(of: "]") else { return nil }
        let dateStr = String(line[line.index(after: line.startIndex) ..< closeBracket])
        guard let date = parseLineDate(dateStr), date > notBefore else { return nil }
        // Extract category: second [...] block
        let afterFirst = line[line.index(after: closeBracket)...]
        guard let openCat = afterFirst.firstIndex(of: "["),
              let closeCat = afterFirst[afterFirst.index(after: openCat)...].firstIndex(of: "]")
        else { return nil }
        let category = String(afterFirst[afterFirst.index(after: openCat) ..< closeCat])
        // Rest is the message
        let message = String(afterFirst[afterFirst.index(after: closeCat)...])
            .trimmingCharacters(in: .whitespaces)
        return LogEntry(timestamp: date, message: message, category: category, level: .info)
    }

    // MARK: - Clear

    /// Everything held, on disk and in memory: the entries, the lines and
    /// entries waiting for the next flush, and the error catalog. Left
    /// behind after "Delete All My Data", the next flush would write the
    /// pending lines into a new log file and Recent Problems would keep
    /// listing pre-wipe messages.
    ///
    /// The file is removed on `queue`, after any flush already running, and
    /// the caller waits for it. True when no log file is left; a failure is
    /// reported through NSLog (logging it here would write to the file being
    /// removed).
    @discardableResult
    func clear() -> Bool {
        mutateRingBuffer { $0.removeAll() }
        errorCatalog.removeAll()
        pendingLines.withLock { $0.removeAll() }
        pendingEntries.withLock { $0.removeAll() }
        return queue.sync { [logFileURL, logFile] in
            defer { logFile.forgetSize() }
            return Self.removeLogFile(at: logFileURL)
        }
    }

    nonisolated private static func removeLogFile(at url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            NSLog("[DebugLogger] removing the log file failed: %@", error.localizedDescription)
            return false
        }
    }

    func clearErrorCatalog() {
        errorCatalog.removeAll()
    }
}

/// Logging function — always buffers in memory; writes to disk only when
/// `persistentLoggingEnabled` is true (always in DEBUG, opt-in in Release).
/// Console print is DEBUG-only.
///
/// Use `level:` to control whether the message appears in the user-facing
/// "Recent Problems" section of Troubleshooting:
///   - `.info` (default) — internal diagnostics, never shown as a "problem"
///   - `.warning` — notable issues worth surfacing to the user
///   - `.error` — failures that need attention
@inline(__always)
func debugLog(
    _ message: @autoclosure () -> String,
    level: DebugLogger.LogLevel = .info,
    file: String = #file,
    line: Int = #line
) {
    let filename = (file as NSString).lastPathComponent
    let category = filename.replacingOccurrences(of: ".swift", with: "")
    let msg = correlationTagged(message())
    #if DEBUG
        print("[\(filename):\(line)] \(msg)")
    #endif
    // Always buffer in DebugLogger (memory). Disk flush only when enabled.
    AppDependencies.current.app.debugLogger.log("[\(line)] \(msg)", category: category, level: level)
}

/// Correlation tag, applied here rather than at the ~1,400 call sites.
/// `LogCorrelation.current` is nil outside a flow — app lifecycle and UI
/// logging — and those lines are left unprefixed rather than carrying a
/// "none" marker that would be noise on the majority of the stream.
@inline(__always)
func correlationTagged(_ raw: String) -> String {
    guard let correlation = LogCorrelation.current else { return raw }
    return "[\(correlation)] \(raw)"
}

/// Names the not-our-fault culprit for `debugLogExternal`. These are
/// conditions the app cannot control — external hardware, the OS, the radio,
/// or a remote service. The `rawValue` is what prints in the log tag.
enum ExternalCause: String {
    case strap          // Polar H10 / Verity Sense hardware + firmware
    case os = "iOS"     // HealthKit lag, AVAudioSession, LaunchServices, share sheet
    case bluetooth      // BLE radio resets / power cycles
    case iCloud         // CloudKit service / schema / account state
    case network        // reachability / remote endpoints
}

/// Log a condition that is **not the app's fault** — external hardware, the
/// OS, Bluetooth, or a remote service. Recorded for diagnostics but framed as
/// an external event, NOT an app error: it logs at `.info` and carries an
/// `[external · <cause>]` tag, so it never lands in the user-facing "Recent
/// Problems" catalog and never reads as something we broke. Do NOT put words
/// like "failed"/"error" in `message` — describe what the external thing did
/// and what we did about it (e.g. "H10 didn't finalize in time — used the live
/// stream instead"). If the app itself is at fault, use `debugLog(…, level:
/// .warning/.error)` instead.
@inline(__always)
func debugLogExternal(
    _ message: @autoclosure () -> String,
    cause: ExternalCause,
    file: String = #file,
    line: Int = #line
) {
    debugLog("[external · \(cause.rawValue)] \(message())", level: .info, file: file, line: line)
}

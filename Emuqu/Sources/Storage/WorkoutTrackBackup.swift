import CoreLocation
import Foundation
import os
import UIKit

/// Append-only persistence of a workout's GPS fixes, per-tick `WorkoutSample`
/// rows, and barometric-altitude samples. Writes incrementally during the
/// recording so a crash mid-workout doesn't lose the minutes of motion
/// already captured.
///
/// Companion to `RawRRBackup`: that one keeps the heart-rate stream;
/// this one keeps everything else `WorkoutAnalyzer.analyze` needs to
/// reconstitute a workout (track for distance + polyline + splits,
/// samples for charts, barometer for elevation). Its streams use the same
/// line format as `RawRRBackup`'s points file (`SealedJSONLines`): each line
/// sealed with `EncryptionManager`, or plain JSON when the key was out of
/// reach, in which case the workout is queued in `PendingEncryptionLedger`
/// (`.workoutTrack`) and `reencryptPendingTracks` seals it later. Files
/// written before the streams were sealed are plain JSON lines and read as
/// they are.
///
/// File layout (per session, in the App Group's `WorkoutBackup/`
/// directory):
///   • `<uuid>_workout_header.json` — sport + start date, written once,
///     plain JSON like `RawRRBackup`'s header.
///   • `<uuid>_workout_track.jsonl` — one `PersistedFix` per line.
///   • `<uuid>_workout_samples.jsonl` — one `WorkoutSample` per line.
///   • `<uuid>_workout_baro.jsonl` — one `PersistedBaro` per line.
///   • `<uuid>_workout_hkhr.jsonl` — one sample `offsetSec` per line, for
///     each row whose heart rate is Apple Watch wrist HR from Apple Health.
///   • `<uuid>_workout_pedometer.jsonl` — one sample `offsetSec` per line,
///     for each row whose distance or pace the iPhone pedometer measured.
///     The header says the rows were marked (`Header.marksPedometerRows`),
///     so a backup without the file marked none.
///   • `<uuid>_workout_sensorfix.jsonl` — one `PersistedFix` per line for
///     every fix Core Location delivered, before any filtering, and
///   • `<uuid>_workout_sensorbaro.jsonl` — one `PersistedBaro` per line for
///     every barometer reading, the climb made while paused kept: the
///     workout's sensor trace (`WorkoutSensorTrace`).
///
/// Discovery scans the directory for `*_workout_header.json` files —
/// no separate index file. Crash-safe: each stream is independent
/// append-only, a torn write only loses the trailing line.
final class WorkoutTrackBackup: @unchecked Sendable {
    // `@unchecked Sendable`: mutable in-memory cursors are protected by
    // `lock`; all on-disk writes go through a single-threaded code path.
    // Same justification as `RawRRBackup`. Lets us call from a background
    // detached task off the main-actor recorder tick.

    /// The key the streams are sealed with.
    let encryption: EncryptionManager

    // MARK: - Public types

    // MARK: - Internal state

    private let directory: URL
    private let fileManager = FileManager.default
    private let lock = NSLock()
    /// The unlock and activation observers (`observeUnlock`).
    private let unlockObservers = NotificationTokens()
    /// Where `observeUnlock` listens: `.default` in the app.
    private let notificationCenter: NotificationCenter
    /// True while a re-seal is queued and has not started, so unlock and
    /// activation arriving together queue one.
    private let resealQueued = OSAllocatedUnfairLock(initialState: false)

    /// Serializes an entire incremental append, and reads against it.
    ///
    /// One lock for the whole append: taking and releasing `lock` several
    /// times across `appendIncremental`, with file I/O in between each pair,
    /// leaves the read-modify-write non-atomic. `WorkoutTicker+CrashBackup` drives it
    /// from `Task.detached` on every 1 Hz tick, and detached tasks are
    /// unordered relative to each other, so two overlapping calls interleave.
    ///
    /// An unlocked `retrieve` concurrent with an append could observe a
    /// half-written JSONL line — which is exactly the moment this file exists
    /// to be readable.
    ///
    /// Both run on this queue, which makes append atomic against append
    /// AND against read. Same shape as `RawRRBackup.appendQueue`.
    private let appendQueue = DispatchQueue(label: "com.emuqu.workouttrackbackup.append", qos: .utility)
    /// Running cursors: number of items already flushed for each stream
    /// of each session. Avoids re-encoding everything on each tick.
    private var trackCursor: [UUID: Int] = [:]
    private var sampleCursor: [UUID: Int] = [:]
    private var baroCursor: [UUID: Int] = [:]
    private var healthKitHRCursor: [UUID: Int] = [:]
    private var pedometerCursor: [UUID: Int] = [:]
    private var pauseCursor: [UUID: Int] = [:]
    private var sensorFixCursor: [UUID: Int] = [:]
    private var sensorBaroCursor: [UUID: Int] = [:]
    /// Key of the last row written for the two streams the recorder trims
    /// past 12 h (`WorkoutSample.offsetSec`, wrist-HR offsets). Once the
    /// oldest rows leave memory, an array index no longer says which rows are
    /// on disk; the key does.
    private var sampleLastKey: [UUID: Int] = [:]
    private var healthKitHRLastKey: [UUID: Int] = [:]
    private var pedometerLastKey: [UUID: Int] = [:]
    /// Set of sessions whose header has been written this app launch.
    /// Header is written exactly once per session — additional calls are
    /// a fast set-membership check, no disk I/O.
    private var headerWritten: Set<UUID> = []

    /// Tags chosen before the workout's header is on disk, written with it,
    /// so no tags file is ever left without a header to recover it by.
    private var pendingEffortTags: [UUID: WorkoutEffortTags] = [:]

    /// A value that is not a finite number (a NaN pace or an infinite
    /// speed, which a sensor can produce) is written as a string, and read
    /// back by the decoder below. With the default `.throw` the row failed to
    /// encode, so a whole tick was missing from the stream.
    private static let nonFiniteStrings = (positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: WorkoutTrackBackup.nonFiniteStrings.positiveInfinity,
            negativeInfinity: WorkoutTrackBackup.nonFiniteStrings.negativeInfinity,
            nan: WorkoutTrackBackup.nonFiniteStrings.nan
        )
        return e
    }()

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        d.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: WorkoutTrackBackup.nonFiniteStrings.positiveInfinity,
            negativeInfinity: WorkoutTrackBackup.nonFiniteStrings.negativeInfinity,
            nan: WorkoutTrackBackup.nonFiniteStrings.nan
        )
        return d
    }()

    // MARK: - Initialization

    /// The app's backup directory, in the shared container.
    static var appDirectory: URL {
        AppConfig.sharedContainerURL().appendingPathComponent("WorkoutBackup", isDirectory: true)
    }

    /// A backup kept in `directory`, sealed with `encryption`, that observes
    /// unlock and activation on `notificationCenter`. The app's is
    /// `WorkoutTrackBackup.shared`; tests use a directory of their own.
    init(directory: URL, notificationCenter: NotificationCenter, encryption: EncryptionManager) {
        self.directory = directory
        self.notificationCenter = notificationCenter
        self.encryption = encryption
        createDirectoryIfNeeded()
        reencryptPendingTracks()
        observeUnlock()
    }

    deinit {
        unlockObservers.removeAll(from: notificationCenter)
    }

    /// Blocks until everything queued on `appendQueue` before the call has
    /// run: the re-seal `init` queues, and any append. For tests that remove
    /// or inspect the folder.
    func waitForQueuedWork() {
        appendQueue.sync {}
    }

    /// Runs `reencryptPendingTracks` once the tracks may be readable.
    private func observeUnlock() {
        unlockObservers.observeProtectedDataMayBeAvailable(on: notificationCenter) { [weak self] in self?.reencryptPendingTracks() }
    }

    /// Created with the class that lets a workout keep writing while the
    /// device is locked. Run at init and again after `purgeAll`, whose
    /// caller may have removed the folder itself.
    private func createDirectoryIfNeeded() {
        guard !fileManager.fileExists(atPath: directory.path) else { return }
        do {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.protectionKey: BackupProtection.appendableClass]
            )
        } catch {
            debugLog("[WorkoutTrackBackup] Failed to create directory: \(error)")
        }
    }
}

// MARK: - File paths

extension WorkoutTrackBackup {
    private func headerURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString)_workout_header.json")
    }

    private func effortTagsURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString)_workout_tags.json") }

    private func trackURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString)_workout_track.jsonl")
    }

    private func samplesURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString)_workout_samples.jsonl")
    }

    private func baroURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString)_workout_baro.jsonl")
    }

    private func healthKitHRURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString)_workout_hkhr.jsonl")
    }

    private func pedometerURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString)_workout_pedometer.jsonl")
    }

    private func pausesURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString)_workout_pauses.jsonl")
    }

    private func sensorFixesURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString)_workout_sensorfix.jsonl")
    }

    private func sensorBaroURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString)_workout_sensorbaro.jsonl")
    }

    /// Every stream file of a session, set-aside copies not included.
    private func streamURLs(_ id: UUID) -> [URL] {
        [trackURL(id), samplesURL(id), baroURL(id), healthKitHRURL(id), pedometerURL(id), pausesURL(id), sensorFixesURL(id), sensorBaroURL(id)]
    }
}

// MARK: - Append API

extension WorkoutTrackBackup {
    // Each call passes the FULL stream so far. The backup tracks how many
    // items it has already written and appends only the new tail. This
    // matches `RawRRBackup.incrementalBackup`'s semantics exactly so the
    // caller doesn't have to maintain a parallel cursor.

    /// Persist any new track/sample/baro records since the last call, and
    /// the offsets of the rows whose heart rate is the wrist HR
    /// (`healthKitHROffsets`) or whose distance or pace the pedometer
    /// measured (`pedometerOffsets`).
    /// Safe to call from any thread — internally synchronizes via `lock`.
    /// All inputs are value types of `Sendable` kinds so this is safe to
    /// invoke from a `Task.detached` off the main-actor recorder tick.
    /// - Returns: `true` if any bytes were written, `false` if everything
    ///   was already persisted (used by the caller to skip downstream
    ///   work).
    @discardableResult
    func appendIncremental(
        sessionId: UUID,
        sport: Sport,
        startDate: Date,
        track: [PersistedFix],
        samples: [WorkoutSample],
        healthKitHROffsets: [Int],
        pedometerOffsets: [Int] = [],
        barometricSamples: [PersistedBaro]
    ) -> Bool {
        appendQueue.sync {
            appendIncrementalSerialized(
                sessionId: sessionId, sport: sport, startDate: startDate,
                track: track, samples: samples, offsets: (healthKitHR: healthKitHROffsets, pedometer: pedometerOffsets),
                barometricSamples: barometricSamples
            )
        }
    }

    /// Body of `appendIncremental`, always run on `appendQueue`.
    private func appendIncrementalSerialized(
        sessionId: UUID,
        sport: Sport,
        startDate: Date,
        track: [PersistedFix],
        samples: [WorkoutSample],
        offsets marked: (healthKitHR: [Int], pedometer: [Int]),
        barometricSamples: [PersistedBaro]
    ) -> Bool {
        lock.lock()
        let needHeader = !headerWritten.contains(sessionId)
        lock.unlock()
        let persisted = offsets(for: sessionId)
        var wroteAnything = needHeader && writeHeader(sessionId: sessionId, sport: sport, startDate: startDate)
        // Each append runs unconditionally — `||` is left-biased, so putting
        // the call first keeps every stream from being short-circuited away.
        wroteAnything = appendStream(track, from: persisted.track, url: trackURL(sessionId), sessionId: sessionId, streamName: "track", cursor: \.trackCursor) || wroteAnything
        wroteAnything = appendOrderedStream(samples, from: persisted.samples, url: samplesURL(sessionId), sessionId: sessionId, streamName: "samples", cursors: (count: \.sampleCursor, lastKey: \.sampleLastKey)) || wroteAnything
        wroteAnything = appendStream(barometricSamples, from: persisted.baro, url: baroURL(sessionId), sessionId: sessionId, streamName: "baro", cursor: \.baroCursor) || wroteAnything
        wroteAnything = appendOrderedStream(marked.healthKitHR, from: persisted.healthKitHR, url: healthKitHRURL(sessionId), sessionId: sessionId, streamName: "hkhr", cursors: (count: \.healthKitHRCursor, lastKey: \.healthKitHRLastKey)) || wroteAnything
        wroteAnything = appendOrderedStream(marked.pedometer, from: persisted.pedometer, url: pedometerURL(sessionId), sessionId: sessionId, streamName: "pedometer", cursors: (count: \.pedometerCursor, lastKey: \.pedometerLastKey)) || wroteAnything
        return wroteAnything
    }

    /// Persist the pause and resume events (`PauseTimeline.events`) not yet
    /// on disk, as the other streams are: the full list each call, the new
    /// tail appended. Without them a recovered workout would count its
    /// paused stretches as moving time and distance. Safe from any thread.
    /// True when every event is on disk: nothing was new, or the new tail
    /// was appended; false when the append failed.
    @discardableResult
    func appendPauses(sessionId: UUID, events: [PauseTimeline.Event]) -> Bool {
        appendQueue.sync {
            lock.lock()
            let cached = pauseCursor[sessionId]
            lock.unlock()
            let offset = cached ?? persistedLineCount(pausesURL(sessionId))
            guard events.count > offset else { return true }
            return appendStream(events, from: offset, url: pausesURL(sessionId), sessionId: sessionId, streamName: "pauses", cursor: \.pauseCursor)
        }
    }

    /// Persist the sensor-trace rows not yet on disk: every delivered fix and
    /// every raw barometer reading, the full lists each call and the new tail
    /// appended, as the other streams are. Written beside the header
    /// `appendIncremental` writes. Safe from any thread.
    @discardableResult
    func appendSensorStreams(sessionId: UUID, fixes: [PersistedFix], barometer: [PersistedBaro]) -> Bool {
        appendQueue.sync {
            lock.lock()
            let cached = (fixes: sensorFixCursor[sessionId], baro: sensorBaroCursor[sessionId])
            lock.unlock()
            let fixOffset = cached.fixes ?? persistedLineCount(sensorFixesURL(sessionId))
            let baroOffset = cached.baro ?? persistedLineCount(sensorBaroURL(sessionId))
            let wroteFixes = appendStream(fixes, from: fixOffset, url: sensorFixesURL(sessionId), sessionId: sessionId, streamName: "sensorfix", cursor: \.sensorFixCursor)
            let wroteBaro = appendStream(barometer, from: baroOffset, url: sensorBaroURL(sessionId), sessionId: sessionId, streamName: "sensorbaro", cursor: \.sensorBaroCursor)
            return wroteFixes || wroteBaro
        }
    }

    /// Items already on disk per stream. The cursors live in memory, so after
    /// a relaunch they are empty; starting them at zero appended every stream
    /// again from the start, and the recovered track and samples held each
    /// row twice. A missing cursor is taken from the lines on disk.
    private func offsets(for sessionId: UUID) -> StreamOffsets<Int> {
        lock.lock()
        let cached = StreamOffsets<Int?>(
            track: trackCursor[sessionId], samples: sampleCursor[sessionId],
            baro: baroCursor[sessionId], healthKitHR: healthKitHRCursor[sessionId], pedometer: pedometerCursor[sessionId]
        )
        lock.unlock()
        return StreamOffsets(
            track: cached.track ?? persistedLineCount(trackURL(sessionId)),
            samples: cached.samples ?? persistedLineCount(samplesURL(sessionId)),
            baro: cached.baro ?? persistedLineCount(baroURL(sessionId)),
            healthKitHR: cached.healthKitHR ?? persistedLineCount(healthKitHRURL(sessionId)),
            pedometer: cached.pedometer ?? persistedLineCount(pedometerURL(sessionId))
        )
    }

    /// One count per stream of a session: the cached cursors (nil when not
    /// yet known this launch) or the items already on disk.
    private struct StreamOffsets<Count> {
        let track: Count
        let samples: Count
        let baro: Count
        let healthKitHR: Count
        let pedometer: Count
    }

    /// Rows in a stream's file and any set-aside copies of it.
    private func persistedLineCount(_ url: URL) -> Int {
        (setAsideFiles(for: url) + [url]).reduce(0) { total, file in
            guard fileManager.fileExists(atPath: file.path),
                  let data = attempt("WorkoutTrackBackup.countLines", { try Data(contentsOf: file) }) else { return total }
            return total + data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
        }
    }

    /// Record how far into a stream we have persisted. Held under `lock`
    /// because the cursors are read from other queues.
    private func advanceCursor(
        _ cursor: ReferenceWritableKeyPath<WorkoutTrackBackup, [UUID: Int]>, sessionId: UUID, to count: Int
    ) {
        lock.lock()
        self[keyPath: cursor][sessionId] = count
        lock.unlock()
    }

    /// Everything past `offset`, appended as JSONL, advancing `cursor` on
    /// success. False when there is nothing new or the write failed — in
    /// either case the cursor stays put so the next tick retries.
    private func appendStream(
        _ items: [some Encodable],
        from offset: Int,
        url: URL,
        sessionId: UUID,
        streamName: String,
        cursor: ReferenceWritableKeyPath<WorkoutTrackBackup, [UUID: Int]>
    ) -> Bool {
        guard items.count > offset else { return false }
        guard appendJSONL(
            url: url, items: Array(items[offset...]), sessionId: sessionId, streamName: streamName
        ) else { return false }
        advanceCursor(cursor, sessionId: sessionId, to: items.count)
        return true
    }

    /// `appendStream` for a stream whose oldest rows the recorder may have
    /// trimmed from memory. The rows to write are those keyed after the last
    /// row written; before any write this launch, the rows past the count on
    /// disk, as `appendStream` does. The count cursor then counts rows on
    /// disk, not an index into `items`.
    private func appendOrderedStream(
        _ items: [some OrderedBackupRow],
        from offset: Int,
        url: URL,
        sessionId: UUID,
        streamName: String,
        cursors: (count: CursorPath, lastKey: CursorPath)
    ) -> Bool {
        lock.lock()
        let lastKey = self[keyPath: cursors.lastKey][sessionId]
        lock.unlock()
        let start = lastKey.map { Self.firstIndex(in: items, after: $0) } ?? offset
        guard let last = items.last, items.count > start else { return false }
        guard appendJSONL(
            url: url, items: Array(items[start...]), sessionId: sessionId, streamName: streamName
        ) else { return false }
        advanceCursor(cursors.count, sessionId: sessionId, to: offset + items.count - start)
        advanceCursor(cursors.lastKey, sessionId: sessionId, to: last.backupOrderKey)
        return true
    }

    private typealias CursorPath = ReferenceWritableKeyPath<WorkoutTrackBackup, [UUID: Int]>

    /// Index of the first row keyed after `key`; `items` rise strictly by
    /// key, and new rows are at the end, so the scan runs from the end.
    static func firstIndex(in items: [some OrderedBackupRow], after key: Int) -> Int {
        var index = items.count
        while index > 0, items[index - 1].backupOrderKey > key {
            index -= 1
        }
        return index
    }

    /// Written with `BackupProtection.appendable` named explicitly, as
    /// `RawRRBackup` writes its header, so it can be written while the device
    /// is locked mid-workout (screen off).
    private func writeHeader(sessionId: UUID, sport: Sport, startDate: Date) -> Bool {
        do {
            let header = Header(sessionId: sessionId, sport: sport, startDate: startDate, createdAt: Date(), marksPedometerRows: true)
            try encoder.encode(header).write(
                to: headerURL(sessionId),
                options: [.atomic, BackupProtection.appendable]
            )
            let pending = lock.withLock {
                headerWritten.insert(sessionId)
                return pendingEffortTags.removeValue(forKey: sessionId)
            }
            if let pending { writeEffortTags(pending, sessionId: sessionId) }
            return true
        } catch {
            debugLog("[WorkoutTrackBackup] Header write failed for \(sessionId.uuidString.prefix(8)): \(error)")
            return false
        }
    }

    /// Append one slice of JSON-encoded items as line-delimited JSON.
    /// Centralised so every stream uses the same append
    /// (`JSONLinesFile.append`, which cuts off a row torn by a kill
    /// mid-write first: the launch count counts only complete rows, so that
    /// row is written again now), the same fall-back-on-corruption logic,
    /// and the same logging.
    /// False, with nothing written, when a row does not encode: the caller's
    /// cursor counts rows on disk, so every row is written or none.
    private func appendJSONL(
        url: URL,
        items: [some Encodable],
        sessionId: UUID,
        streamName: String
    ) -> Bool {
        guard !items.isEmpty, let blob = encodeLines(items, sessionId: sessionId, streamName: streamName) else { return false }
        guard fileManager.fileExists(atPath: url.path) else {
            return write(blob, to: url, sessionId: sessionId, streamName: streamName, label: "initial write")
        }
        switch JSONLinesFile.append(blob, toExisting: url) {
        case .appended:
            return true
        case let .writeFailed(error):
            // Full disk or an I/O error. The cursor stays put and the next
            // tick retries; moving the file aside here would strand
            // everything already written.
            debugLog("[WorkoutTrackBackup] Append to \(url.lastPathComponent) failed: \(error)", level: .warning)
            return false
        case .couldNotOpen:
            return rewriteUnopenable(url, adding: blob, sessionId: sessionId, streamName: streamName)
        }
    }

    /// The bytes may still read even though the handle would not open: rewrite
    /// their complete rows (`JSONLinesFile.completeLines`) with the new slice
    /// rather than setting them aside (atomically, so a kill mid-write leaves
    /// the old file whole). Only a file that won't read either is moved aside
    /// and started fresh.
    /// When the file can be neither read nor moved aside, nothing is written:
    /// a fresh write would replace the rows it still holds. The cursor stays
    /// put and the next tick tries again.
    private func rewriteUnopenable(_ url: URL, adding blob: Data, sessionId: UUID, streamName: String) -> Bool {
        if let existing = attempt("WorkoutTrackBackup.readForRewrite", { try Data(contentsOf: url) }) {
            return write(JSONLinesFile.completeLines(of: existing) + blob, to: url, sessionId: sessionId, streamName: streamName, label: "rewrite fallback")
        }
        guard preserveCorruptedFile(at: url) else { return false }
        return write(blob, to: url, sessionId: sessionId, streamName: streamName, label: "fresh-write fallback")
    }

    /// Keep whatever was already on disk under a `.corrupted` name rather than
    /// overwriting it, so a partially-recoverable stream isn't lost. False when
    /// the move failed and the file is still in place.
    private func preserveCorruptedFile(at url: URL) -> Bool {
        let preserved = url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent + ".corrupted_\(Int(Date().timeIntervalSince1970))")
        return attempt("WorkoutTrackBackup.move") { try fileManager.moveItem(at: url, to: preserved) } != nil
    }

    /// Encode each item on its own line, sealed (`SealedJSONLines`). The
    /// encoder writes non-finite numbers as strings (`nonFiniteStrings`), so
    /// the rows these streams hold always encode; one that still throws is
    /// logged and fails the whole slice (nil) rather than leaving a gap the
    /// cursor would count as written. A slice with a plain line queues the
    /// workout in `PendingEncryptionLedger` before it is written.
    private func encodeLines(_ items: [some Encodable], sessionId: UUID, streamName: String) -> Data? {
        do {
            let encoded = try SealedJSONLines.encode(items, with: encoder, manager: SealedJSONLines.availableManager(encryption))
            if !encoded.allSealed {
                debugLog("[WorkoutTrackBackup] \(streamName) of \(sessionId.uuidString.prefix(8)) written WITHOUT app-layer encryption", level: .error)
                PendingEncryptionLedger.record(sessionId, in: .workoutTrack)
            }
            return encoded.data
        } catch {
            debugLog("[WorkoutTrackBackup] \(streamName) encode failed for \(sessionId.uuidString.prefix(8)): \(error)", level: .error)
            return nil
        }
    }

    /// Atomic, as `RawRRBackup` writes a points file it rewrites: the rewrite
    /// fallback replaces rows already on disk, and a kill or a full disk part
    /// way through a plain write left the stream truncated. Written with
    /// `BackupProtection.appendable`, so the stream can be appended to while
    /// the device is locked.
    private func write(
        _ blob: Data, to url: URL, sessionId: UUID, streamName: String, label: String
    ) -> Bool {
        do {
            try blob.write(to: url, options: [.atomic, BackupProtection.appendable])
            return true
        } catch {
            debugLog("[WorkoutTrackBackup] \(streamName) \(label) failed for \(sessionId.uuidString.prefix(8)): \(error)")
            return false
        }
    }
}

// MARK: - Discovery + retrieval

extension WorkoutTrackBackup {
    /// Every session with any backup file on disk, header or not. Used by
    /// "Delete All My Data": a session whose header write failed still has
    /// its GPS streams.
    private func allSessionIdsOnDisk() -> Set<UUID> {
        let names = attempt("WorkoutTrackBackup.listAll") {
            try fileManager.contentsOfDirectory(atPath: directory.path)
        } ?? []
        return Set(names.compactMap { name in
            name.contains("_workout_") ? UUID(uuidString: String(name.prefix(36))) : nil
        })
    }

    /// Read the persisted streams for a session. Missing streams come
    /// back empty rather than throwing — recovery should still attempt
    /// with whatever's available (e.g. indoor sessions have no track,
    /// pre-iPhone-6 devices have no baro).
    func retrieve(_ sessionId: UUID) -> Recovered? {
        // On `appendQueue` so a recovery read can never observe a
        // half-written JSONL line mid-append.
        appendQueue.sync { retrieveSerialized(sessionId) }
    }

    /// Only the per-second rows and the Apple Health heart-rate offsets, for
    /// a workout still recording whose oldest rows memory let go
    /// (`WorkoutRecorder.fullSampleHistory`): the track and sensor streams,
    /// the bulk of a long workout's backup, are not read. Nil without a
    /// readable header, as `retrieve`.
    func retrieveSamples(_ sessionId: UUID) -> (samples: [WorkoutSample], healthKitHROffsets: [Int])? {
        appendQueue.sync {
            guard fileManager.fileExists(atPath: headerURL(sessionId).path) else { return nil }
            return (
                decodeJSONL(url: samplesURL(sessionId), as: WorkoutSample.self).map(\.finiteValuesOnly),
                decodeJSONL(url: healthKitHRURL(sessionId), as: Int.self)
            )
        }
    }

    /// No header (its write failed) or an unreadable one means no recovery,
    /// since the sport and start live only there; when streams exist anyway
    /// that is logged rather than passed over in silence.
    private func retrieveSerialized(_ sessionId: UUID) -> Recovered? {
        let headerPath = headerURL(sessionId)
        guard fileManager.fileExists(atPath: headerPath.path),
              let headerData = attempt("WorkoutTrackBackup.readHeader", { try Data(contentsOf: headerPath) }),
              let header = attempt("WorkoutTrackBackup.decodeHeader", { try decoder.decode(Header.self, from: headerData) }) else {
            logHeaderlessStreams(sessionId)
            return nil
        }
        return Recovered(
            header: header,
            track: recoveredTrack(sessionId),
            // The archive cannot encode NaN or infinity: a row keeps, those values cleared.
            samples: decodeJSONL(url: samplesURL(sessionId), as: WorkoutSample.self).map(\.finiteValuesOnly),
            healthKitHROffsets: decodeJSONL(url: healthKitHRURL(sessionId), as: Int.self),
            pedometerOffsets: header.marksPedometerRows == true ? decodeJSONL(url: pedometerURL(sessionId), as: Int.self) : nil,
            barometricSamples: decodeJSONL(url: baroURL(sessionId), as: PersistedBaro.self).filter { $0.altitudeMeters.isFinite },
            pauseEvents: decodeJSONL(url: pausesURL(sessionId), as: PauseTimeline.Event.self),
            sensorFixes: decodeJSONL(url: sensorFixesURL(sessionId), as: PersistedFix.self),
            sensorBarometer: decodeJSONL(url: sensorBaroURL(sessionId), as: PersistedBaro.self),
            effortTags: recoveredEffortTags(sessionId)
        )
    }

    /// Nil when none were chosen or the file does not read: the tags are
    /// worth keeping, never worth failing a recovery over.
    private func recoveredEffortTags(_ sessionId: UUID) -> WorkoutEffortTags? {
        let url = effortTagsURL(sessionId)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return attempt("WorkoutTrackBackup.effortTags") { try decoder.decode(WorkoutEffortTags.self, from: Data(contentsOf: url)) }
    }

    /// Keeps the tags chosen for a workout being recorded beside its
    /// streams, so a crash does not lose them; nil removes them. Plain, like
    /// the header, and written with `BackupProtection.appendable` so it can be
    /// written while the device is locked. On `appendQueue`, behind the
    /// appends and before any discard queued after it.
    func recordEffortTags(_ tags: WorkoutEffortTags?, sessionId: UUID) {
        appendQueue.async { [self] in
            guard holdUntilHeader(tags, sessionId: sessionId) else { return }
            if let tags { writeEffortTags(tags, sessionId: sessionId) } else { _ = BackupFiles.remove([effortTagsURL(sessionId)], using: fileManager) }
        }
    }

    /// True when the header is written; otherwise the tags wait for it.
    private func holdUntilHeader(_ tags: WorkoutEffortTags?, sessionId: UUID) -> Bool {
        lock.withLock {
            if !headerWritten.contains(sessionId) { pendingEffortTags[sessionId] = tags }
            return headerWritten.contains(sessionId)
        }
    }

    private func writeEffortTags(_ tags: WorkoutEffortTags, sessionId: UUID) {
        attempt("WorkoutTrackBackup.recordEffortTags") {
            try encoder.encode(tags).write(to: effortTagsURL(sessionId), options: [.atomic, BackupProtection.appendable])
        }
    }

    /// The backed-up fixes as locations, without any whose position or
    /// altitude is not a finite number: the archive cannot encode those, and
    /// a fix without a position is no point on the route.
    private func recoveredTrack(_ sessionId: UUID) -> [CLLocation] {
        decodeJSONL(url: trackURL(sessionId), as: PersistedFix.self)
            .filter { $0.latitude.isFinite && $0.longitude.isFinite && $0.altitude.isFinite }
            .map(\.asCLLocation)
    }

    private func logHeaderlessStreams(_ sessionId: UUID) {
        guard streamURLs(sessionId).contains(where: { fileManager.fileExists(atPath: $0.path) }) else { return }
        debugLog("[WorkoutTrackBackup] \(sessionId.uuidString.prefix(8)) has backup streams but no readable header; not recoverable", level: .warning)
    }

    /// The live stream plus any `.corrupted_*` file an earlier append set
    /// aside, oldest first: those hold the rows from before that append.
    private func decodeJSONL<T: Decodable>(url: URL, as type: T.Type) -> [T] {
        let aside = setAsideFiles(for: url).sorted { $0.lastPathComponent < $1.lastPathComponent }
        return (aside + [url]).flatMap { decodeJSONLFile(url: $0, as: type) }
    }

    private func setAsideFiles(for url: URL) -> [URL] {
        let prefix = url.lastPathComponent + ".corrupted_"
        let names = attempt("WorkoutTrackBackup.listSiblings") {
            try fileManager.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        } ?? []
        return names.filter { $0.hasPrefix(prefix) }.map { url.deletingLastPathComponent().appendingPathComponent($0) }
    }

    /// Each line, sealed or plain, decoded; one that does not decode (a
    /// torn write, or a sealed line whose key is not on this device) is
    /// skipped, and the count logged.
    private func decodeJSONLFile<T: Decodable>(url: URL, as: T.Type) -> [T] {
        guard BackupFiles.isFile(url, using: fileManager),
              let raw = attempt("WorkoutTrackBackup.readStream", { try String(contentsOf: url, encoding: .utf8) }) else { return [] }
        let manager = encryption
        var out: [T] = []
        var skipped = 0
        for line in raw.split(separator: "\n", omittingEmptySubsequences: true) {
            do {
                out.append(try decoder.decode(T.self, from: SealedJSONLines.open(line, with: manager)))
            } catch {
                skipped += 1
            }
        }
        if skipped > 0 {
            debugLog("[WorkoutTrackBackup] Skipped \(skipped) unreadable line(s) in \(url.lastPathComponent)")
        }
        return out
    }

    /// The stream files of a session: its streams and any copies set aside
    /// from them.
    private func streamFiles(of sessionId: UUID) -> [URL] {
        let streams = streamURLs(sessionId)
        return streams + streams.flatMap(setAsideFiles(for:))
    }
}

// MARK: - Re-encryption

extension WorkoutTrackBackup {
    /// Seals, off the caller's thread and behind the appends, the plain lines
    /// of every workout queued in `PendingEncryptionLedger` (`.workoutTrack`).
    /// On `appendQueue`, so a stream being recorded is rewritten only between
    /// appends, never under one. Run at init and on unlock and activation
    /// (`observeUnlock`); a no-op while the key is out of reach. A call while
    /// one is still queued adds nothing; one made while a re-seal runs queues
    /// the next.
    func reencryptPendingTracks() {
        guard resealQueued.setIfClear() else { return }
        appendQueue.async { [self] in
            resealQueued.withLock { $0 = false }
            guard let manager = SealedJSONLines.availableManager(encryption) else { return }
            PendingEncryptionLedger.pending(in: .workoutTrack).forEach { resealStreams(of: $0, with: manager) }
        }
    }

    /// Rewrites each stream file of the workout holding a plain line sealed
    /// (`SealedJSONLines.resealFile`), and takes the workout off the queue
    /// once none holds one. A workout with no stream in this folder stays
    /// queued: its files are elsewhere, or `discard` clears it.
    private func resealStreams(of sessionId: UUID, with manager: EncryptionManager) {
        let files = streamFiles(of: sessionId).filter { BackupFiles.isFile($0, using: fileManager) }
        guard !files.isEmpty else { return }
        do {
            let sealed = try files.map { try SealedJSONLines.resealFile(at: $0, with: manager) }
            if sealed.allSatisfy({ $0 }) { PendingEncryptionLedger.clear(sessionId, in: .workoutTrack) }
        } catch {
            debugLog("[WorkoutTrackBackup] re-encryption deferred for \(sessionId.uuidString.prefix(8)): \(error)", level: .warning)
        }
    }
}

// MARK: - Cleanup

extension WorkoutTrackBackup {
    /// Remove every file for a session. A saved workout's backup goes through
    /// `discard(_:ifCoveredBy:trackReplaced:)`, which checks the archive holds
    /// it first; this one is for a workout the user chose not to keep.
    ///
    /// On `appendQueue`, so an append in flight cannot recreate a stream or
    /// its cursor after the files are gone.
    /// - Returns: false when a file is still on disk (logged).
    @discardableResult
    func discard(_ sessionId: UUID) -> Bool {
        appendQueue.sync { discardSerialized(sessionId) }
    }

    /// `discard`, once `archived` is shown to hold every row the backup holds
    /// (`WorkoutBackupCoverage`): a backup with a row the archive lacks is
    /// the only copy of it and stays on disk, logged. The check and the
    /// removal run together on `appendQueue`, so no append lands between
    /// them. `trackReplaced` when the archived route was put in place of the
    /// recorded one on purpose. True when the backup went.
    @discardableResult
    func discard(_ sessionId: UUID, ifCoveredBy archived: HRVSession, trackReplaced: Bool = false) -> Bool {
        appendQueue.sync {
            let missing = retrieveSerialized(sessionId).map {
                WorkoutBackupCoverage.missingStreams(of: $0, in: archived, trackReplaced: trackReplaced)
            } ?? []
            guard missing.isEmpty else {
                debugLog("[WorkoutTrackBackup] \(sessionId.uuidString.prefix(8)) kept: the archived workout lacks rows of its \(missing.joined(separator: ", "))", level: .error)
                return false
            }
            return discardSerialized(sessionId)
        }
    }

    /// The header goes first: it is what makes a workout recoverable, so a
    /// stream that will not go is left without one, never offered again, and
    /// still found by `purgeAll`. The cursors are forgotten either way; the
    /// workout leaves the re-encryption queue only once every file is gone.
    @discardableResult
    private func discardSerialized(_ sessionId: UUID) -> Bool {
        let leftovers = BackupFiles.remove([headerURL(sessionId), effortTagsURL(sessionId)] + streamFiles(of: sessionId), using: fileManager)
        forgetCursors(of: sessionId)
        guard leftovers.isEmpty else {
            debugLog("[WorkoutTrackBackup] \(leftovers.count) file(s) of \(sessionId.uuidString.prefix(8)) could not be removed", level: .error)
            return false
        }
        PendingEncryptionLedger.clear(sessionId, in: .workoutTrack)
        return true
    }

    private func forgetCursors(of sessionId: UUID) {
        lock.lock()
        trackCursor.removeValue(forKey: sessionId)
        sampleCursor.removeValue(forKey: sessionId)
        baroCursor.removeValue(forKey: sessionId)
        healthKitHRCursor.removeValue(forKey: sessionId)
        pedometerCursor.removeValue(forKey: sessionId)
        pauseCursor.removeValue(forKey: sessionId)
        sensorFixCursor.removeValue(forKey: sessionId)
        sensorBaroCursor.removeValue(forKey: sessionId)
        sampleLastKey.removeValue(forKey: sessionId)
        healthKitHRLastKey.removeValue(forKey: sessionId)
        pedometerLastKey.removeValue(forKey: sessionId)
        headerWritten.remove(sessionId)
        pendingEffortTags.removeValue(forKey: sessionId)
        lock.unlock()
    }

    /// Erase EVERY workout backup (all sessions, every file kind) and reset
    /// the in-memory cursors. Used by "Delete All My Data" — these files hold
    /// raw GPS tracks (precise location), so right-to-erasure requires them to
    /// go. Outside this, a backup is removed only by `discard`, once its
    /// archived workout holds every row or the user let it go; nothing
    /// removes them by age.
    ///
    /// The caller's sweep may already have removed the folder, so there is
    /// nothing left to list: every cursor and header flag is cleared anyway,
    /// or the next workout of a session seen this launch would append past a
    /// count no file holds, and the folder is made again, or every later write
    /// fails until relaunch. On `appendQueue`, like `discard`; a workout
    /// whose files will not all go is logged.
    func purgeAll() {
        appendQueue.sync {
            let kept = allSessionIdsOnDisk().filter { !discardSerialized($0) }
            if !kept.isEmpty {
                debugLog("[WorkoutTrackBackup] purge left files of \(kept.count) workout(s) on disk", level: .error)
            }
            forgetAllCursors()
            createDirectoryIfNeeded()
        }
    }

    /// Every session's cursors and header flags, forgotten under `lock`.
    private func forgetAllCursors() {
        lock.lock()
        trackCursor.removeAll()
        sampleCursor.removeAll()
        baroCursor.removeAll()
        healthKitHRCursor.removeAll()
        pedometerCursor.removeAll()
        pauseCursor.removeAll()
        sensorFixCursor.removeAll()
        sensorBaroCursor.removeAll()
        sampleLastKey.removeAll()
        healthKitHRLastKey.removeAll()
        pedometerLastKey.removeAll()
        headerWritten.removeAll()
        pendingEffortTags.removeAll()
        lock.unlock()
    }
}

/// A backup row whose stream rises strictly by `backupOrderKey`, so the rows
/// still to write can be found by key after the oldest rows were trimmed
/// from memory.
protocol OrderedBackupRow: Encodable {
    var backupOrderKey: Int { get }
}

/// One row per counted second, each at a later `offsetSec`.
extension WorkoutSample: OrderedBackupRow {
    var backupOrderKey: Int { offsetSec }
}

extension WorkoutSample {
    /// The same row with every value that is not a finite number cleared to
    /// nil. The archive's encoder rejects NaN and infinity, so one such value
    /// failed the save of the whole workout; a missing reading loses only
    /// itself.
    var finiteValuesOnly: WorkoutSample {
        WorkoutSample(
            offsetSec: offsetSec, heartRate: heartRate,
            distanceMeters: finiteOrNil(distanceMeters), paceSecPerKm: finiteOrNil(paceSecPerKm),
            cadenceStepsPerMin: finiteOrNil(cadenceStepsPerMin), altitudeMeters: finiteOrNil(altitudeMeters),
            alpha1: finiteOrNil(alpha1), mets: finiteOrNil(mets), powerWatts: powerWatts
        )
    }
}

/// `value` when it is a finite number, else nil.
private func finiteOrNil(_ value: Double?) -> Double? {
    value.flatMap { $0.isFinite ? $0 : nil }
}

/// A wrist-HR or pedometer marker is the `offsetSec` of its row.
extension Int: OrderedBackupRow {
    var backupOrderKey: Int { self }
}

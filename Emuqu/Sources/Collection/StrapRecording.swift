import Foundation

/// A recording taken off the strap's own memory, with the time it began.
///
/// The start is what files the beats correctly: an H10 recording is a flat
/// list of intervals counted from the moment the strap was armed, and that
/// moment is often not the session's start (arming waits for the link) and
/// is sometimes not even the same night (the strap keeps a recording until
/// the next one clears it). Every flow that downloads a recording receives
/// its start with it, so none has to guess one.
struct StrapRecording: Sendable, Equatable {
    let points: [RRPoint]
    /// When the strap began this recording: the H10's id is this app's start
    /// stamp, and a Verity Sense entry carries its own start. Nil for a
    /// recording this app did not file.
    let startedAt: Date?
    /// The Verity Sense recordings the beats came from, as read
    /// (`StrapRecordingFile`). Empty for an H10's.
    var files: [StrapRecordingFile] = []

    /// When the recording ended: its start plus the end of its last beat, on
    /// the real clock (`wallClockMs`) where the beats carry one — an optical
    /// recording's rejected intervals take time but leave no beat — else on
    /// the beat timeline (an H10's, which has no gaps).
    var endedAt: Date? {
        startedAt.map { $0.addingTimeInterval(TimeInterval(Self.endOffsetMs(of: points)) / 1000) }
    }

    private static func endOffsetMs(of points: [RRPoint]) -> Int64 {
        guard let last = points.last else { return 0 }
        return (last.wallClockMs ?? last.t_ms) + Int64(last.rr_ms)
    }

    /// The beats on the clock of a session that started at `sessionStart`.
    ///
    /// A recording armed after the session began counts from its own start,
    /// so its beats move later by the gap; left unshifted they sit that many
    /// seconds early and a merge with the streamed beats keeps both copies of
    /// every beat. `fallbackStart` stands in when the recording carries no
    /// start of its own. A recording that began before the session is left
    /// as it is.
    func points(onClockOf sessionStart: Date, fallbackStart: Date? = nil) -> [RRPoint] {
        guard let start = startedAt ?? fallbackStart else { return points }
        let offsetMs = MillisecondOffset.between(start, and: sessionStart, fallback: 0)
        guard offsetMs > 0 else { return points }
        return points.map { $0.shifted(by: offsetMs) }
    }
}

/// The strap recordings this app has downloaded, and those whose beats it has
/// written to disk, by start time.
///
/// The strap keeps its copy after a download, by design, so "the strap holds
/// a recording" alone cannot tell the Record screen whether anything is
/// missing; without this record it offered the same, already-saved night on
/// every connect. Every download goes through `fetchRecording`, which notes
/// it here. A download is only in memory until the flow that took it writes
/// the beats to a backup or the archive and notes that (`markSaved`): only a
/// saved recording may be cleared from the strap, so an app that dies, or a
/// write that fails, between the two leaves the strap's copy recoverable.
struct StrapDownloadLedger {
    private let defaults: UserDefaults
    private static let startsKey = "strapDownloadedRecordingStarts"
    private static let savedKey = "strapSavedRecordingStarts"
    private static let sinceKey = "strapDownloadLedgerSince"
    /// Enough for weeks of nights and workouts; only the strap's current
    /// recording is ever asked about.
    private static let capacity = 60

    /// The first ledger opened on this install starts the record.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: Self.sinceKey) == nil { defaults.set(Date(), forKey: Self.sinceKey) }
    }

    /// When the record began. Recordings older than this were downloaded or
    /// not without a note of it.
    var since: Date {
        defaults.object(forKey: Self.sinceKey) as? Date ?? .distantPast
    }

    func markDownloaded(recordingStartedAt start: Date) {
        append(Self.key(for: start), to: Self.startsKey)
    }

    func wasDownloaded(recordingStartedAt start: Date) -> Bool {
        starts(under: Self.startsKey).contains(Self.key(for: start))
    }

    /// The recording's beats are on disk, in a backup or an archived session.
    func markSaved(recordingStartedAt start: Date) {
        append(Self.key(for: start), to: Self.savedKey)
    }

    func wasSaved(recordingStartedAt start: Date) -> Bool {
        starts(under: Self.savedKey).contains(Self.key(for: start))
    }

    /// Whether a recording that began between `first` and `last` is marked
    /// saved: the strap's copy of a session that ran then may be cleared.
    /// The two are taken in either order, so a stored end before its start
    /// still spans the time between them.
    func savedRecordingStarted(from first: Date, through last: Date) -> Bool {
        let range = Self.key(for: min(first, last)) ... Self.key(for: max(first, last))
        return starts(under: Self.savedKey).contains { range.contains($0) }
    }

    /// Marks saved every downloaded recording that began at or after `since`:
    /// a session that only has the downloaded beats, not the recording, saves
    /// the one it downloaded for itself (`fetchRecording(recordedSince:)`
    /// takes only a recording that began at or after the session's start).
    func markDownloadsSaved(recordedSince since: Date) {
        let floor = Self.key(for: since)
        for key in starts(under: Self.startsKey) where key >= floor {
            append(key, to: Self.savedKey)
        }
    }

    func predatesRecord(_ start: Date) -> Bool {
        start < since
    }

    private func starts(under key: String) -> [Double] {
        defaults.array(forKey: key) as? [Double] ?? []
    }

    private func append(_ start: Double, to key: String) {
        var starts = starts(under: key)
        guard !starts.contains(start) else { return }
        starts.append(start)
        defaults.set(Array(starts.suffix(Self.capacity)), forKey: key)
    }

    /// Whole seconds: the H10's id holds no more, and the same recording read
    /// twice must give the same key.
    private static func key(for start: Date) -> Double {
        start.timeIntervalSince1970.rounded(.down)
    }
}

/// A Verity Sense recording on the saved record: the bytes the sensor listed
/// for it, the samples the SDK's parse of it returned, the beats the app took
/// from them, and the beats the copy written to disk held.
struct VeritySavedRecording: Sendable, Equatable {
    let listedBytes: UInt
    let parsedSamples: Int
    let parsedBeats: Int
    let savedBeats: Int

    /// Whether the clear may delete the recording while the sensor lists
    /// `listed` bytes for it: listed unchanged, the parse gave samples and
    /// beats, and the copy on disk holds every one of those beats.
    func mayClear(listed: UInt) -> Bool {
        listed == listedBytes && parsedSamples > 0 && parsedBeats > 0 && savedBeats == parsedBeats
    }

    fileprivate var stored: [Int] {
        [Int(listedBytes), parsedSamples, parsedBeats, savedBeats]
    }

    fileprivate init(listedBytes: UInt, parsedSamples: Int, parsedBeats: Int, savedBeats: Int) {
        self.listedBytes = listedBytes
        self.parsedSamples = parsedSamples
        self.parsedBeats = parsedBeats
        self.savedBeats = savedBeats
    }

    fileprivate init?(stored: [Int]) {
        guard stored.count == 4, stored[0] >= 0 else { return nil }
        self.init(listedBytes: UInt(stored[0]), parsedSamples: stored[1], parsedBeats: stored[2], savedBeats: stored[3])
    }
}

/// The Verity Sense recordings this app holds on disk, per sensor, by the
/// SDK's recording key.
///
/// `saved` is written only when a copy of a read reaches disk (`markWritten`,
/// called from `StrapRecordingCoordinator.noteSaved`), with the beats that
/// copy held. The automatic clear before a new recording deletes only a
/// recording whose saved entry says the parse gave samples and the copy
/// holds every beat taken from them (`VeritySavedRecording.mayClear`), while
/// the sensor lists it at the same bytes. `held` holds recordings that must
/// stay on the sensor: a parse with no samples, a copy that held fewer beats,
/// or one the older record by start time calls saved (`StrapDownloadLedger`)
/// that this record cannot confirm. They are not read again while the
/// sensor lists them unchanged, so each arming does not file them again,
/// and the clear never deletes them. `armingListing` is what the sensor
/// listed just before its recording began (`armedRecordingKeys`).
struct VerityRecordingLedger {
    private let defaults: UserDefaults
    private static let savedKey = "verityRecordingsSavedBySamples"
    private static let heldKey = "verityRecordingsHeldByKey"
    private static let armingKey = "verityRecordingsListedAtArming"
    /// Enough for weeks of nights on one sensor; only what the sensor lists
    /// now is ever asked about.
    private static let capacityPerSensor = 60

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Notes the files of a copy written to disk that held `beatsWritten`
    /// beats: saved when that is every beat the files' parses gave, held
    /// otherwise.
    func markWritten(_ files: [StrapRecordingFile], beatsWritten: Int) {
        let complete = beatsWritten == files.reduce(0) { $0 + $1.beatCount }
        for file in files {
            markFile(file, savedBeats: complete ? file.beatCount : 0)
        }
    }

    private func markFile(_ file: StrapRecordingFile, savedBeats: Int) {
        let entry = VeritySavedRecording(
            listedBytes: file.listedBytes, parsedSamples: file.parsedSamples, parsedBeats: file.beatCount, savedBeats: savedBeats
        )
        guard entry.mayClear(listed: file.listedBytes) else {
            debugLog("[PolarManager] Verity recording \(file.key): \(file.parsedSamples) samples parsed, \(file.beatCount) beats, \(savedBeats) on disk; it stays on the sensor", level: .warning)
            return markHeld(deviceId: file.deviceId, key: file.key, listedBytes: file.listedBytes)
        }
        updateSaved(deviceId: file.deviceId) { $0[file.key] = entry.stored }
        updateHeld(deviceId: file.deviceId) { $0[file.key] = nil }
    }

    /// Keeps a recording on the sensor and out of the next reads while it
    /// lists `listedBytes`.
    func markHeld(deviceId: String, key: String, listedBytes: UInt) {
        updateHeld(deviceId: deviceId) { $0[key] = Int(listedBytes) }
    }

    /// The saved record of one sensor, by recording key.
    func saved(deviceId: String) -> [String: VeritySavedRecording] {
        let rows = (defaults.dictionary(forKey: Self.savedKey)?[deviceId] as? [String: [Int]]) ?? [:]
        return rows.compactMapValues(VeritySavedRecording.init(stored:))
    }

    /// Whether the recording is on disk, saved or held, at exactly these bytes.
    func isOnDisk(deviceId: String, key: String, listedBytes: UInt) -> Bool {
        saved(deviceId: deviceId)[key]?.listedBytes == listedBytes
            || held(deviceId: deviceId)[key] == Int(listedBytes)
    }

    /// Drops a recording deleted from the sensor.
    func forget(deviceId: String, key: String) {
        updateSaved(deviceId: deviceId) { $0[key] = nil }
    }

    /// Stores what the sensor listed just before its recording began; nil
    /// removes it, so a listing that failed never leaves an older one behind.
    func storeArmingListing(deviceId: String, keys: Set<String>?) {
        var all = defaults.dictionary(forKey: Self.armingKey) ?? [:]
        all[deviceId] = keys.map { Array($0) }
        defaults.set(all, forKey: Self.armingKey)
    }

    func armingListing(deviceId: String) -> Set<String>? {
        (defaults.dictionary(forKey: Self.armingKey)?[deviceId] as? [String]).map(Set.init)
    }

    private func held(deviceId: String) -> [String: Int] {
        (defaults.dictionary(forKey: Self.heldKey)?[deviceId] as? [String: Int]) ?? [:]
    }

    private func updateSaved(deviceId: String, _ change: (inout [String: [Int]]) -> Void) {
        var all = defaults.dictionary(forKey: Self.savedKey) ?? [:]
        var rows = saved(deviceId: deviceId).mapValues(\.stored)
        change(&rows)
        all[deviceId] = Self.newest(rows)
        defaults.set(all, forKey: Self.savedKey)
    }

    private func updateHeld(deviceId: String, _ change: (inout [String: Int]) -> Void) {
        var all = defaults.dictionary(forKey: Self.heldKey) ?? [:]
        var rows = held(deviceId: deviceId)
        change(&rows)
        all[deviceId] = Self.newest(rows)
        defaults.set(all, forKey: Self.heldKey)
    }

    /// The `capacityPerSensor` entries with the latest keys: a key is the
    /// recording's path, which begins with its date, so the latest key is
    /// the newest recording.
    private static func newest<Value>(_ rows: [String: Value]) -> [String: Value] {
        let kept = Set(rows.keys.sorted().suffix(capacityPerSensor))
        return rows.filter { kept.contains($0.key) }
    }
}

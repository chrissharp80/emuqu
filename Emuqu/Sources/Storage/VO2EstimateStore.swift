import Foundation
import os

/// Everything needed to reproduce the estimate, kept apart from the session
/// archive in its own sealed file with a format number (sections 15, 18.4).
struct VO2StoredEstimate: Codable, Equatable, Sendable {
    static let currentFormat = 7
    /// Format 2 lacks only each catalog entry's sport, which decodes as nil
    /// and is filled in when the workout is next read. Formats 2 and 3 kept
    /// the day a workout was last read inside its fingerprint; it is split
    /// out on load (`VO2CatalogEntry.splittingCheckedDay`), so the first
    /// refresh after the update replays nothing. Before format 6 an app
    /// workout that stored no fix times was left out, and one whose altitude
    /// failed a yes-or-no check; its fixes are now placed on its per-second
    /// samples (`VO2ArchiveTrack.locatedFixes`) and its altitude graded
    /// (`VO2ArchiveTrack.altitudeGradeSD`), so those left out for their track
    /// or altitude are read again. Before format 7 an app workout did not
    /// keep where its heights came from (`VO2HeightSource`), which the height
    /// map needs (section 18.3), so every app workout is read again; one
    /// read as before starts no replay.
    static let readableFormats = 2 ... currentFormat

    var format = Self.currentFormat
    var parameterSet = VO2State.parameterSet
    var state: VO2State
    var checkpoints: [VO2Checkpoint]
    var records: [VO2WorkoutRecord]
    var trend: [VO2TrendReading]
    /// The last workout or event processed, so a batch carries on after it.
    var processedThrough: Date
    /// The inputs the run was built from, to find the earliest change (section 11).
    var person: VO2Person
    var anchors: [VO2Anchor]
    var waitingWorkoutIDs: [String]
    /// Each candidate workout's summary, kept so an unchanged workout is not
    /// read again to find its duplicates.
    var catalog: [VO2CatalogEntry]
    /// Each overnight recording's low, by session, kept so a night is not
    /// decrypted again until it changes.
    var nightLows: [String: VO2NightLow]
}

/// An overnight recording's lowest heart rate, with the archive fingerprint
/// it was read under.
struct VO2NightLow: Codable, Equatable, Sendable {
    var date: Date
    var fingerprint: String
    var lowest: Double?
}

/// One day of what was shown. It cannot be rebuilt, so it has its own file.
struct VO2DailyLogEntry: Codable, Equatable, Sendable {
    var day: Date
    var value: VO2DisplayValue
}

/// Reads and writes the estimate's two files under Application Support,
/// sealed with the app's key and written atomically, so an interrupted save
/// leaves the last good state.
///
/// Every write carries the generation it was computed for and runs under the
/// same lock as `deleteAll`, which moves the generation on. A compute still
/// running when "Delete All My Data" clears the files can therefore never
/// write them back, from any thread.
/// How a compute starts: from a stored estimate, from no estimate ever
/// saved, or rebuilding one that is saved but did not load (another
/// parameter set, a format it cannot read, a damaged file). A rebuild keeps
/// the last day the daily log holds, the last day an earlier compute ran.
enum VO2EstimateRead: Equatable, Sendable {
    case continuing
    case firstLaunch
    case rebuild(lastLoggedDay: Date?)

    init(stored: VO2StoredEstimate?, store: VO2EstimateStore) {
        if stored != nil {
            self = .continuing
        } else if store.hasSavedEstimate {
            self = .rebuild(lastLoggedDay: store.loadLog().last?.day)
        } else {
            self = .firstLaunch
        }
    }
}

struct VO2EstimateStore: Sendable {
    let directory: URL
    let seal: JSONFileSeal
    private let gate = OSAllocatedUnfairLock(initialState: 0)

    static let estimateFile = "VO2MaxEstimate.json"
    static let logFile = "VO2MaxDailyLog.json"
    static let heightsFile = "VO2StreetHeights.json"

    init(directory: URL, seal: JSONFileSeal) {
        self.directory = directory
        self.seal = seal
    }

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    }

    var estimateURL: URL { directory.appendingPathComponent(Self.estimateFile) }

    /// True when an estimate file is saved, readable or not.
    var hasSavedEstimate: Bool { FileManager.default.fileExists(atPath: estimateURL.path) }
    var logURL: URL { directory.appendingPathComponent(Self.logFile) }
    var heightsURL: URL { directory.appendingPathComponent(Self.heightsFile) }

    /// The generation a compute starting now writes under.
    var generation: Int { gate.withLock { $0 } }

    /// The stored estimate, or nil when it is missing, unreadable, of a format
    /// it cannot read or another parameter set; the caller then rebuilds from
    /// workouts. An older readable format comes back as the current one.
    func load() -> VO2StoredEstimate? {
        guard let data = FileManager.default.contents(atPath: estimateURL.path) else { return nil }
        let stored = attempt("vo2Estimate.load") { try seal.openJSON(VO2StoredEstimate.self, from: data, with: JSONDecoder()) }
        guard var stored, VO2StoredEstimate.readableFormats.contains(stored.format), stored.parameterSet == VO2State.parameterSet else { return nil }
        if stored.format < 4 { stored.catalog = stored.catalog.map { $0.splittingCheckedDay() } }
        if stored.format < 6 { stored.catalog.removeAll(where: \.isAppTrackLeftOut) }
        if stored.format < 7 { stored.catalog = stored.catalog.map { $0.isAppWorkout ? $0.dueForReading() : $0 } }
        stored.format = VO2StoredEstimate.currentFormat
        return stored
    }

    /// False when the generation has moved on and nothing was written.
    @discardableResult
    func save(_ estimate: VO2StoredEstimate, generation: Int) throws -> Bool {
        try writeIfCurrent(estimate, to: estimateURL, generation: generation)
    }

    /// The height map (section 18.3), or an empty one when it is missing or
    /// unreadable; it is rebuilt from the workouts.
    func loadHeights() -> VO2StreetHeights {
        guard let data = FileManager.default.contents(atPath: heightsURL.path) else { return VO2StreetHeights() }
        return attempt("vo2Estimate.loadHeights") { try seal.openJSON(VO2StreetHeights.self, from: data, with: JSONDecoder()) } ?? VO2StreetHeights()
    }

    @discardableResult
    func saveHeights(_ heights: VO2StreetHeights, generation: Int) throws -> Bool {
        try writeIfCurrent(heights, to: heightsURL, generation: generation)
    }

    func loadLog() -> [VO2DailyLogEntry] {
        guard let data = FileManager.default.contents(atPath: logURL.path) else { return [] }
        return attempt("vo2Estimate.loadLog") { try seal.openJSON([VO2DailyLogEntry].self, from: data, with: JSONDecoder()) } ?? []
    }

    /// Adds today's value once a day; a day already logged keeps what was shown.
    func appendToLog(_ entry: VO2DailyLogEntry, calendar: Calendar, generation: Int) throws {
        var log = loadLog()
        guard !log.contains(where: { calendar.isDate($0.day, inSameDayAs: entry.day) }) else { return }
        log.append(entry)
        try writeIfCurrent(log, to: logURL, generation: generation)
    }

    /// Deleting the estimate leaves the daily log alone.
    func deleteEstimate() throws {
        let url = estimateURL
        try gate.withLock { generation in
            generation += 1
            try Self.removeIfPresent(url)
        }
    }

    /// "Delete All My Data": every file, and any write still on its way.
    func deleteAll() throws {
        let urls = [estimateURL, logURL, heightsURL]
        try gate.withLock { generation in
            generation += 1
            try urls.forEach(Self.removeIfPresent)
        }
    }

    private static func removeIfPresent(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    @discardableResult
    private func writeIfCurrent(_ value: some Encodable, to url: URL, generation: Int) throws -> Bool {
        let sealed = try seal.sealJSON(value, with: JSONEncoder())
        let directory = directory
        return try gate.withLock { current in
            guard current == generation else { return false }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try sealed.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        }
    }
}

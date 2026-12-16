import Foundation
import os

/// Everything needed to reproduce the estimate, kept apart from the session
/// archive in its own sealed file with a format number (sections 15, 18.4).
struct VO2StoredEstimate: Codable, Equatable, Sendable {
    static let currentFormat = 3
    /// Format 2 lacks only each catalog entry's sport, which decodes as nil
    /// and is filled in when the workout is next read.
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
struct VO2EstimateStore: Sendable {
    let directory: URL
    let seal: JSONFileSeal
    private let gate = OSAllocatedUnfairLock(initialState: 0)

    static let estimateFile = "VO2MaxEstimate.json"
    static let logFile = "VO2MaxDailyLog.json"

    init(directory: URL, seal: JSONFileSeal) {
        self.directory = directory
        self.seal = seal
    }

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    }

    var estimateURL: URL { directory.appendingPathComponent(Self.estimateFile) }
    var logURL: URL { directory.appendingPathComponent(Self.logFile) }

    /// The generation a compute starting now writes under.
    var generation: Int { gate.withLock { $0 } }

    /// The stored estimate, or nil when it is missing, unreadable, of a format
    /// it cannot read or another parameter set; the caller then rebuilds from
    /// workouts. An older readable format comes back as the current one.
    func load() -> VO2StoredEstimate? {
        guard let data = FileManager.default.contents(atPath: estimateURL.path) else { return nil }
        let stored = attempt("vo2Estimate.load") { try seal.openJSON(VO2StoredEstimate.self, from: data, with: JSONDecoder()) }
        guard var stored, VO2StoredEstimate.readableFormats.contains(stored.format), stored.parameterSet == VO2State.parameterSet else { return nil }
        stored.format = VO2StoredEstimate.currentFormat
        return stored
    }

    /// False when the generation has moved on and nothing was written.
    @discardableResult
    func save(_ estimate: VO2StoredEstimate, generation: Int) throws -> Bool {
        try writeIfCurrent(estimate, to: estimateURL, generation: generation)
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

    /// "Delete All My Data": both files, and any write still on its way.
    func deleteAll() throws {
        let urls = [estimateURL, logURL]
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

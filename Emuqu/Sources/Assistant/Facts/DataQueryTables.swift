import Foundation

/// What the night and workout rows need from the user's settings, read once
/// before a query runs.
struct DataQuerySettings: Sendable {
    /// The user's age on a recording's night, as its row is written for the
    /// provider asking (`FactArchive.ageOnNight`).
    let ageOnNight: @Sendable (HRVSession) -> Int?
    let typicalSleepHours: Double
    let ftp: TrainingLoadPrecedence.FTPAnchors
}

/// One `data_query` table: its columns, the recordings it reads and the rows
/// one recording gives. Every row comes from the archive's session files,
/// read for the query that asks for it.
struct DataQueryTable: Sendable {
    /// Where a table's rows are built.
    enum Source: Sendable {
        /// On the main actor, before the query runs, from the record builders
        /// Flo's other tools use (one row per recording); those builders are
        /// main-actor isolated, as `analyze_data` already runs them.
        case prepared(@MainActor @Sendable (HRVSession, DataQuerySettings) -> [[DataQueryCell]])
        /// On the query's own thread, one recording at a time, as SQLite
        /// steps through the table (thousands of rows per recording).
        /// `readsBeats` says whether rows need the beats, which only the full
        /// read loads (`SessionArchive.retrieve`).
        case streamed(readsBeats: Bool, rows: @Sendable (HRVSession) -> [[DataQueryCell]])
    }

    let name: String
    let columns: [String]
    let sessionTypes: Set<SessionType>
    let source: Source

    /// Every table, in the order the tool description lists them.
    static let all: [DataQueryTable] = [nights, workouts, beats, workoutSamples]

    /// The columns every table starts with: which recording, the local day
    /// it is filed under (an overnight under the day its midpoint falls in,
    /// as every screen files it) and its kind.
    static let identityColumns = ["session_id", "day", "session_type"]

    /// The `day` index of `identityColumns`, the column queries filter on.
    static let dayColumn = 1
}

// MARK: - nights

extension DataQueryTable {
    /// One row per overnight, nap or quick reading: the HRV, sleep, vitals and
    /// recovery records Flo's other tools return for it, merged.
    static let nights = DataQueryTable(
        name: "nights",
        columns: identityColumns + ["reliable", "tags"] + nightRecordColumns,
        sessionTypes: [.overnight, .nap, .quick],
        source: .prepared { session, settings in [nightRow(session, settings: settings)] }
    )

    private static let nightRecordColumns: [String] = uniqueColumns(
        RecordFields.hrv + RecordFields.sleep + RecordFields.vitals + RecordFields.recovery,
        excluding: Set(identityColumns + ["reliable", "tags", "date"])
    )

    @MainActor
    private static func nightRow(_ session: HRVSession, settings: DataQuerySettings) -> [DataQueryCell] {
        let records = [
            HRVNamespace.hrvRecord(for: session),
            SleepNamespace.sleepRecord(for: session, userAge: settings.ageOnNight(session), typicalSleepHours: settings.typicalSleepHours),
            VitalsNamespace.vitalsRecord(for: session),
            RecoveryNamespace.scoreRecord(for: session)
        ]
        let merged = mergedFields(records)
        let lead: [DataQueryCell] = identityCells(session) + [
            .integer(session.isReliableForHRVAggregates ? 1 : 0),
            DataQueryCell.cell(from: .list(session.tags.map { .string($0.name) }))
        ]
        return lead + nightRecordColumns.map { merged[$0].map(DataQueryCell.cell(from:)) ?? .null }
    }
}

// MARK: - workouts

extension DataQueryTable {
    /// One row per workout: the record `list_workouts` returns for it.
    static let workouts = DataQueryTable(
        name: "workouts",
        columns: identityColumns + workoutRecordColumns,
        sessionTypes: [.workout],
        source: .prepared { session, settings in
            let fields = mergedFields([SessionNamespace.fullRecord(for: session, ftp: settings.ftp)])
            return [identityCells(session) + workoutRecordColumns.map { fields[$0].map(DataQueryCell.cell(from:)) ?? .null }]
        }
    )

    private static let workoutRecordColumns: [String] = uniqueColumns(
        SessionNamespace.workoutRecordFields,
        excluding: Set(identityColumns + ["id", "date"])
    )
}

// MARK: - beats

extension DataQueryTable {
    /// One row per recorded beat of every recording, workouts included.
    static let beats = DataQueryTable(
        name: "beats",
        columns: identityColumns + ["time", "t_ms", "rr_ms", "hr_bpm", "is_artifact"],
        sessionTypes: Set(SessionType.allCases),
        source: .streamed(readsBeats: true) { session in beatRows(session) }
    )

    private static func beatRows(_ session: HRVSession) -> [[DataQueryCell]] {
        guard let series = session.rrSeries else { return [] }
        let identity = identityCells(session)
        let flags = session.artifactFlags ?? []
        let formatter = DataQueryCell.localTimeFormatter()
        return series.points.enumerated().map { index, point in
            let time = DataQueryCell.localTime(series.wallClockTime(forTMs: point.t_ms), formatter: formatter)
            let isArtifact = index < flags.count && flags[index].isArtifact
            return identity + [
                .text(time), .integer(point.t_ms), .integer(Int64(point.rr_ms)),
                point.rr_ms > 0 ? .real(60_000 / Double(point.rr_ms)) : .null, .integer(isArtifact ? 1 : 0)
            ]
        }
    }
}

// MARK: - workout_samples

extension DataQueryTable {
    /// One row per second-by-second sample the workout recorder saved.
    static let workoutSamples = DataQueryTable(
        name: "workout_samples",
        columns: identityColumns + [
            "sport", "time", "offset_sec", "hr_bpm", "distance_m", "pace_sec_per_km", "cadence_spm", "altitude_m", "alpha1", "mets", "power_w"
        ],
        sessionTypes: [.workout],
        source: .streamed(readsBeats: false) { session in sampleRows(session) }
    )

    private static func sampleRows(_ session: HRVSession) -> [[DataQueryCell]] {
        guard let metadata = session.workoutMetadata, let samples = metadata.samples else { return [] }
        let lead = identityCells(session) + [.text(metadata.sport.rawValue)]
        let formatter = DataQueryCell.localTimeFormatter()
        return samples.map { sample in
            let time = DataQueryCell.localTime(session.startDate.addingTimeInterval(Double(sample.offsetSec)), formatter: formatter)
            return lead + [.text(time), .integer(Int64(sample.offsetSec))] + sampleMeasureCells(sample)
        }
    }

    private static func sampleMeasureCells(_ sample: WorkoutSample) -> [DataQueryCell] {
        [
            optionalCell(sample.heartRate.map(Double.init)), optionalCell(sample.distanceMeters), optionalCell(sample.paceSecPerKm),
            optionalCell(sample.cadenceStepsPerMin), optionalCell(sample.altitudeMeters), optionalCell(sample.alpha1),
            optionalCell(sample.mets), optionalCell(sample.powerWatts.map(Double.init))
        ]
    }
}

// MARK: - Shared row parts

extension DataQueryTable {
    /// The session's id, the local day it is filed under and its kind.
    static func identityCells(_ session: HRVSession) -> [DataQueryCell] {
        [.text(session.id.uuidString), .text(filedDay(session)), .text(session.sessionType.rawValue)]
    }

    /// The local day a recording is filed under: a workout's start day; any
    /// other recording's midpoint day, as `OvernightArchive.labeled` files it.
    static func filedDay(_ session: HRVSession) -> String {
        filedDay(start: session.startDate, end: session.endDate, type: session.sessionType)
    }

    static func filedDay(start: Date, end: Date?, type: SessionType) -> String {
        let finish = max(end ?? start, start)
        let midpoint = start.addingTimeInterval(finish.timeIntervalSince(start) / 2)
        return FactLocalDay.formatter().string(from: type == .workout ? start : midpoint)
    }

    /// The records' fields in one dictionary; the first record to name a field wins.
    static func mergedFields(_ records: [FactValue]) -> [String: FactValue] {
        records.reduce(into: [:]) { merged, record in
            guard case let .record(fields) = record else { return }
            merged.merge(fields) { first, _ in first }
        }
    }

    /// `names` in order without repeats, leaving out `excluded`.
    static func uniqueColumns(_ names: [String], excluding excluded: Set<String>) -> [String] {
        var seen = excluded
        return names.filter { seen.insert($0).inserted }
    }

    private static func optionalCell(_ value: Double?) -> DataQueryCell {
        value.flatMap { $0.isFinite ? DataQueryCell.real($0) : nil } ?? .null
    }
}

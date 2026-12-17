import Foundation

/// One week of the estimate as it was shown then: the median and its range
/// by the display rule of section 13.
struct VO2HistoryPoint: Equatable, Sendable {
    var date: Date
    var vo2max: Double
    var lower: Double
    var upper: Double
}

/// One processed workout as the detail view lists it.
struct VO2WorkoutRow: Equatable, Sendable, Identifiable {
    var id: String
    var date: Date
    var sport: Sport?
    var outcome: VO2WorkoutOutcome
    var usefulMinutes: Double
    /// The estimate after it; nil for a workout left out before the engine
    /// read it (indoors, no altitude).
    var vo2maxAfter: Double?
    /// `vo2maxAfter` less the estimate just before it. In a record stored
    /// before that was kept, a workout not used moved nothing (only a used
    /// workout changes the estimate's value), and a used one falls back to
    /// the previous workout's value, or the starting value for the first.
    var change: Double?
    /// The app's own recording, which has a summary to open; nil for an
    /// Apple Health workout.
    var sessionID: UUID?

    var isUsed: Bool { outcome == .used }
}

/// What the detail view shows of how the estimate got to today's number.
struct VO2Explanation: Equatable, Sendable {
    var history: [VO2HistoryPoint]
    /// Newest first.
    var workouts: [VO2WorkoutRow]
    var start: VO2StartSummary?
}

extension VO2MaxCoordinator {
    /// Built from the stored estimate only: the engine's weekly checkpoints,
    /// its records, the catalog's left-out workouts and its start.
    nonisolated static func explanation(_ estimate: VO2StoredEstimate, start: VO2StartSummary?, now: Date, calendar: Calendar) -> VO2Explanation {
        var history = estimate.checkpoints.map { point(VO2Display.value($0.state, on: $0.weekStart, calendar: calendar, onMedication: false), on: $0.weekStart) }
        if history.last.map({ $0.date < now }) ?? true {
            history.append(point(VO2Display.value(estimate.state, on: now, calendar: calendar, onMedication: false), on: now))
        }
        return VO2Explanation(history: history, workouts: rows(estimate, startValue: start?.afterTest ?? start?.vo2max), start: start)
    }

    nonisolated static func point(_ value: VO2DisplayValue, on date: Date) -> VO2HistoryPoint {
        VO2HistoryPoint(date: date, vo2max: value.vo2max, lower: value.lower, upper: value.upper)
    }

    /// Every record with its change from the one before, and every workout
    /// left out before the engine, newest first.
    nonisolated static func rows(_ estimate: VO2StoredEstimate, startValue: Double?) -> [VO2WorkoutRow] {
        let entries = Dictionary(estimate.catalog.filter(\.isUsable).map { ($0.summary.id, $0) }, uniquingKeysWith: { first, _ in first })
        var previous = startValue
        var rows: [VO2WorkoutRow] = []
        for record in estimate.records.sorted(by: { $0.date < $1.date }) {
            let entry = entries[record.id]
            rows.append(VO2WorkoutRow(
                id: record.id, date: record.date, sport: entry?.sport, outcome: record.outcome, usefulMinutes: record.usefulMinutes,
                vo2maxAfter: record.vo2maxAfter, change: (record.vo2maxBefore ?? (record.outcome == .used ? previous : record.vo2maxAfter)).map { record.vo2maxAfter - $0 }, sessionID: entry.flatMap { sessionID($0.source) }
            ))
            previous = record.vo2maxAfter
        }
        rows += estimate.catalog.compactMap { entry in
            entry.notUsedReason.map { reason in
                VO2WorkoutRow(
                    id: rowID(entry.source), date: entry.summary.start, sport: entry.sport, outcome: .notUsed(reason), usefulMinutes: 0,
                    vo2maxAfter: nil, change: nil, sessionID: sessionID(entry.source)
                )
            }
        }
        return rows.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    nonisolated static func sessionID(_ source: VO2WorkoutSource) -> UUID? {
        if case let .archive(id) = source { return id }
        return nil
    }

    nonisolated static func rowID(_ source: VO2WorkoutSource) -> String {
        switch source {
        case let .archive(id), let .health(id): id.uuidString
        }
    }

    /// The start as the engine builds it from what was gathered.
    func startSummary(_ gathered: VO2Gathered) -> VO2StartSummary? {
        VO2Engine(history: gathered.history, calendar: calendar) { _ in nil }.startSummary()
    }

    /// The listed workout recorded in this app as `sessionID`, from the
    /// estimate on the card; nil before it is ready or when the workout was
    /// not one the estimate reads.
    func workoutRow(sessionID: UUID) -> VO2WorkoutRow? {
        guard case let .ready(readout) = status else { return nil }
        return readout.explanation.workouts.first { $0.sessionID == sessionID }
    }
}

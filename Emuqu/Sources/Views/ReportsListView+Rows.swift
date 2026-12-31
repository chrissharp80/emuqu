import Foundation

// The Reports screen's rows, built from the archive index off the main actor.

extension ReportsListView {
    /// The rows of the list and how many archived sessions could not be read.
    struct ReportList {
        let rows: [ReportRow]
        let unreadableCount: Int
    }

    /// How far back the list reaches.
    nonisolated static let listedDays = 90

    /// The last `listedDays` of workouts and overnights, newest first, plus
    /// the session `keeping` (a report asked for from another screen) however
    /// old. Which night a Daily report pairs with comes from the index
    /// entries, so a night whose file cannot be read still gives its day a
    /// Daily report. `read` is the lightweight session read (nil when it
    /// failed).
    nonisolated static func buildRows(
        entries: [SessionArchiveEntry], now: Date, keeping: UUID? = nil, read: (UUID) -> HRVSession?
    ) -> ReportList {
        let cutoff = Calendar.current.date(byAdding: .day, value: -listedDays, to: now) ?? Date.distantPast
        let recent = entries.filter { $0.date >= cutoff || $0.sessionId == keeping }.sorted { $0.date > $1.date }
        let overnightEntries = recent.filter { $0.sessionType == .overnight }
        let overnights = sessionLoad(overnightEntries, read: read)
        let workouts = sessionLoad(recent.filter { $0.sessionType == .workout }, read: read)
        let nights = overnightEntries.filter(\.isReliableForHRVAggregates)
        let rows = recoveryRows(overnights.sessions) + workoutRows(workouts.sessions)
            + dailyRows(workouts.sessions, nights: nights, overnights: overnights.sessions)
        let fileHashes = Dictionary(recent.map { ($0.sessionId, $0.fileHash) }, uniquingKeysWith: { first, _ in first })
        return ReportList(
            rows: rows.map { $0.stamped(with: fileHashes) }.sorted { $0.date > $1.date },
            unreadableCount: overnights.unreadableCount + workouts.unreadableCount
        )
    }

    /// The sessions of `entries`, read in order. Stops early when the load
    /// is superseded.
    nonisolated private static func sessionLoad(_ entries: [SessionArchiveEntry], read: (UUID) -> HRVSession?) -> SessionLoad {
        var decoded: [HRVSession?] = []
        for entry in entries {
            guard !Task.isCancelled else { break }
            decoded.append(read(entry.sessionId))
        }
        return SessionLoad(ids: entries.prefix(decoded.count).map(\.sessionId), decoded: decoded)
    }

    /// The night before a workout: the latest reliable overnight that started
    /// within the 36 h before it, so a 23:00 bedtime pairs with the next day's
    /// training and a workout is never paired with the night after it. An
    /// index entry's `date` is its session's `startDate`.
    nonisolated static func nightBefore(_ workout: HRVSession, in nights: [SessionArchiveEntry]) -> SessionArchiveEntry? {
        let earliest = workout.startDate.addingTimeInterval(-nightLookbackSeconds)
        return nights
            .filter { $0.date >= earliest && $0.date < workout.startDate }
            .max { $0.date < $1.date }
    }

    /// The Coach report's lookback for a workout's night: 36 h, which reaches
    /// a 23:00 bedtime from the next evening's training.
    nonisolated private static let nightLookbackSeconds: TimeInterval = 36 * 3600

    /// One Recovery row per readable overnight HRV session.
    nonisolated private static func recoveryRows(_ overnights: [HRVSession]) -> [ReportRow] {
        overnights.map { night in
            ReportRow(
                kind: .recovery, sessionID: night.id, date: night.startDate, workouts: [],
                overnightId: night.id, overnightSession: night
            )
        }
    }

    /// One Workout row per readable workout session.
    nonisolated private static func workoutRows(_ workouts: [HRVSession]) -> [ReportRow] {
        workouts.map { workout in
            ReportRow(
                kind: .workout, sessionID: workout.id, date: workout.startDate, workouts: [workout],
                overnightId: nil, overnightSession: nil
            )
        }
    }

    /// One Daily row per calendar day with a readable workout, holding the
    /// day's workouts oldest first. Its night is the one before the day's
    /// first workout (`nightBefore`), carried by id, with its lightweight copy
    /// when that was read; a day with no night has a Daily row without one.
    nonisolated static func dailyRows(_ workouts: [HRVSession], nights: [SessionArchiveEntry], overnights: [HRVSession]) -> [ReportRow] {
        let readNights = Dictionary(overnights.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let days = Dictionary(grouping: workouts) { Calendar.current.startOfDay(for: $0.startDate) }
        return days.values.compactMap { (dayWorkouts: [HRVSession]) -> ReportRow? in
            let ordered = dayWorkouts.sorted { $0.startDate < $1.startDate }
            guard let first = ordered.first else { return nil }
            let night = nightBefore(first, in: nights)
            return ReportRow(
                kind: .daily, sessionID: first.id, date: first.startDate, workouts: ordered,
                overnightId: night?.sessionId, overnightSession: night.flatMap { readNights[$0.sessionId] }
            )
        }
    }
}

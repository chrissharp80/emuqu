// The walks.* namespace: walk and hike workouts over a period.

import Foundation

/// Walk and hike workouts only. Runs, rides and every other sport are on
/// `workout.*`. TRIMP here is the heart-rate TRIMP stored on each recording;
/// CTL/ATL use the power-aware load and also count HealthKit-only workouts,
/// so these totals can be lower than the Load page's.
struct WalksNamespace: FactNamespaceResolver {
    let namespace = "walks"
    let archive: FactArchive
    let settings: @Sendable () -> UserSettings
    /// The moment periods are read back from, read on each resolve.
    let now: @Sendable () -> Date

    /// The FTPs a walk's load is scored with.
    private var loadAnchors: TrainingLoadPrecedence.FTPAnchors { .current(settings()) }

    private static let walkSports: Set<Sport> = [.walk, .hike]

    /// Runs `body` on the walks in the period; an unknown period is the
    /// caller's error, not a period without walks.
    private func withWalks(in period: String, _ body: ([HRVSession]) -> FactValue) -> FactValue {
        guard let interval = PeriodParser.interval(for: period, now: now()) else {
            return PeriodParser.unknownPeriod(period)
        }
        return body(walksInPeriod(interval))
    }

    /// Walk and hike sessions in the interval, newest first. The sport lives
    /// on the session, not the index, so each workout in it is loaded.
    private func walksInPeriod(_ interval: DateInterval) -> [HRVSession] {
        archive.entries
            .filter { $0.sessionType == .workout && interval.containsBeforeEnd($0.date) }
            .sorted { $0.date > $1.date }
            .compactMap { archive.retrieveLightweightOrLog($0.sessionId) }
            .filter { $0.workoutMetadata.map { Self.walkSports.contains($0.sport) } ?? false }
    }

    /// Drops the whole walks namespace from the schema when there isn't a
    /// single workout in the archive. The index has no sport, so a user with
    /// only runs still sees these tools; they answer with a zero count.
    private func walksAvailability() -> Availability {
        .workouts(in: archive)
    }

    var entries: [FactEntry] {
        return [
            walksCountPeriodEntry,
            walksTotalDistanceMPeriodEntry,
            walksTotalTrimpPeriodEntry,
            walksHardestPeriodEntry,
            walksListPeriodEntry
        ]
    }

    private var walksCountPeriodEntry: FactEntry {
        .parameterized(
            pattern: "walks.count($period)",
            paramExample: "last_7d",
            description: "Number of walks and hikes in the given period (other sports: workout.count). Period accepts last_7d / last_14d / last_30d / last_90d / all_time.",
            availability: { self.walksAvailability() },
            resolve: { param, _ in
                self.withWalks(in: param) { .integer($0.count) }
            }
        )
    }

    private var walksTotalDistanceMPeriodEntry: FactEntry {
        .parameterized(
            pattern: "walks.total_distance_m($period)",
            paramExample: "last_7d",
            description: "Sum of distance across walks and hikes in the period. Metres.",
            availability: { self.walksAvailability() },
            resolve: { param, _ in
                self.withWalks(in: param) { walks in
                    let total = walks.compactMap(\.workoutMetadata?.distanceMeters).reduce(0, +)
                    return total > 0 ? .double(total) : .missing(reason: .notRecorded, detail: "no distance-bearing walks in period")
                }
            }
        )
    }

    private var walksTotalTrimpPeriodEntry: FactEntry {
        .parameterized(
            pattern: "walks.total_trimp($period)",
            paramExample: "last_7d",
            description: "Sum of heart-rate TRIMP across walks and hikes in the period. Not the load CTL/ATL use (that one is power-aware and includes HealthKit-only workouts), so don't compare it to the Load page's totals.",
            availability: { self.walksAvailability() },
            resolve: { param, _ in
                self.withWalks(in: param) { walks in
                    let total = walks.compactMap(\.workoutMetadata?.luciaTRIMP).reduce(0, +)
                    return total > 0 ? .double(total) : .missing(reason: .notRecorded, detail: "no TRIMP data on walks in period")
                }
            }
        )
    }

    private var walksHardestPeriodEntry: FactEntry {
        .parameterized(
            pattern: "walks.hardest($period)",
            paramExample: "last_30d",
            description: "Walk or hike with the highest heart-rate TRIMP in the period, as the full workout record (splits, pace, weather and the rest). \(SessionNamespace.workoutRecordFieldsSentence)",
            availability: { self.walksAvailability() },
            resolve: { param, _ in
                self.withWalks(in: param) { Self.hardest(of: $0, ftp: self.loadAnchors) }
            }
        )
    }

    private static func hardest(of walks: [HRVSession], ftp: TrainingLoadPrecedence.FTPAnchors) -> FactValue {
        guard let hardest = walks.max(by: { ($0.workoutMetadata?.luciaTRIMP ?? 0) < ($1.workoutMetadata?.luciaTRIMP ?? 0) }) else {
            return .missing(reason: .notRecorded, detail: "no walks in period")
        }
        return SessionNamespace.fullRecord(for: hardest, ftp: ftp)
    }

    private var walksListPeriodEntry: FactEntry {
        .parameterized(
            pattern: "walks.list($period)",
            paramExample: "last_7d",
            description: "List of walks and hikes in the period (every sport: workout.list). Each item is the full workout record. \(SessionNamespace.workoutRecordFieldsSentence)",
            availability: { self.walksAvailability() },
            resolve: { param, _ in
                self.withWalks(in: param) { Self.walkList(of: $0, ftp: self.loadAnchors) }
            }
        )
    }

    private static func walkList(of walks: [HRVSession], ftp: TrainingLoadPrecedence.FTPAnchors) -> FactValue {
        .list(walks.map { SessionNamespace.fullRecord(for: $0, ftp: ftp) })
    }
}

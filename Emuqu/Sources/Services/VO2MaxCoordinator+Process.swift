import Foundation

/// Where processing starts: from the beginning, or carrying a stored run on
/// from the last event it processed.
enum VO2ProcessStart: Sendable {
    case rebuild
    case carryOn(run: VO2Run, after: Date)
}

/// How a batch went.
enum VO2BatchResult: Sendable {
    case processed(VO2Run, through: Date)
    case startProblem(VO2StartProblem)
}

extension VO2MaxCoordinator {
    nonisolated static let batchSize = 50

    /// Nil when the work stopped being current before it finished.
    func process(_ gathered: VO2Gathered, generation: Int) async -> VO2CoordinatorStatus? {
        let now = Date()
        let kept = VO2Engine(history: gathered.history, calendar: calendar) { _ in nil }.usableWorkouts()
        let start = Self.plan(stored: await Self.loadStored(store), gathered: gathered)
        guard let outcome = await runBatches(gathered, kept: kept, start: start, until: now, generation: generation), isCurrent(generation) else { return nil }
        switch outcome {
        case let .processed(run, through):
            let estimate = stored(run, through: through, gathered: gathered)
            await finish(estimate, gathered: gathered, now: now, generation: generation)
            lastEstimate = estimate
            lastPerson = gathered.person
            return readyStatus(estimate, gathered: gathered, now: now)
        case let .startProblem(.missingInput(field)):
            return .checkValue(field)
        }
    }

    /// Section 11: rebuild from the beginning when anything the start
    /// depends on changed; otherwise restore the latest weekly checkpoint
    /// before the earliest change and replay forward.
    nonisolated static func plan(stored: VO2StoredEstimate?, gathered: VO2Gathered) -> VO2ProcessStart {
        guard let stored else { return .rebuild }
        guard let earliest = VO2InputChange.earliest(stored: stored, gathered: gathered) else {
            return .carryOn(run: run(of: stored), after: stored.processedThrough)
        }
        guard let checkpoint = stored.checkpoints.last(where: { $0.weekStart < earliest }) else { return .rebuild }
        let run = VO2Run(
            state: checkpoint.state, checkpoints: stored.checkpoints.filter { $0.weekStart <= checkpoint.weekStart },
            records: stored.records.filter { $0.date <= checkpoint.weekStart }, trend: checkpoint.trend
        )
        return .carryOn(run: run, after: checkpoint.weekStart)
    }

    nonisolated static func run(of stored: VO2StoredEstimate) -> VO2Run {
        VO2Run(state: stored.state, checkpoints: stored.checkpoints, records: stored.records, trend: stored.trend)
    }

    /// Batches of about 50 workouts, each processed off the main thread and
    /// saved before the next, so progress survives and the card shows the
    /// estimate as it builds. A batch never splits workouts that start at the
    /// same moment; a batch that stopped before its end, at a workout that
    /// could not be read, ends the run there.
    private func runBatches(_ gathered: VO2Gathered, kept: [VO2WorkoutSummary], start: VO2ProcessStart, until now: Date, generation: Int) async -> VO2BatchResult? {
        var current = Self.initial(start)
        for batch in Self.batches(kept.filter { $0.start > current.after }) {
            guard isCurrent(generation) else { return nil }
            let end = batch.last?.start ?? now
            let health = await loadHealthInputs(batch, gathered: gathered)
            let result = await Self.step(gathered, calendar: calendar, archive: archive, health: health, run: current.run, after: current.after, until: end)
            guard case let .processed(run, through) = result else { return result }
            current = (run, through)
            await saveProgress(run, through: through, gathered: gathered, now: now, generation: generation)
            if through < end { return result }
        }
        return await Self.step(gathered, calendar: calendar, archive: archive, health: VO2HealthInputs(), run: current.run, after: current.after, until: now)
    }

    nonisolated static func initial(_ start: VO2ProcessStart) -> (run: VO2Run?, after: Date) {
        switch start {
        case .rebuild: (nil, .distantPast)
        case let .carryOn(run, after): (run, after)
        }
    }

    /// Consecutive groups of about `batchSize`, cut only between different
    /// start times.
    nonisolated static func batches(_ workouts: [VO2WorkoutSummary]) -> [[VO2WorkoutSummary]] {
        var result: [[VO2WorkoutSummary]] = []
        for workout in workouts {
            let canExtend = result.last.map { $0.count < batchSize || $0.last?.start == workout.start } ?? false
            if canExtend { result[result.count - 1].append(workout) } else { result.append([workout]) }
        }
        return result
    }
}

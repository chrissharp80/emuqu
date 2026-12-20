import Foundation
import os

extension VO2MaxCoordinator {
    /// One batch through the engine, off the main thread. Archived workouts
    /// are read one at a time inside the engine and released before the
    /// next (section 18.4); Apple Health workouts arrive already read. When a
    /// workout cannot be read, the batch is run again to end just before it,
    /// so it is tried again next time rather than skipped.
    nonisolated static func step(
        _ gathered: VO2Gathered, calendar: Calendar, archive: SessionArchive, health: VO2HealthInputs,
        run: VO2Run?, after: Date, until: Date
    ) async -> VO2BatchResult {
        await Task.detached(priority: .utility) {
            let loader = VO2BatchLoader(gathered: gathered, archive: archive, health: health)
            let first = runEngine(gathered, calendar: calendar, loader: loader, run: run, after: after, until: until)
            guard let failed = loader.earliestFailure else { return first }
            let end = failed.addingTimeInterval(-0.001)
            return runEngine(gathered, calendar: calendar, loader: VO2BatchLoader(gathered: gathered, archive: archive, health: health), run: run, after: after, until: end)
        }.value
    }

    nonisolated static func runEngine(_ gathered: VO2Gathered, calendar: Calendar, loader: VO2BatchLoader, run: VO2Run?, after: Date, until: Date) -> VO2BatchResult {
        let engine = VO2Engine(history: gathered.history, calendar: calendar) { loader.load($0) }
        guard let run else { return result(engine.build(until: until), through: until) }
        return .processed(engine.advance(run, after: after, until: until), through: until)
    }

    nonisolated static func result(_ built: Result<VO2Run, VO2StartProblem>, through: Date) -> VO2BatchResult {
        switch built {
        case let .success(run): .processed(run, through: through)
        case let .failure(problem): .startProblem(problem)
        }
    }
}

/// Loads a batch's workouts for the engine and remembers the earliest one it
/// could not read.
final class VO2BatchLoader: Sendable {
    private let gathered: VO2Gathered
    private let archive: SessionArchive
    private let health: VO2HealthInputs
    private let sources: [String: (id: UUID, start: Date, needsWatchRoute: Bool)]
    private let failures = OSAllocatedUnfairLock<[Date]>(initialState: [])

    init(gathered: VO2Gathered, archive: SessionArchive, health: VO2HealthInputs) {
        self.gathered = gathered
        self.archive = archive
        self.health = health
        var sources: [String: (id: UUID, start: Date, needsWatchRoute: Bool)] = [:]
        for entry in gathered.catalog where entry.isUsable {
            if case let .archive(id) = entry.source { sources[entry.summary.id] = (id, entry.summary.start, entry.watchRoute != nil) }
        }
        self.sources = sources
    }

    var earliestFailure: Date? { failures.withLock { $0.min() } }

    func load(_ id: String) -> VO2WorkoutInput? {
        if let input = health.inputs[id] { return input }
        if let start = health.unanswered[id] {
            failures.withLock { $0.append(start) }
            return nil
        }
        guard let source = sources[id] else { return nil }
        // One using an Apple Watch route is read ahead with it; missing from
        // there, its route did not load this time.
        guard !source.needsWatchRoute, case .input(var input, _) = VO2MaxCoordinator.readArchiveNow(source.id, archive: archive, watchRoute: nil, streetHeights: gathered.streetHeights) else {
            failures.withLock { $0.append(source.start) }
            return nil
        }
        input.lowOvernightHRV = VO2OvernightHRV.isLow(on: input.start, nights: gathered.nightlyLnRMSSD)
        return input
    }
}

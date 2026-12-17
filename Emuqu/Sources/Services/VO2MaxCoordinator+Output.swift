import Foundation

extension VO2MaxCoordinator {
    /// The batch's Apple Health workouts as engine input; archived ones are
    /// read inside the engine, one at a time.
    /// Apple Health workouts, and older app workouts that use an Apple Watch
    /// route, read ahead of the batch since Apple Health answers
    /// asynchronously.
    func loadHealthInputs(_ batch: [VO2WorkoutSummary], gathered: VO2Gathered) async -> [String: VO2WorkoutInput] {
        let entries = Dictionary(gathered.catalog.filter(\.isUsable).map { ($0.summary.id, $0) }, uniquingKeysWith: { first, _ in first })
        var inputs: [String: VO2WorkoutInput] = [:]
        for summary in batch {
            guard let entry = entries[summary.id], var input = await healthInput(entry) else { continue }
            input.lowOvernightHRV = VO2OvernightHRV.isLow(on: input.start, nights: gathered.nightlyLnRMSSD)
            inputs[summary.id] = input
        }
        return inputs
    }

    private func healthInput(_ entry: VO2CatalogEntry) async -> VO2WorkoutInput? {
        switch entry.source {
        case let .health(id):
            guard let workout = healthWorkouts[id], case let .success(input) = await health.input(for: workout) else { return nil }
            return input
        case let .archive(id):
            guard let routeID = entry.watchRoute, let workout = healthWorkouts[routeID],
                  let route = await health.borrowedTrack(from: workout, start: entry.summary.start),
                  case .input(let input, true) = await Self.readArchive(id, archive: archive, watchRoute: route, streetHeights: nil) else { return nil }
            return input
        }
    }

    func stored(_ run: VO2Run, through day: Date, gathered: VO2Gathered) -> VO2StoredEstimate {
        VO2StoredEstimate(
            state: run.state, checkpoints: run.checkpoints, records: run.records, trend: run.trend, processedThrough: day,
            person: gathered.person, anchors: gathered.anchors, waitingWorkoutIDs: gathered.waitingWorkoutIDs.sorted(),
            catalog: gathered.catalog, nightLows: gathered.nightLows
        )
    }

    /// Saved after each batch, off the main thread and only while current,
    /// and shown, so the card follows the estimate as history builds.
    func saveProgress(_ run: VO2Run, through day: Date, gathered: VO2Gathered, now: Date, generation: Int) async {
        let estimate = stored(run, through: day, gathered: gathered)
        await Self.write(estimate, to: store, generation: generation)
        guard isCurrent(generation) else { return }
        status = readyStatus(estimate, gathered: gathered, now: now)
    }

    /// The final save, and today's line in the daily log of what was shown.
    func finish(_ estimate: VO2StoredEstimate, gathered: VO2Gathered, now: Date, generation: Int) async {
        await Self.write(estimate, to: store, generation: generation)
        let value = VO2Display.value(estimate.state, on: now, calendar: calendar, onMedication: gathered.person.isOnMedication(now))
        let entry = VO2DailyLogEntry(day: calendar.startOfDay(for: now), value: value)
        let store = store
        let calendar = calendar
        await Task.detached(priority: .utility) {
            attempt("vo2Estimate.log") { try store.appendToLog(entry, calendar: calendar, generation: generation) }
        }.value
    }

    nonisolated static func write(_ estimate: VO2StoredEstimate, to store: VO2EstimateStore, generation: Int) async {
        _ = await Task.detached(priority: .utility) {
            attempt("vo2Estimate.save") { try store.save(estimate, generation: generation) }
        }.value
    }

    func readyStatus(_ estimate: VO2StoredEstimate, gathered: VO2Gathered, now: Date) -> VO2CoordinatorStatus {
        let person = gathered.person
        if person.isOnMedication(now) { return .hiddenForMedication }
        let state = estimate.state
        return .ready(VO2Readout(
            display: VO2Display.value(state, on: now, calendar: calendar, onMedication: false),
            trend: estimate.trend, lastWorkout: Self.lastWorkout(estimate, catalog: gathered.catalog),
            question: settingsManager.settings.vo2MaxEstimate.pendingQuestion,
            maxHeartRate: VO2MaxHeartRatePolicy.value(person.maxHeartRate, birthday: person.birthday, on: now, calendar: calendar),
            maxHeartRateSource: person.maxHeartRate.value == nil ? .ageFormula : person.maxHeartRate.source,
            hillFactor: exp(state.belief.mean[.walkHill]), appliedAnchorIDs: state.anchors.appliedIDs,
            methodsDisagree: VO2ConsistencyCheck.disagrees(state.consistencyDifferences),
            explanation: Self.explanation(estimate, start: startSummary(gathered), now: now, calendar: calendar)
        ))
    }

    /// The latest workout, used or not: a workout left out before it reached
    /// the engine (indoors, no altitude) is the last one too, with its reason.
    nonisolated static func lastWorkout(_ estimate: VO2StoredEstimate, catalog: [VO2CatalogEntry]) -> VO2WorkoutRecord? {
        let vo2max = exp(estimate.state.logVO2max)
        let leftOut = catalog.compactMap { entry in
            entry.notUsedReason.map { VO2WorkoutRecord(id: entry.summary.id, date: entry.summary.start, outcome: .notUsed($0), usefulMinutes: 0, vo2maxAfter: vo2max) }
        }
        return (estimate.records + leftOut).max { $0.date < $1.date }
    }
}

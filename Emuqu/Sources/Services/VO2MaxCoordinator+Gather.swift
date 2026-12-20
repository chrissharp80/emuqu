import Foundation
@preconcurrency import HealthKit

/// A workout read for the catalog: its entry, and the reading above the
/// maximum it would ask about, if any.
struct VO2ReadWorkout: Sendable {
    var entry: VO2CatalogEntry
    var offeredReading: Int?
}

/// How reading one archived workout went.
enum VO2ArchiveRead: Sendable {
    /// `usesWatchRoute` when the workout saved no sensor trace and an Apple
    /// Watch route was given and used (section 18.3).
    case input(VO2WorkoutInput, usesWatchRoute: Bool)
    /// Read, and not usable for a reason that holds until the workout changes.
    case notUsed(VO2NotUsedReason)
    /// The read itself failed (a locked phone, a file not yet decryptable):
    /// tried again on the next refresh, never cached.
    case unreadable
}

extension VO2MaxCoordinator {
    nonisolated static let firstLaunchLookBackDays = 365.0
    static let historyStart = Date(timeIntervalSince1970: 0)

    /// Nil when Apple Health did not answer, or the work is no longer
    /// current: the stored estimate then stands until the next refresh.
    /// `asksQuestions` false reads without writing a max heart rate question
    /// into settings, for a report that only looks.
    func gather(generation: Int, asksQuestions: Bool) async -> VO2Gathered? {
        guard let weights = logged("body mass", await health.bodyMassHistory()),
              let appleResting = logged("resting heart rate", await health.restingHeartRateHistory()),
              let imported = logged("workouts", await health.importedWorkouts(from: Self.historyStart, to: Date())) else { return nil }
        let stored = await Self.loadStored(store)
        let nightLows = await Self.nightLows(archive: archive, previous: stored?.nightLows ?? [:])
        let lows = nightLows.values.compactMap { night in night.lowest.map { VO2DatedValue(date: night.date, value: $0) } }
        let person = person(weights: weights, appleResting: appleResting, overnightLows: lows.sorted { $0.date < $1.date })
        let anchors = settingsManager.settings.vo2MaxEstimate.anchors
        if let problem = VO2StartCheck.missing(person, anchors: anchors, on: Date(), calendar: calendar) {
            return VO2Gathered(person: person, anchors: [], catalog: [], waitingWorkoutIDs: [], nightlyLnRMSSD: [], nightLows: nightLows, startProblem: problem)
        }
        let (read, heights) = await catalog(previous: stored?.catalog ?? [], person: person, imported: imported, generation: generation)
        guard isCurrent(generation) else { return nil }
        if asksQuestions { updateQuestion(from: read.filter { $0.offeredReading != nil }, read: VO2EstimateRead(stored: stored, store: store)) }
        let estimate = settingsManager.settings.vo2MaxEstimate
        return VO2Gathered(
            person: person, anchors: estimate.anchors, catalog: read.map(\.entry),
            waitingWorkoutIDs: Set(estimate.pendingQuestion?.waitingWorkoutIDs ?? []),
            nightlyLnRMSSD: Self.nightlyLnRMSSD(archive.store.entries), nightLows: nightLows, startProblem: nil, streetHeights: heights
        )
    }

    /// One Apple Health read's outcome in the log: whether it answered and
    /// how many items, never a value.
    private func logged<T: Collection>(_ name: String, _ result: T?) -> T? {
        if let result {
            debugLog("[VO2] Apple Health \(name) read: \(result.count) items")
        } else {
            debugLog("[VO2] Apple Health \(name) read failed or timed out", level: .warning)
        }
        return result
    }

    nonisolated static func loadStored(_ store: VO2EstimateStore) async -> VO2StoredEstimate? {
        await Task.detached(priority: .utility) { store.load() }.value
    }

    nonisolated static func nightlyLnRMSSD(_ entries: [SessionArchiveEntry]) -> [VO2DatedValue] {
        entries.filter { $0.sessionType == .overnight }.compactMap { entry in
            entry.meanRMSSD.flatMap { $0 > 0 ? VO2DatedValue(date: entry.date, value: log($0)) : nil }
        }
    }

    /// Every candidate workout, reusing the entry of one whose fingerprint
    /// has not changed and reading the rest.
    /// App workouts first, then Apple Health ones. When the app workouts
    /// add to the height map, those that could use it are read again with
    /// it (section 18.3).
    private func catalog(previous: [VO2CatalogEntry], person: VO2Person, imported: [HKWorkout], generation: Int) async -> ([VO2ReadWorkout], VO2StreetHeights) {
        let known = Dictionary(previous.map { ($0.source, $0) }, uniquingKeysWith: { first, _ in first })
        healthWorkouts = Dictionary(imported.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        let (stored, heights) = await streetHeights(adding: previous)
        var result = await archiveCatalog(known: known, person: person, heights: heights)
        let grown = await Self.addingBarometerWorkouts(result.map(\.entry), to: heights, archive: archive)
        if grown.key != heights.key {
            result = Self.keepingOffers(await archiveCatalog(known: Self.byRead(result), person: person, heights: grown), from: result)
        }
        await saveStreetHeights(grown, replacing: stored, generation: generation)
        for workout in imported {
            if let read = await healthWorkout(workout, known: known) { result.append(read) }
        }
        return (result, grown)
    }

    private func archiveCatalog(known: [VO2WorkoutSource: VO2CatalogEntry], person: VO2Person, heights: VO2StreetHeights) async -> [VO2ReadWorkout] {
        var result: [VO2ReadWorkout] = []
        for entry in archive.store.entries where entry.sessionType == .workout {
            result += await archiveWorkout(entry, known: known, person: person, heights: heights).map { [$0] } ?? []
        }
        return result
    }

    /// Read again when the workout or the Apple Watch workout covering it
    /// changes, since a workout saved before the sensor trace uses that
    /// route first (section 18.3), and daily while that route does not load
    /// (it may not have synced yet). A Watch route read Apple Health did not
    /// answer keeps the stored entry and is tried again on the next refresh,
    /// like an archive file that does not open.
    private func archiveWorkout(_ entry: SessionArchiveEntry, known: [VO2WorkoutSource: VO2CatalogEntry], person: VO2Person, heights: VO2StreetHeights) async -> VO2ReadWorkout? {
        let source = VO2WorkoutSource.archive(entry.sessionId)
        let watch = watchWorkout(covering: entry)
        let fingerprint = entry.fileHash + "|" + (watch?.uuid.uuidString ?? "")
        let today = VO2CatalogEntry.dayNumber(Date())
        let isUnchanged = Self.stands(known[source], fingerprint: fingerprint, on: today, mapKey: heights.key)
        if isUnchanged, let cached = known[source], !Self.needsSport(cached) { return VO2ReadWorkout(entry: cached, offeredReading: nil) }
        guard let route = await borrowedRoute(watch, start: entry.date).answered else { return known[source].map { VO2ReadWorkout(entry: $0, offeredReading: nil) } }
        let checkedDay = watch != nil && route == nil ? today : nil
        let (read, sport) = await Self.readArchiveWithSport(entry.sessionId, archive: archive, watchRoute: route, streetHeights: heights)
        switch read {
        case let .input(input, usesWatchRoute):
            let read = VO2CatalogEntry(summary: input.summary, source: source, fingerprint: fingerprint, watchRoute: usesWatchRoute ? watch?.uuid : nil, sport: sport, checkedDay: checkedDay)
            // An unchanged workout read again only for its sport asks nothing.
            return VO2ReadWorkout(entry: read.with(Self.heightSource(.input(input, usesWatchRoute: usesWatchRoute), mapKey: heights.key)), offeredReading: isUnchanged ? nil : offeredReading(input, person: person))
        case let .notUsed(reason):
            let unusable = Self.unusable(source, start: entry.date, fingerprint: fingerprint, reason: reason, sport: sport, checkedDay: checkedDay)
            return VO2ReadWorkout(entry: unusable.with(Self.heightSource(.notUsed(reason), mapKey: heights.key)), offeredReading: nil)
        case .unreadable:
            return known[source].map { VO2ReadWorkout(entry: $0, offeredReading: nil) }
        }
    }

    /// Whether a stored entry still stands: the same workout, read in full
    /// or already read again on `day`.
    nonisolated static func stands(_ cached: VO2CatalogEntry?, fingerprint: String, on day: Int) -> Bool {
        cached.map { $0.fingerprint == fingerprint && $0.isCurrent(on: day) } ?? false
    }

    /// An app workout also has to have been read against the height map as
    /// it is (`mapKey`) when it could use it (section 18.3).
    nonisolated static func stands(_ cached: VO2CatalogEntry?, fingerprint: String, on day: Int, mapKey: String) -> Bool {
        stands(cached, fingerprint: fingerprint, on: day) && cached?.needsHeightsRead(mapKey: mapKey) == false
    }

    private func borrowedRoute(_ watch: HKWorkout?, start: Date) async -> VO2BorrowedTrack {
        guard let watch else { return .noUsableRoute }
        return await health.borrowedTrack(from: watch, start: start)
    }

    /// An entry stored before the sport was kept is read once more for it.
    /// A workout left out as indoors may have saved no sport at all, so it
    /// is not read again for one.
    nonisolated static func needsSport(_ entry: VO2CatalogEntry) -> Bool {
        entry.sport == nil && entry.notUsedReason != .indoor
    }

    /// The Apple Watch workout with a barometer that matches an archived
    /// workout by the duplicate rule (section 4.1), the one overlapping it
    /// most when several do.
    func watchWorkout(covering entry: SessionArchiveEntry) -> HKWorkout? {
        let archived = VO2WorkoutSummary(id: "", start: entry.date, end: entry.endDate ?? entry.date, profile: .native, validHeartRateBlocks: 0)
        func overlap(_ workout: HKWorkout) -> TimeInterval { min(workout.endDate, archived.end).timeIntervalSince(max(workout.startDate, archived.start)) }
        return healthWorkouts.values
            .filter { workout in
                let summary = VO2WorkoutSummary(id: "", start: workout.startDate, end: workout.endDate, profile: .imported, validHeartRateBlocks: 0)
                return VO2HealthReader.hasBarometer(workout.device) && VO2Duplicates.matches(archived, summary)
            }
            .max { (overlap($0), $1.uuid.uuidString) < (overlap($1), $0.uuid.uuidString) }
    }

    /// An Apple Health workout not used today is read again tomorrow, since
    /// its route can sync after the workout itself. One whose read Apple
    /// Health did not answer keeps its stored entry, if any, and is read again
    /// on the next refresh.
    private func healthWorkout(_ workout: HKWorkout, known: [VO2WorkoutSource: VO2CatalogEntry]) async -> VO2ReadWorkout? {
        let source = VO2WorkoutSource.health(workout.uuid)
        let fingerprint = String(workout.endDate.timeIntervalSinceReferenceDate)
        let today = VO2CatalogEntry.dayNumber(Date())
        let sport = VO2HealthReader.sport(workout)
        if var cached = known[source], Self.stands(cached, fingerprint: fingerprint, on: today) {
            cached.sport = sport
            return VO2ReadWorkout(entry: cached, offeredReading: nil)
        }
        switch await health.input(for: workout) {
        case let .input(input):
            return VO2ReadWorkout(entry: VO2CatalogEntry(summary: input.summary, source: source, fingerprint: fingerprint, sport: sport), offeredReading: nil)
        case let .notUsed(reason):
            let unusable = Self.unusable(source, start: workout.startDate, fingerprint: fingerprint, reason: reason, sport: sport, checkedDay: today)
            return VO2ReadWorkout(entry: unusable, offeredReading: nil)
        case .unanswered:
            return known[source].map { VO2ReadWorkout(entry: $0, offeredReading: nil) }
        }
    }

    nonisolated static func unusable(
        _ source: VO2WorkoutSource, start: Date, fingerprint: String, reason: VO2NotUsedReason, sport: Sport? = nil, checkedDay: Int? = nil
    ) -> VO2CatalogEntry {
        let summary = VO2WorkoutSummary(id: "", start: start, end: start, profile: .imported, validHeartRateBlocks: 0)
        return VO2CatalogEntry(summary: summary, source: source, fingerprint: fingerprint, notUsedReason: reason, sport: sport, checkedDay: checkedDay)
    }

    /// Decrypts and decodes the session off the main actor.
    nonisolated static func readArchive(_ id: UUID, archive: SessionArchive, watchRoute: VO2ArchiveTrack.Track?, streetHeights: VO2StreetHeights?) async -> VO2ArchiveRead {
        await Task.detached(priority: .utility) { readArchiveNow(id, archive: archive, watchRoute: watchRoute, streetHeights: streetHeights) }.value
    }

    /// The read, with the sport the workout was recorded as, for the catalog.
    nonisolated static func readArchiveWithSport(_ id: UUID, archive: SessionArchive, watchRoute: VO2ArchiveTrack.Track?, streetHeights: VO2StreetHeights?) async -> (VO2ArchiveRead, Sport?) {
        await Task.detached(priority: .utility) { () -> (VO2ArchiveRead, Sport?) in
            guard let session = archive.retrieveOrLog(id, caller: "VO2MaxCoordinator") else { return (.unreadable, nil) }
            return (interpret(session, watchRoute: watchRoute, streetHeights: streetHeights), session.workoutMetadata?.sport)
        }.value
    }

    nonisolated static func readArchiveNow(_ id: UUID, archive: SessionArchive, watchRoute: VO2ArchiveTrack.Track?, streetHeights: VO2StreetHeights?) -> VO2ArchiveRead {
        guard let session = archive.retrieveOrLog(id, caller: "VO2MaxCoordinator") else { return .unreadable }
        return interpret(session, watchRoute: watchRoute, streetHeights: streetHeights)
    }

    nonisolated static func interpret(_ session: HRVSession, watchRoute: VO2ArchiveTrack.Track?, streetHeights: VO2StreetHeights?) -> VO2ArchiveRead {
        switch VO2ArchiveInput.input(session, watchRoute: watchRoute, streetHeights: streetHeights) {
        case let .success(input):
            let usesRoute = watchRoute != nil && session.workoutMetadata?.sensorTrace == nil && input.activity.isFoot
            return .input(input, usesWatchRoute: usesRoute)
        case let .failure(reason): return .notUsed(reason)
        }
    }

    /// The reading above the maximum this workout would ask about: strap
    /// seconds of good beat quality only, and never above the highest
    /// maximum the estimate accepts.
    func offeredReading(_ input: VO2WorkoutInput, person: VO2Person) -> Int? {
        guard let maximum = VO2MaxHeartRatePolicy.value(person.maxHeartRate, birthday: person.birthday, on: input.start, calendar: calendar) else { return nil }
        let clean = input.heartRates.filter { ($0.correctedBeatShare ?? 0) <= VO2BlockSelector.worstCorrectedBeatShare }
        let offered = VO2MaxHeartRateQuestion.offeredReading(clean, maximum: maximum)
        return offered.flatMap { Double($0) <= VO2InputLimits.maxHeartRate.upperBound ? $0 : nil }
    }

    /// Section 9.4: the highest reading above the maximum waits for an
    /// answer, with every workout that holds one.
    private func updateQuestion(from candidates: [VO2ReadWorkout], read: VO2EstimateRead) {
        var estimate = settingsManager.settings.vo2MaxEstimate
        let eligible = Self.askingWorkouts(
            candidates, read: read, highestRefused: estimate.highestRefusedReading, askedOnFirstLaunch: estimate.askedFirstLaunchQuestion, now: Date()
        )
        guard let best = eligible.max(by: { ($0.offeredReading ?? 0) < ($1.offeredReading ?? 0) }), let reading = best.offeredReading else { return }
        let waiting = Set(estimate.pendingQuestion?.waitingWorkoutIDs ?? []).union(eligible.map(\.entry.summary.id)).sorted()
        estimate.pendingQuestion = Self.question(keeping: estimate.pendingQuestion, offered: reading, at: best.entry.summary.start, waiting: waiting)
        estimate.askedFirstLaunchQuestion = true
        writeOwn(estimate)
    }

    /// The workouts whose reading above the maximum may ask: above the
    /// highest refused one, and by how the compute started. Continuing, any.
    /// A first launch, the last 12 months, once. A rebuild, those from the
    /// last day an earlier compute logged on, since earlier ones were offered
    /// then; with no logged day, as a first launch.
    nonisolated static func askingWorkouts(
        _ candidates: [VO2ReadWorkout], read: VO2EstimateRead, highestRefused: Double?, askedOnFirstLaunch: Bool, now: Date
    ) -> [VO2ReadWorkout] {
        let aboveRefused = candidates.filter { Double($0.offeredReading ?? 0) > (highestRefused ?? 0) }
        let firstLaunchStart = now.addingTimeInterval(-firstLaunchLookBackDays * VO2State.secondsPerDay)
        switch read {
        case .continuing:
            return aboveRefused
        case let .rebuild(lastLoggedDay?):
            return aboveRefused.filter { $0.entry.summary.start >= lastLoggedDay }
        case .firstLaunch, .rebuild(lastLoggedDay: nil):
            return askedOnFirstLaunch ? [] : aboveRefused.filter { $0.entry.summary.start >= firstLaunchStart }
        }
    }

    /// One question at a time, about the highest reading so far.
    static func question(keeping old: VO2PendingMaxHeartRateQuestion?, offered reading: Int, at date: Date, waiting: [String]) -> VO2PendingMaxHeartRateQuestion {
        guard let old, old.reading >= reading else { return VO2PendingMaxHeartRateQuestion(reading: reading, recordedAt: date, waitingWorkoutIDs: waiting) }
        return VO2PendingMaxHeartRateQuestion(reading: old.reading, recordedAt: old.recordedAt, waitingWorkoutIDs: waiting)
    }
}

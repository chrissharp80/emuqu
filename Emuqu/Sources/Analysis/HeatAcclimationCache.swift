import Foundation

/// Shared store of the user's current heat-acclimatization state.
///
/// Mirrors `TrainingMetricsCache`: the Load/Trajectory card, the AI's
/// `heat.acclimation.*` facts, and the per-workout summary all read from
/// here so they can never disagree.
///
/// **Data source.** Heat exposure comes only from weather recorded at the
/// time of each outdoor workout: the snapshot an in-app recording saves at
/// finish (`WorkoutMetadata.weatherSnapshot`), or the temperature and
/// humidity Apple Watch saved in an Apple Health workout's metadata. Outdoor
/// workouts in Apple Health without that metadata are counted, so the card
/// can say what it found, but add no exposure. A workout with no recorded
/// weather is left out of heat load rather than scored on weather looked up
/// afterwards: no weather archive the app may use commercially exists, and a
/// guess would be scored as fact.
///
/// Cold start: a brand-new user (or one with no recent heat) sees a genuine
/// 0 that builds from their first hot session.
@Observable
@MainActor
final class HeatAcclimationCache {

    /// Current status — drives a self-explaining card instead of one that
    /// silently hides when there is nothing to score.
    private(set) var status: Status = .computing
    private(set) var lastUpdated: Date?

    /// Convenience for callers that only care about a ready readout.
    var current: Readout? {
        if case let .ready(r) = status { return r }
        return nil
    }

    enum Status: Equatable {
        /// First compute hasn't finished.
        case computing
        /// We have a readout to show.
        case ready(Readout)
        /// No outdoor workouts in the window, in the app or in Apple Health.
        case noOutdoorWorkouts
        /// Outdoor workouts exist but none has weather recorded with it.
        /// Carries the count so the card (and the user) can see what was found.
        case noRecordedWeather(outdoorWorkouts: Int)
        /// Apple Health did not answer and no readout was there to keep; the
        /// next refresh reads again.
        case healthUnanswered
    }
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private let observers = NotificationTokens()

    /// Heat tracking is a feature the user turns on from the card, where it
    /// is explained. Both entry points — the card (`refresh()`) and the
    /// assistant's `heat.acclimation.*` facts (`currentAwaitingRefresh()`) —
    /// return without computing while it is off.
    private var trackingEnabled: Bool {
        settingsManager.settings.heatTrackingEnabled
    }

    /// Persisted last readout so the card shows the previous value
    /// immediately on launch instead of a spinner while a fresh compute runs.
    private static let readoutKey = "FlowRecovery.heat.lastReadout"

    /// Keys for a representative location used to look up past weather.
    /// Nothing writes them; they are removed on erase so a location left on
    /// disk doesn't outlive "Delete All My Data".
    private static let legacyCoordinateKeys = [
        "FlowRecovery.heat.representativeLat",
        "FlowRecovery.heat.representativeLon"
    ]

    /// Remove all persisted heat-acclimation state. Called when heat tracking
    /// is turned off, and through `clear()` by `DataPurgeService.purgeAllUserData`.
    /// A refresh still in flight does not write the readout back afterwards
    /// once tracking is off (`cacheIfSettled`); `clear()` also drops this
    /// instance's in-memory readout.
    static func clearPersistedData() {
        for key in legacyCoordinateKeys + [readoutKey] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// `clearPersistedData()` plus this instance's state: cancels a refresh in
    /// flight and forgets the in-memory readout, so nothing from before the
    /// clear is shown or written back.
    func clear() {
        refreshTask?.cancel()
        refreshTask = nil
        status = .computing
        lastUpdated = nil
        Self.clearPersistedData()
    }

    /// The readout is derived from workout weather and heart rate, so it is
    /// sealed with the app's key before it goes into UserDefaults, as the
    /// other health caches are. A readout that cannot be sealed (no key
    /// reachable) is not stored at all, never in the clear; the next compute
    /// tries again.
    private static func persistReadout(_ readout: Readout) {
        do {
            let sealed = try JSONFileSeal.app.sealJSON(readout, with: JSONEncoder())
            UserDefaults.standard.set(sealed, forKey: readoutKey)
        } catch {
            debugLog("[HeatAcclimationCache] readout not persisted (it could not be sealed): \(error)", level: .warning)
        }
    }

    /// The stored readout, opened with the app's key: sealed, or plain JSON
    /// from a build that did not seal it (replaced sealed by the next
    /// write). Nil, logged, when it cannot be opened or decoded.
    private static func loadPersistedReadout() -> Readout? {
        guard let data = UserDefaults.standard.data(forKey: readoutKey) else { return nil }
        return attempt("heatAcclimation.load") { try JSONFileSeal.app.openJSON(Readout.self, from: data, with: JSONDecoder()) }
    }

    /// Everything a surface needs to render the heat readout.
    struct Readout: Equatable, Codable {
        let level: Double
        let band: HeatAcclimation.Band
        let latestStimulus: Double
        /// Days in the window that carried a real heat stimulus.
        let hotExposureCount: Int
        /// Outdoor workouts in the window with recorded weather.
        let attributedWorkoutCount: Int
        let adaptedWBGT: Double?
        let daysToTarget: Int?
        var hasHeatExposure: Bool { hotExposureCount > 0 }
    }

    private let archive: SessionArchive
    private let settingsManager: SettingsManager
    /// The Health workouts the heat model reads beside the archive.
    private let training: TrainingHealthQueries
    private let maxAgeSec: TimeInterval = 300 // 5 min, matches TrainingMetricsCache

    init(archive: SessionArchive, settingsManager: SettingsManager, training: TrainingHealthQueries) {
        self.archive = archive
        self.settingsManager = settingsManager
        self.training = training
        workoutChanges = ArchivedWorkoutChanges(reflected: ArchivedWorkoutChanges.fingerprint(of: archive.store.entries))
        // Seed from the last persisted readout so the card shows
        // the previous value immediately instead of a spinner while a fresh
        // (archive + HealthKit) compute runs. `lastUpdated` stays nil so
        // refresh() still recomputes and swaps in the new value when ready.
        // Only while tracking is on: a readout left behind by a missed clear
        // must not show for a feature the user turned off.
        if trackingEnabled, let saved = Self.loadPersistedReadout() {
            status = .ready(saved)
        }
        observers.add(Self.makeArchiveObserver { [weak self] in self?.recomputeIfWorkoutsChanged() })
    }

    /// Seeded with the workouts archived at launch, so the first archive
    /// write that touches none of them starts no compute.
    @ObservationIgnored private var workoutChanges: ArchivedWorkoutChanges

    private var workoutFingerprint: String {
        ArchivedWorkoutChanges.fingerprint(of: archive.store.entries)
    }

    /// Heat exposure comes from workouts only, so an HRV night's write
    /// changes nothing here. A workout added, edited or deleted recomputes
    /// at once, because the Load & Trajectory card reads `status` directly.
    /// A change during a compute is picked up when it lands (`refresh()`).
    private func recomputeIfWorkoutsChanged() {
        guard workoutChanges.noteChange(to: workoutFingerprint) else { return }
        invalidate()
        refresh()
    }

    /// `queue: nil`, not `.main`. A non-nil queue makes
    /// `post` block the posting thread until the block finishes on that queue.
    /// Archive writes post from background threads, so `.main` adds a
    /// synchronous main-queue round-trip to every write (and deadlocks when
    /// main is itself waiting on those writes). This block only schedules a
    /// `Task { @MainActor }`, so running it on the posting thread is
    /// equivalent — minus the blocking wait. See `ArchiveSignal.init`.
    private static func makeArchiveObserver(
        _ onChange: @escaping @MainActor @Sendable () -> Void
    ) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: .flowRecoveryArchiveChanged,
            object: nil,
            queue: nil
        ) { _ in
            Task { @MainActor in onChange() }
        }
    }

    deinit { observers.removeAll() }

    func invalidate() {
        lastUpdated = nil
    }

    /// Recompute the status if stale. Async: reads the archive and HealthKit
    /// workouts, then replays. Safe to call from view `.task`/`.onAppear`.
    /// Any settled status (ready, no outdoor workouts, no recorded weather)
    /// is fresh for `maxAgeSec`; a seeded readout has no `lastUpdated` and
    /// is recomputed.
    func refresh() {
        guard trackingEnabled else { return }
        if let lastUpdated, Date().timeIntervalSince(lastUpdated) < maxAgeSec {
            return
        }
        if refreshTask != nil { return }
        refreshTask = Task { [weak self] in
            guard let self else { return }
            let start = self.workoutFingerprint
            let computed = await self.computeStatus()
            // A task `clear()` cancelled leaves the registration alone:
            // `clear()` already dropped it, and a refresh started since owns
            // it now.
            guard !Task.isCancelled else { return }
            self.finishRefresh(computed, startedFrom: start)
        }
    }

    /// The end of a refresh that was not cancelled. When Apple Health did
    /// not answer (`computed` nil), a status already shown and its persisted
    /// readout stay, the loading state says Health could not be read, and
    /// `lastUpdated` stays as it was, so the next refresh reads again.
    private func finishRefresh(_ computed: Status?, startedFrom start: String) {
        refreshTask = nil
        guard let computed else {
            if status == .computing { status = .healthUnanswered }
            return
        }
        status = computed
        cacheIfSettled(computed)
        recomputeIfOvertaken(startedFrom: start)
    }

    /// Runs the compute again when a workout changed while it ran.
    private func recomputeIfOvertaken(startedFrom start: String) {
        guard workoutChanges.landed(startedFrom: start, current: workoutFingerprint) else { return }
        invalidate()
        refresh()
    }

    /// Every computed status is settled: nothing here waits on a location fix
    /// or the network, so a retry before the next archive change would give
    /// the same answer. A ready readout is persisted (no cold spinner on
    /// relaunch) only while tracking is still on, so a compute that finishes
    /// after the user turned tracking off does not write it back.
    private func cacheIfSettled(_ computed: Status) {
        lastUpdated = Date()
        if case let .ready(readout) = computed, trackingEnabled {
            Self.persistReadout(readout)
        }
    }

    /// Await a fresh-enough readout — used by the AI fact path so the
    /// assistant gets a real value on the first ask instead of nil.
    func currentAwaitingRefresh() async -> Readout? {
        // Asking the assistant is not the same as turning the feature on; the
        // card's button is where that choice is explained and made.
        // Starts the shared refresh, or joins the one already running, so a
        // card refresh and a question at the same time compute once.
        guard trackingEnabled else { return nil }
        refresh()
        await refreshTask?.value
        return current
    }

    // MARK: - Compute

    /// One outdoor workout to score: when, how long, and the weather recorded
    /// with it, if any.
    struct WorkoutForHeat: Equatable {
        let date: Date
        let minutes: Double
        let weather: WorkoutWeatherSnapshot?
    }

    /// Nil when Apple Health did not answer its workout read.
    private func computeStatus() async -> Status? {
        let window = Self.replayWindow(calendar: .current)
        let archived = await archivedWorkouts(since: window.start, keepingAppleHealthImports: true)
        guard let health = await training.fetchOutdoorWorkoutsForHeat(days: HeatConstants.replayLookbackDays) else {
            debugLog("[HeatAcclimationCache] Apple Health workouts unanswered — readout kept, read again on the next refresh", level: .warning)
            return nil
        }
        return Self.status(of: Self.merging(health, into: archived), in: window)
    }

    /// A readout replayed from the outdoor workouts Emuqu recorded only, for
    /// a provider that may not be given what Apple Health supplied: no
    /// Apple Health workout and no session imported from Apple Health
    /// counts. Computed on each call, never shown on the card or persisted;
    /// nil while heat tracking is off or when no such workout carries
    /// recorded weather.
    func readoutFromRecordedWorkouts() async -> Readout? {
        guard trackingEnabled else { return nil }
        let window = Self.replayWindow(calendar: .current)
        let recorded = await archivedWorkouts(since: window.start, keepingAppleHealthImports: false)
        guard case let .ready(readout) = Self.status(of: recorded, in: window) else { return nil }
        return readout
    }

    /// The days the heat model replays: `replayLookbackDays` back from the
    /// start of today.
    struct ReplayWindow {
        let start: Date
        let today: Date
        let calendar: Calendar
    }

    private static func replayWindow(calendar: Calendar) -> ReplayWindow {
        let today = calendar.startOfDay(for: Date())
        let start = calendar.date(byAdding: .day, value: -HeatConstants.replayLookbackDays, to: today)
            .map { calendar.startOfDay(for: $0) } ?? today
        return ReplayWindow(start: start, today: today, calendar: calendar)
    }

    /// The status `workouts` give over `window`.
    static func status(of workouts: [WorkoutForHeat], in window: ReplayWindow) -> Status {
        guard !workouts.isEmpty else { return .noOutdoorWorkouts }
        let exposuresByDay = Self.exposuresByDay(workouts, calendar: window.calendar)
        guard !exposuresByDay.isEmpty else { return .noRecordedWeather(outdoorWorkouts: workouts.count) }
        return Self.replayReadout(
            exposuresByDay: exposuresByDay,
            attributedWorkoutCount: exposuresByDay.values.reduce(0) { $0 + $1.count },
            from: window.start, to: window.today, calendar: window.calendar
        )
    }

    /// The app's own workout archive, outdoor sports only; without the
    /// sessions Apple Health supplied whole unless
    /// `keepingAppleHealthImports`.
    ///
    /// Decoded OFF the main actor. This loop decrypts + JSON-decodes every
    /// workout in the replay window; running it inline on the @MainActor
    /// cache is the dominant first-load lag on the Fitness tab. Mirrors
    /// TrainingMetricsCache.buildDailySeries, which is also detached.
    private func archivedWorkouts(since windowStart: Date, keepingAppleHealthImports: Bool) async -> [WorkoutForHeat] {
        let archive = self.archive
        return await Task.detached(priority: .userInitiated) {
            archive.store.entries
                .filter { $0.sessionType == .workout && $0.date >= windowStart }
                .filter { keepingAppleHealthImports || $0.healthKitSourced != true }
                .compactMap { archive.retrieveLightweightOrLog($0.sessionId, caller: "HeatAcclimationCache") }
                .filter { keepingAppleHealthImports || !CloudSessionPayload.isHealthKitSourced($0) }
                // Outdoor sports only: a treadmill or indoor-bike session
                // must not be scored on the outdoor weather.
                .filter { $0.workoutMetadata?.sport.usesGPS == true }
                .map(Self.workoutForHeat)
        }.value
    }

    nonisolated private static func workoutForHeat(_ session: HRVSession) -> WorkoutForHeat {
        WorkoutForHeat(
            date: session.startDate,
            minutes: activeMinutes(of: session),
            weather: session.workoutMetadata?.weatherSnapshot
        )
    }

    /// Minutes of moving time: the last sample's offset, which the recorder
    /// stamps with the moving-time counter (paused stretches excluded); the
    /// start-to-end span when the session has no samples.
    nonisolated static func activeMinutes(of session: HRVSession) -> Double {
        if let moving = session.workoutMetadata?.samples?.map(\.offsetSec).max() {
            return Double(max(0, moving)) / 60.0
        }
        let end = session.endDate ?? session.startDate
        return max(0, end.timeIntervalSince(session.startDate) / 60.0)
    }

    /// Each workout's exposure from the weather recorded with it, grouped by
    /// day. A workout without recorded weather is left out.
    static func exposuresByDay(
        _ workouts: [WorkoutForHeat],
        calendar: Calendar
    ) -> [Date: [HeatAcclimation.Exposure]] {
        var exposuresByDay: [Date: [HeatAcclimation.Exposure]] = [:]
        for w in workouts {
            guard let weather = w.weather else { continue }
            exposuresByDay[calendar.startOfDay(for: w.date), default: []].append(
                HeatAcclimation.Exposure(
                    tempC: weather.temperatureC,
                    relativeHumidity: weather.relativeHumidityPercent,
                    durationMinutes: w.minutes
                )
            )
        }
        return exposuresByDay
    }

    /// Fold HealthKit's outdoor workouts in alongside the in-app archive.
    ///
    /// A session recorded in the app and mirrored to HealthKit appears in both
    /// sources, so anything within half an hour of an archived workout is
    /// treated as the same session and dropped — double-counting it would
    /// inflate the day's heat stimulus. HealthKit workouts are compared only
    /// against the archive, never against each other, so two separate Watch
    /// sessions 20 minutes apart both count. Their weather comes from the
    /// workout's HealthKit metadata when Apple Watch saved it.
    nonisolated static func merging(_ healthWorkouts: [TrainingHealthQueries.HeatWorkoutInput], into workouts: [WorkoutForHeat]) -> [WorkoutForHeat] {
        let fromHealth = healthWorkouts
            .filter { w in !workouts.contains { abs($0.date.timeIntervalSince(w.date)) < sameSessionWindowSeconds } }
            .map { WorkoutForHeat(date: $0.date, minutes: $0.durationMinutes, weather: $0.weather) }
        return workouts + fromHealth
    }

    /// A Health workout this close to an archived one is the same session.
    nonisolated static let sameSessionWindowSeconds: TimeInterval = 1800

    /// Gap-fill every day in the window so rest days decay, then replay the
    /// whole series. A day with no exposure is a real input, not a missing one.
    private static func replayReadout(
        exposuresByDay: [Date: [HeatAcclimation.Exposure]],
        attributedWorkoutCount: Int,
        from windowStart: Date,
        to today: Date,
        calendar: Calendar
    ) -> Status {
        let (dayInputs, hotExposureCount) = gapFilledDays(
            exposuresByDay: exposuresByDay, from: windowStart, to: today, calendar: calendar
        )
        let series = HeatAcclimation.replay(dayInputs)
        let level = series.last?.level ?? 0
        return .ready(Readout(
            level: level,
            band: HeatAcclimation.band(for: level),
            latestStimulus: series.last?.stimulus ?? 0,
            hotExposureCount: hotExposureCount,
            attributedWorkoutCount: attributedWorkoutCount,
            adaptedWBGT: HeatAcclimation.adaptedWBGT(for: level),
            daysToTarget: HeatAcclimation.daysToTarget(current: level)
        ))
    }

    private static func gapFilledDays(
        exposuresByDay: [Date: [HeatAcclimation.Exposure]],
        from windowStart: Date,
        to today: Date,
        calendar: Calendar
    ) -> ([HeatAcclimation.DayInput], Int) {
        var dayInputs: [HeatAcclimation.DayInput] = []
        var hotExposureCount = 0
        var d = windowStart
        while d <= today {
            let stimulus = HeatAcclimation.dailyStimulus(exposuresByDay[d] ?? [])
            if stimulus > 0 { hotExposureCount += 1 }
            dayInputs.append(.init(date: d, stimulus: stimulus))
            // Back to the start of day the exposures are keyed by: a day
            // added to one a daylight-saving change starts at 01:00 keeps
            // that hour.
            guard let next = calendar.date(byAdding: .day, value: 1, to: d) else { break }
            d = calendar.startOfDay(for: next)
        }
        return (dayInputs, hotExposureCount)
    }

    /// Map a persisted in-app workout + its captured weather to an exposure.
    static func exposure(
        from session: HRVSession,
        weather: WorkoutWeatherSnapshot
    ) -> HeatAcclimation.Exposure {
        HeatAcclimation.Exposure(
            tempC: weather.temperatureC,
            relativeHumidity: weather.relativeHumidityPercent,
            durationMinutes: activeMinutes(of: session)
        )
    }
}

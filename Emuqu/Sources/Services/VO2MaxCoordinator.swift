import Foundation
@preconcurrency import HealthKit

/// What a surface needs to show the VO2max estimate (section 13).
struct VO2Readout: Equatable, Sendable {
    var display: VO2DisplayValue
    /// 12-week and 26-week trend windows, in that order.
    var trend: [VO2TrendReading]
    var lastWorkout: VO2WorkoutRecord?
    var question: VO2PendingMaxHeartRateQuestion?
    var maxHeartRate: Double?
    var maxHeartRateSource: VO2MaxHeartRateSource
    /// exp(h_w): walking hill cost compared with average.
    var hillFactor: Double
    /// The IDs of the tests the estimate applied; any other entered test was
    /// not used and needs checking (section 9.5).
    var appliedAnchorIDs: Set<String>
    var methodsDisagree: Bool
    /// The weekly history, every workout read and the start, for the detail view.
    var explanation: VO2Explanation
}

/// What the person still has to answer before a number can be shown.
enum VO2SetupNeed: String, Equatable, Sendable {
    case medication
    case birthday
    case sex
}

/// The card's state.
enum VO2CoordinatorStatus: Equatable, Sendable {
    case computing
    case needsSetup([VO2SetupNeed])
    case ready(VO2Readout)
    case checkValue(VO2InputField)
    case hiddenForMedication
    /// Setup is done but Apple Health did not answer (a failed or timed-out
    /// read); the next refresh tries again.
    case healthUnavailable
}

/// Section 18.1: gathers inputs, calls the engine off the main thread and
/// saves the result. It runs after a workout has been saved, so a failure
/// here can never lose or delay a workout. Besides the card and the
/// recording screen's live tile, its settled value is read through
/// `VO2LatestEstimate` by `EffectiveVO2Max`.
@Observable
@MainActor
final class VO2MaxCoordinator {
    /// Each settled estimate is also kept for the places that read a VO2max
    /// without the card (`EffectiveVO2Max`).
    var status: VO2CoordinatorStatus = .computing {
        didSet { VO2LatestEstimate.record(status) }
    }

    let archive: SessionArchive
    let settingsManager: SettingsManager
    let health: VO2HealthReader
    let store: VO2EstimateStore
    let calendar: Calendar
    @ObservationIgnored var refreshTask: Task<Void, Never>?
    @ObservationIgnored var pendingRefresh = false
    @ObservationIgnored var lastRefresh: Date?
    @ObservationIgnored private let observers = NotificationTokens()
    @ObservationIgnored var lastRelevantSettings: VO2RelevantSettings?
    /// The last built estimate and person, for the live reading (section 10).
    @ObservationIgnored var lastEstimate: VO2StoredEstimate?
    @ObservationIgnored var lastPerson: VO2Person?
    /// Imported workouts found by the last gather, loaded again by their batch.
    @ObservationIgnored var healthWorkouts: [UUID: HKWorkout] = [:]

    /// A ready estimate is fresh this long when the card appears; changes to
    /// workouts and settings recompute at once through the observers.
    static let freshness: TimeInterval = 300

    /// Weeks and days are counted in UTC on the ISO calendar, so travel or a
    /// change of first weekday never moves a stored week start (section 12).
    nonisolated static var engineCalendar: Calendar {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        return calendar
    }

    init(archive: SessionArchive, settingsManager: SettingsManager, health: VO2HealthReader, store: VO2EstimateStore, calendar: Calendar = engineCalendar) {
        self.archive = archive
        self.settingsManager = settingsManager
        self.health = health
        self.store = store
        self.calendar = calendar
        observers.add(Self.observer(.flowRecoveryArchiveChanged) { [weak self] in self?.refresh() })
        observers.add(Self.observer(.flowRecoverySettingsChanged) { [weak self] in self?.refreshIfRelevantSettingsChanged() })
        observers.observeProtectedDataMayBeAvailable { [weak self] in Task { @MainActor in self?.refresh() } }
    }

    deinit { observers.removeAll() }

    /// `queue: nil`: archive writes post from background threads, and the
    /// block only schedules main-actor work (see `ArchiveSignal`).
    private static func observer(_ name: Notification.Name, _ onChange: @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
            Task { @MainActor in onChange() }
        }
    }

    /// For the card's appearance: recomputes unless a ready estimate is fresh.
    func refreshIfStale() {
        if case .ready = status, let lastRefresh, Date().timeIntervalSince(lastRefresh) < Self.freshness { return }
        refresh()
    }

    /// Recomputes unless a compute is running, in which case one more runs
    /// when it lands.
    func refresh() {
        guard refreshTask == nil else {
            pendingRefresh = true
            return
        }
        let generation = store.generation
        refreshTask = Task { [weak self] in
            await self?.recompute(generation: generation)
            self?.refreshLanded(generation: generation)
        }
    }

    /// Clears the task only if it is still this generation's, then runs the
    /// recompute that was asked for while it ran.
    private func refreshLanded(generation: Int) {
        guard generation == store.generation else { return }
        refreshTask = nil
        lastRefresh = Date()
        guard pendingRefresh else { return }
        pendingRefresh = false
        refresh()
    }

    /// Only the settings the estimate reads start a recompute.
    func refreshIfRelevantSettingsChanged() {
        let relevant = VO2RelevantSettings(settingsManager.settings)
        guard relevant != lastRelevantSettings else { return }
        lastRelevantSettings = relevant
        refresh()
    }

    /// Whether work started under `generation` may still change anything.
    func isCurrent(_ generation: Int) -> Bool {
        generation == store.generation && !Task.isCancelled
    }

    /// "Delete All My Data": the files, any write still on its way, and
    /// everything held in memory.
    func clear() throws {
        refreshTask?.cancel()
        refreshTask = nil
        pendingRefresh = false
        lastRefresh = nil
        lastEstimate = nil
        lastPerson = nil
        lastRelevantSettings = nil
        healthWorkouts = [:]
        status = .computing
        try store.deleteAll()
    }

    private func recompute(generation: Int) async {
        noteSettingsChanges()
        await markWeightsSavedWithoutSource()
        if let needs = setupNeeds(), !needs.isEmpty {
            status = .needsSetup(needs)
            return
        }
        markComputing()
        guard let gathered = await gather(generation: generation, asksQuestions: true) else { return healthReadFailed(generation) }
        guard isCurrent(generation) else { return }
        if let problem = gathered.startProblem {
            debugLog("[VO2] compute stopped: a required value is missing (\(problem))")
            status = .checkValue(problem)
            return
        }
        guard let next = await process(gathered, generation: generation) else { return healthReadFailed(generation) }
        guard isCurrent(generation) else { return }
        debugLog("[VO2] compute finished")
        status = next
    }

    /// Setup is done: the card leaves the setup prompt (or a notice from the
    /// last try) for "Working out" while Apple Health is read. A number
    /// already shown stays until the new one lands.
    private func markComputing() {
        guard !status.showsEstimate else { return }
        if case .needsSetup = status { debugLog("[VO2] setup complete; reading Apple Health") }
        status = .computing
    }

    /// A read that did not answer while still current: an estimate already on
    /// the card stays; otherwise the card says Apple Health could not be read.
    /// The next refresh (the card appearing, a workout saved, a settings
    /// change, the phone unlocking) tries again.
    private func healthReadFailed(_ generation: Int) {
        guard isCurrent(generation) else { return }
        debugLog("[VO2] gave up for now: Apple Health did not answer; retrying on the next refresh", level: .warning)
        if !status.showsEstimate { status = .healthUnavailable }
    }

    /// Section 2: medication, birthday and sex are required; weight is
    /// checked with the other values when the estimate starts.
    func setupNeeds() -> [VO2SetupNeed]? {
        let settings = settingsManager.settings
        var needs: [VO2SetupNeed] = []
        if !settings.vo2MaxEstimate.medicationAnswered { needs.append(.medication) }
        if settings.birthday == nil { needs.append(.birthday) }
        if settings.biologicalSex == nil || settings.biologicalSex == .other { needs.append(.sex) }
        return needs
    }
}

extension VO2CoordinatorStatus {
    /// A number, or the medication notice, that a later compute replaces
    /// without the card going back to "Working out".
    var showsEstimate: Bool {
        switch self {
        case .ready, .hiddenForMedication: true
        case .computing, .needsSetup, .checkValue, .healthUnavailable: false
        }
    }
}

/// The settings the estimate depends on.
struct VO2RelevantSettings: Equatable {
    var birthday: Date?
    var sex: UserSettings.BiologicalSex?
    var maxHR: Int?
    var bodyWeightKg: Double?
    var estimate: VO2MaxEstimateSettings

    init(_ settings: UserSettings) {
        birthday = settings.birthday
        sex = settings.biologicalSex
        maxHR = settings.maxHR
        bodyWeightKg = settings.bodyWeightKg
        estimate = settings.vo2MaxEstimate
    }
}

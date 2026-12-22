@testable import Emuqu
import XCTest

/// The zones, max heart rate and energy a device that pulled a workout from
/// iCloud works out again from its own settings
/// (`WorkoutProfileFiguresRestore`), and the queue that holds a workout
/// until they are settled (`PulledWorkoutFiguresQueue`).
@MainActor
final class PulledWorkoutFiguresTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// A copy pulled from iCloud arrives without the zones, max and energy
    /// the upload left out; the device that pulled it works them out from
    /// its own settings at the max in effect on the workout's date, and
    /// records that they rest on Apple Health. The calorie rate is over the
    /// active time, as at Stop, not the wall clock with its pauses.
    func testAPulledWorkoutGetsItsProfileFiguresWorkedOutAgain() throws {
        let settings = healthFilledSettings()
        let rows = (0 ..< 120).map { WorkoutSample(offsetSec: $0, heartRate: 140, mets: 6) }
        var run = makeWalk(pedometerOffsets: [])
        run.workoutMetadata?.samples = rows
        run.workoutMetadata?.activeSeconds = 1_200
        run.workoutMetadata?.analysisSnapshot = WorkoutAnalysisSnapshot()
        run.workoutMetadata?.maxHeartRateFromAppleHealth = true
        run.workoutMetadata?.bodyWeightFromAppleHealth = true
        var pulled = CloudSessionPayload.uploadable(run)
        XCTAssertTrue(WorkoutProfileFiguresRestore.needsZones(pulled))
        XCTAssertTrue(WorkoutProfileFiguresRestore.needsEnergy(pulled))

        XCTAssertEqual(WorkoutProfileFiguresRestore.restoreZones(on: &pulled, settings: settings), .restored)
        let maxHR = MaxHeartRate.effective(userEntered: nil, birthday: settings.birthday, reference: run.startDate, calendar: .current)
        let expected = WorkoutAnalysisSnapshotBuilder.heartRateZones(samples: rows, userMaxHR: maxHR)
        XCTAssertEqual(pulled.workoutMetadata?.analysisSnapshot?.hrZoneSeconds, expected.seconds)
        XCTAssertEqual(pulled.aiContext?[HealthDataShaping.maxHeartRateContextKey], String(maxHR))
        XCTAssertEqual(pulled.workoutMetadata?.maxHeartRateFromAppleHealth, true)

        let weight = BodyWeightInEffect.SavedWeight(kg: 93, restsOnAppleHealth: true)
        XCTAssertTrue(WorkoutProfileFiguresRestore.restoreEnergy(weight, on: &pulled))
        let metadata = try XCTUnwrap(pulled.workoutMetadata)
        let kcal = try XCTUnwrap(WorkoutEnergy.savedKilocalories(of: metadata, bodyWeightKg: 93))
        XCTAssertEqual(try XCTUnwrap(metadata.activeKilocalories), kcal, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(metadata.analysisSnapshot?.estimatedTotalCalories), kcal, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(metadata.analysisSnapshot?.calorieRatePerHour), kcal * 3, accuracy: 0.01, "20 active minutes")
        XCTAssertEqual(metadata.bodyWeightFromAppleHealth, true)
        XCTAssertNil(CloudSessionPayload.uploadable(pulled).workoutMetadata?.analysisSnapshot?.hrZoneSeconds, "still kept off iCloud")
    }

    /// Without a max heart rate or birthday in this device's settings the
    /// zones wait, rather than binning at a default max; a workout whose
    /// zones were never left out, or whose heart rate Apple Health partly
    /// supplied, is left as it is.
    func testAPulledWorkoutsZonesWaitForTheProfileAndSkipCopiesTheUploadKept() {
        var run = makeWalk(pedometerOffsets: [])
        run.workoutMetadata?.samples = (0 ..< 60).map { WorkoutSample(offsetSec: $0, heartRate: 140) }
        run.workoutMetadata?.analysisSnapshot = WorkoutAnalysisSnapshot()
        XCTAssertEqual(WorkoutProfileFiguresRestore.restoreZones(on: &run, settings: UserSettings()), .waitingForProfile)
        var halfTyped = UserSettings()
        halfTyped.maxHR = 18
        XCTAssertEqual(WorkoutProfileFiguresRestore.restoreZones(on: &run, settings: halfTyped), .waitingForProfile, "a max the app does not accept")

        var marked = run
        marked.workoutMetadata?.maxHeartRateFromAppleHealth = false
        XCTAssertEqual(WorkoutProfileFiguresRestore.restoreZones(on: &marked, settings: healthFilledSettings()), .notNeeded)

        var watchHR = run
        watchHR.workoutMetadata?.healthKitHROffsets = [3]
        XCTAssertEqual(WorkoutProfileFiguresRestore.restoreZones(on: &watchHR, settings: healthFilledSettings()), .notNeeded)
    }

    /// The mark is worked out on the workout's date. A birthday from Apple
    /// Health that gives the default 180 today gave 181 a year ago, so a
    /// workout from then rests on Apple Health.
    func testAPulledWorkoutsMaxIsMarkedOnTheWorkoutsDate() throws {
        let now = Date()
        var settings = UserSettings()
        settings.birthday = Calendar.current.date(byAdding: .day, value: -10, to: try XCTUnwrap(Calendar.current.date(byAdding: .year, value: -40, to: now)))
        settings.profileFieldsFromHealth = [.birthday]
        XCTAssertEqual(settings.effectiveMaxHR, MaxHeartRate.defaultWithoutBirthday, "the premise: today's max is the default")
        var run = HRVSession(startDate: try XCTUnwrap(Calendar.current.date(byAdding: .year, value: -1, to: now)), sessionType: .workout)
        run.workoutMetadata = makeWalk(pedometerOffsets: []).workoutMetadata
        run.aiContext = [:]
        run.workoutMetadata?.samples = (0 ..< 60).map { WorkoutSample(offsetSec: $0, heartRate: 140) }
        run.workoutMetadata?.analysisSnapshot = WorkoutAnalysisSnapshot()
        XCTAssertEqual(WorkoutProfileFiguresRestore.restoreZones(on: &run, settings: settings), .restored)
        XCTAssertEqual(run.aiContext?[HealthDataShaping.maxHeartRateContextKey], "181")
        XCTAssertEqual(run.workoutMetadata?.maxHeartRateFromAppleHealth, true)
    }

    /// A workout still waiting goes to the back of its queue however many
    /// passes it waits, and leaves it only once settled.
    func testAPulledWorkoutWaitingForItsFiguresIsNeverDropped() throws {
        let waiting = UUID()
        let other = UUID()
        let name = "PulledWorkoutFiguresTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        let queue = PulledWorkoutFiguresQueue(defaults: defaults)
        queue.adding([waiting, other])
        for _ in 0 ..< 20 { queue.deferring([waiting]) }
        XCTAssertEqual(queue.adding([]), [other, waiting])
        queue.removing([waiting])
        XCTAssertEqual(queue.adding([]), [other])
    }

    /// A workout the archive could not read waits for a later pass: a
    /// failed read is not an answer that it is gone. One the archive no
    /// longer holds, or that needs nothing, is settled. One missing only
    /// its zones waits while this device has no profile; one missing its
    /// energy is restored whatever the profile.
    func testAWorkoutTheArchiveCouldNotReadWaits() {
        let profile = healthFilledSettings()
        XCTAssertTrue(isWaiting(.unreadable, profile))
        XCTAssertTrue(isSettled(.notArchived, profile))
        XCTAssertTrue(isSettled(.stored(HRVSession(startDate: start)), profile), "a night needs nothing")

        var zonesOnly = makeWalk(pedometerOffsets: [1])
        zonesOnly.workoutMetadata?.analysisSnapshot = WorkoutAnalysisSnapshot()
        XCTAssertTrue(WorkoutProfileFiguresRestore.needsZones(zonesOnly))
        XCTAssertFalse(WorkoutProfileFiguresRestore.needsEnergy(zonesOnly), "the premise: pedometer rows keep the energy off")
        XCTAssertTrue(isWaiting(.stored(zonesOnly), UserSettings()))
        XCTAssertFalse(isWaiting(.stored(zonesOnly), profile))

        var energy = makeWalk(pedometerOffsets: [])
        energy.workoutMetadata?.analysisSnapshot = WorkoutAnalysisSnapshot()
        XCTAssertTrue(WorkoutProfileFiguresRestore.needsEnergy(energy))
        XCTAssertFalse(isWaiting(.stored(energy), UserSettings()))
        XCTAssertFalse(isSettled(.stored(energy), UserSettings()))
    }

    /// An older workout is saved at the weight in effect on its date: a
    /// Settings weight the VO2max estimate has not dated yet is dated when
    /// it is read, not on the older workout's start.
    func testAnOlderWorkoutIsNotSavedAtAWeightTypedToday() throws {
        let june = Date(timeIntervalSince1970: 1_748_736_000)
        var settings = UserSettings()
        settings.vo2MaxEstimate.typedWeights = [VO2SettingsWeight(date: .distantPast, value: 80, filledFromAppleHealth: false)]
        settings.bodyWeightKg = 90
        let weights = WorkoutEnergyWriteBack.settingsWeights(settings, datingCurrentOn: Date())
        XCTAssertEqual(try XCTUnwrap(BodyWeightInEffect.savedWeight(on: june, settings: weights, appleHealth: [])).kg, 80)
        let datedOnTheWorkout = WorkoutEnergyWriteBack.settingsWeights(settings, datingCurrentOn: june)
        XCTAssertEqual(try XCTUnwrap(BodyWeightInEffect.savedWeight(on: june, settings: datedOnTheWorkout, appleHealth: [])).kg, 90, "the premise")
    }

    /// A walk with rows whose METs may be the pedometer's keeps its energy
    /// off: those rows' readings stayed on the device that recorded it.
    func testAPulledWorkoutWithPedometerRowsGetsNoEnergy() {
        var run = makeWalk(pedometerOffsets: [1])
        XCTAssertFalse(WorkoutProfileFiguresRestore.needsEnergy(run))
        XCTAssertFalse(WorkoutProfileFiguresRestore.restoreEnergy(.init(kg: 80, restsOnAppleHealth: false), on: &run))
    }

    // MARK: - Helpers

    private func isWaiting(_ read: ArchivedSessionRead, _ settings: UserSettings) -> Bool {
        if case .waiting = WorkoutProfileFiguresRestore.step(for: read, settings: settings) { return true }
        return false
    }

    private func isSettled(_ read: ArchivedSessionRead, _ settings: UserSettings) -> Bool {
        if case .settled = WorkoutProfileFiguresRestore.step(for: read, settings: settings) { return true }
        return false
    }

    /// Settings whose birthday and weight Apple Health filled in.
    private func healthFilledSettings() -> UserSettings {
        var settings = UserSettings()
        settings.birthday = Calendar.current.date(byAdding: .year, value: -61, to: Date())
        settings.bodyWeightKg = 93
        settings.profileFieldsFromHealth = [.birthday, .bodyWeight]
        return settings
    }

    /// A 32-minute walk of three rows; the rows at `pedometerOffsets` carry
    /// the pedometer's pace.
    private func makeWalk(pedometerOffsets: [Int]) -> HRVSession {
        var metadata = WorkoutMetadata(sport: .walk)
        metadata.distanceMeters = 3_200
        metadata.distanceSource = .gps
        metadata.pedometerOffsets = pedometerOffsets
        metadata.samples = (0 ..< 3).map { second in
            WorkoutSample(offsetSec: second, heartRate: 110, distanceMeters: Double(second) * 2, paceSecPerKm: 600, mets: 3.5)
        }
        var session = HRVSession(startDate: start, sessionType: .workout)
        session.endDate = start.addingTimeInterval(1_920)
        session.workoutMetadata = metadata
        session.aiContext = ["sport": Sport.walk.rawValue]
        return session
    }
}

// MARK: - The queue's pass over an archive

/// One pass of `restoreFiguresOfPulledWorkouts` over a temporary archive:
/// what leaves the queue, what waits, and what is written. Built over a
/// temporary archive, baseline file, settings file and a mock HealthKit,
/// never the app's own stores: a profile written to the app's settings would
/// start the host's own VO2max recompute while the pass runs.
@MainActor
final class PulledWorkoutFiguresPassTests: XCTestCase {
    private lazy var directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("PulledWorkoutFiguresPassTests-\(UUID().uuidString)", isDirectory: true)
    private lazy var archive = SessionArchive(
        directory: directory,
        sleepScheduleProvider: { SleepSchedule(bedtimeHour: 22, bedtimeMinute: 0, sleepHours: 8.0) },
        sessionMergeModeProvider: { .off }
    )
    private let ownedCollector = TestOwned<RRCollector>()
    private var collector: RRCollector {
        ownedCollector { makeCollector() }
    }

    private lazy var settingsManager = SettingsManager(settingsURL: directory.appendingPathComponent("user_settings.json"))
    /// A defaults suite of each test's own, set in `setUp`.
    private var queue = PulledWorkoutFiguresQueue(defaults: .standard)

    override func setUp() async throws {
        try await super.setUp()
        let name = "PulledWorkoutFiguresPassTests.\(UUID().uuidString)"
        queue = PulledWorkoutFiguresQueue(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
    }

    override func tearDown() async throws {
        defer { ownedCollector.release() }
        _ = settingsManager.flushPendingWritesSynchronously()
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            // swallow-ok: a test that archived nothing leaves no directory.
        }
        try await super.tearDown()
    }

    /// A workout missing only its zones waits while this device has no
    /// profile, with its copy untouched; a session the archive does not hold
    /// and a night leave the queue. Once a birthday is entered, the next pass
    /// restores the zones and the workout leaves the queue.
    func testAWaitingWorkoutIsRestoredOnceTheProfileArrives() async throws {
        var settings = settingsManager.settings
        settings.maxHR = nil
        settings.birthday = nil
        settingsManager.settings = settings
        let workout = zonesOnlyWorkout()
        let night = HRVSession(startDate: Date(timeIntervalSince1970: 1_800_000_000))
        try archive.archive(workout)
        try archive.archive(night)
        let reanalysis = makeReanalysis()

        await reanalysis.restoreFiguresOfPulledWorkouts([workout.id, night.id, UUID()])
        XCTAssertEqual(queue.adding([]), [workout.id])
        XCTAssertNil(try archive.retrieve(workout.id)?.workoutMetadata?.analysisSnapshot?.hrZoneSeconds)

        settings.birthday = Calendar.current.date(byAdding: .year, value: -40, to: Date())
        settingsManager.settings = settings
        await reanalysis.restoreFiguresOfPulledWorkouts([])
        XCTAssertEqual(queue.adding([]), [])
        XCTAssertNotNil(try archive.retrieve(workout.id)?.workoutMetadata?.analysisSnapshot?.hrZoneSeconds)
    }

    /// A walk whose rows' METs may be the pedometer's, so only its zones are
    /// missing.
    private func zonesOnlyWorkout() -> HRVSession {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var metadata = WorkoutMetadata(sport: .walk)
        metadata.pedometerOffsets = [0]
        metadata.samples = (0 ..< 60).map { WorkoutSample(offsetSec: $0, heartRate: 140) }
        metadata.analysisSnapshot = WorkoutAnalysisSnapshot()
        var session = HRVSession(startDate: start.addingTimeInterval(3_600), sessionType: .workout)
        session.endDate = session.startDate.addingTimeInterval(600)
        session.workoutMetadata = metadata
        return session
    }

    private func makeCollector() -> RRCollector {
        let rawBackup = RawRRBackup(directory: directory.appendingPathComponent(AppConfig.backupDirectoryName, isDirectory: true))
        let tracker = BaselineTracker(baselineFile: directory.appendingPathComponent("HRVBaseline.json"))
        let acceptance = SessionAcceptanceService(
            archive: archive, healthKit: MockHealthKitService(), baselineTracker: tracker, rawBackup: rawBackup,
            onCloudSync: { _ in }, onCloudDelete: { _ in }
        )
        return RRCollector(
            polarManager: PolarManager(), healthKit: HealthKitManager.forTests(settingsProvider: { [settingsManager] in settingsManager.settingsSnapshot }),
            archive: archive, rawBackup: rawBackup,
            baselineTracker: tracker, settingsManager: settingsManager, acceptanceService: acceptance,
            services: CollectorServices(.current)
        )
    }

    private func makeReanalysis() -> SessionReanalysisCoordinator {
        AppDependencies.makeSessionReanalysis(SessionReanalysisParts(
            archive: archive, healthKit: collector.healthKit, scoring: collector.scoring,
            archiveSignal: collector.archiveSignal, cloudSync: collector.cloudSyncManager,
            trainingMetricsCache: { AppDependencies.current.analysis.trainingMetricsCache },
            invalidateZones: { _ in },
            adoptRewrite: { _ in },
            pulledFigures: queue
        ))
    }
}

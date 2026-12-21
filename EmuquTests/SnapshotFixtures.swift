import CoreLocation
@testable import Emuqu
import Foundation
import XCTest

/// Frozen inputs shared by the snapshot suites.
///
/// Every value here is a closed-form function of its index or a literal, and
/// every date is anchored. A snapshot built from `Date()` or from live settings
/// renders differently tomorrow, and a suite that fails for reasons unrelated
/// to the change under test is one people learn to ignore.
///
/// Centralised so the snapshot suites do not each grow their own copy of the
/// same session builder.
enum SnapshotFixtures {
    /// 08:00:00 UTC on 1 June 2021.
    static let anchor = Date(timeIntervalSince1970: 1_622_534_400)

    /// Noon in America/Chicago on 1 June 2021, after the fixture overnight
    /// ends: the "today" a screen that lays itself out from today is given
    /// (`EnvironmentValues.currentDate`).
    static let today = anchor.addingTimeInterval(9 * 3600)

    static let sessionId =
        UUID(uuidString: "00000000-0000-0000-0000-00000000C0DE") ?? UUID()

    /// What the earlier Elite HRV importer stored: RMSSD 45 from the file,
    /// SDSD set to RMSSD, SDNN and pNN50 from RMSSD, and a stress index
    /// and readiness made from RMSSD.
    static func legacyEliteImportResult(
        beats: Int = 300, minHR: Double = 50, maxHR: Double = 100
    ) -> HRVAnalysisResult {
        HRVAnalysisResult(
            windowStart: 0, windowEnd: beats,
            timeDomain: TimeDomainMetrics(
                meanRR: 900, sdnn: 81, rmssd: 45, pnn50: 50, sdsd: 45, meanHR: 66.7, sdHR: 3,
                minHR: minHR, maxHR: maxHR, triangularIndex: nil
            ),
            frequencyDomain: nil,
            nonlinear: NonlinearMetrics(
                sd1: 31.8, sd2: 111, sd1Sd2Ratio: 0.29, sampleEntropy: nil, approxEntropy: nil,
                dfaAlpha1: nil, dfaAlpha2: nil, dfaAlpha1R2: nil
            ),
            ansMetrics: ANSMetrics(
                stressIndex: 18.2, pnsIndex: nil, snsIndex: nil, readinessScore: 6.5, respirationRate: nil,
                nocturnalHRDip: nil, daytimeRestingHR: nil, nocturnalMedianHR: nil
            ),
            artifactPercentage: 0, cleanBeatCount: beats, analysisDate: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    /// A plausible overnight RR series: respiratory sway, a slow downward HR
    /// drift, and two ectopic beats so artifact handling has something to draw.
    static func rrSeries(beats: Int = 600) -> RRSeries {
        var t: Int64 = 0
        var points: [RRPoint] = []
        for i in 0 ..< beats {
            let phase = Double(i) / 12.0
            let drift = 60.0 * (Double(i) / Double(beats))
            var rr = 950.0 + drift + 45.0 * sin(phase)
            if i == 200 || i == 401 { rr *= 0.55 }
            let ms = Int(rr.rounded())
            points.append(RRPoint(t_ms: t, rr_ms: ms))
            t += Int64(ms)
        }
        return RRSeries(points: points, sessionId: sessionId, startDate: anchor)
    }

    static func analysisResult() -> HRVAnalysisResult {
        var result = HRVAnalysisResult(
            windowStart: 100, windowEnd: 400,
            timeDomain: TimeDomainMetrics(
                meanRR: 60_000.0 / 58.0, sdnn: 54.0, rmssd: 45.0, pnn50: 20.0,
                sdsd: 42.75, meanHR: 58.0, sdHR: 3.0, triangularIndex: 12.0
            ),
            frequencyDomain: FrequencyDomainMetrics(
                vlf: 500, lf: 800, hf: 666.67, lfHfRatio: 1.2, totalPower: 2100
            ),
            nonlinear: NonlinearMetrics(
                sd1: 32.0, sd2: 48.0, sd1Sd2Ratio: 0.67,
                sampleEntropy: 1.5, approxEntropy: 1.2,
                dfaAlpha1: 0.95, dfaAlpha2: 0.85, dfaAlpha1R2: 0.95
            ),
            ansMetrics: ANSMetrics(
                stressIndex: 120, pnsIndex: 1.5, snsIndex: -0.5,
                readinessScore: 7.0, respirationRate: 14.0,
                nocturnalHRDip: 12.0, daytimeRestingHR: 65.0, nocturnalMedianHR: 57.0
            ),
            artifactPercentage: 3.0,
            cleanBeatCount: 290,
            analysisDate: anchor
        )
        result.isConsolidated = true
        result.isOrganizedRecovery = true
        result.windowHRStability = 0.04
        return result
    }

    /// A completed overnight reading with analysis attached.
    static func overnightSession(dayOffset: Int = 0) -> HRVSession {
        let start = anchor.addingTimeInterval(Double(dayOffset) * 86_400)
        var session = HRVSession(startDate: start, sessionType: .overnight)
        session.endDate = start.addingTimeInterval(8 * 3600)
        session.state = .complete
        session.rrSeries = rrSeries()
        session.analysisResult = analysisResult()
        // HRVSession.recoveryScore is on the 0–10 scale (the views show ×10),
        // so 7.2 renders as a recovery score of 72.
        session.recoveryScore = 7.2
        return session
    }

    /// A 40-minute run with a climb, an HR ramp and a decaying alpha-1.
    static func workoutSamples(count: Int = 240) -> [WorkoutSample] {
        (0 ..< count).map { i in
            let frac = Double(i) / Double(count)
            return WorkoutSample(
                offsetSec: i * 10,
                heartRate: Int(120 + 40 * frac),
                distanceMeters: Double(i) * 45,
                paceSecPerKm: 300 - 40 * frac,
                cadenceStepsPerMin: 168 + 6 * (frac - 0.5),
                altitudeMeters: 100 + 60 * frac,
                alpha1: 1.15 - 0.6 * frac,
                mets: 8 + 4 * frac,
                powerWatts: Int(220 + 60 * frac)
            )
        }
    }

    static func workoutSession(start: Date = anchor) -> HRVSession {
        var meta = WorkoutMetadata(sport: .run)
        meta.samples = workoutSamples()
        meta.distanceMeters = 10_800
        meta.elevationGainMeters = 60
        meta.elevationLossMeters = 12
        var session = HRVSession(startDate: start, sessionType: .workout)
        session.endDate = start.addingTimeInterval(2_400)
        session.state = .complete
        session.workoutMetadata = meta
        return session
    }

    /// A short GPS track: a straight run east with a gentle climb.
    static func track(points: Int = 40) -> [CLLocation] {
        (0 ..< points).map { i in
            CLLocation(
                coordinate: CLLocationCoordinate2D(
                    latitude: 51.5074, longitude: -0.1278 + Double(i) * 0.0004
                ),
                altitude: 20 + Double(i) * 1.5,
                horizontalAccuracy: 5, verticalAccuracy: 8,
                timestamp: anchor.addingTimeInterval(Double(i) * 10)
            )
        }
    }
}

// MARK: - Detail-screen inputs

extension SnapshotFixtures {
    /// An overnight sleep record with a normal architecture split.
    static func sleepData() -> SleepData {
        SleepData(
            date: anchor,
            sleepStart: anchor.addingTimeInterval(600),
            sleepEnd: anchor.addingTimeInterval(8 * 3600),
            totalSleepMinutes: 400,
            inBedMinutes: 420,
            deepSleepMinutes: 80,
            remSleepMinutes: 90,
            awakeMinutes: 20,
            sleepEfficiency: 95,
            boundarySource: .recordingBounds
        )
    }

    /// Overnight vitals, each slightly off its baseline so the deltas render
    /// rather than collapsing to "no change".
    static func recoveryVitals() -> RecoveryVitals {
        RecoveryVitals(
            respiratoryRate: 14.2,
            respiratoryRateBaseline: 13.8,
            oxygenSaturation: 96.5,
            oxygenSaturationMin: 93.0,
            wristTemperature: 0.3,
            wristTemperatureBaseline: 0.0,
            restingHeartRate: 52.0
        )
    }
}

// MARK: - Hermetic environment

extension SnapshotFixtures {
    /// An empty archive no other suite writes to, so a screen that lists
    /// sessions renders the same picture whatever the shared archive holds.
    static let emptyArchiveDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("SnapshotFixtures-EmptyArchive", isDirectory: true)

    /// A collector over `emptyArchiveDirectory` instead of the app's archive,
    /// with a baseline of its own there too: the dashboard gates its verdict
    /// on the baseline's night count, which the app's baseline would set to
    /// whatever the simulator running the tests has recorded.
    /// A test that needs nights in the baseline passes a tracker of its own.
    /// Its settings are those in force, which inside a render are the
    /// render's own (`SnapshotTesting.isolatedDependencies`); a test that
    /// builds one outside a render passes settings of its own, as the app's
    /// would be the host's.
    @MainActor
    static func collector(
        baselineTracker: BaselineTracker? = nil,
        settingsManager: SettingsManager = AppDependencies.current.app.settingsManager
    ) -> RRCollector {
        let archive = SessionArchive(directory: emptyArchiveDirectory)
        let hermetic = AppDependencies()
        hermetic.overrides.sessionArchive = archive
        hermetic.overrides.settingsManager = settingsManager
        hermetic.overrides.baselineTracker = baselineTracker ?? BaselineTracker(
            baselineFile: emptyArchiveDirectory.appendingPathComponent("HRVBaseline.json")
        )
        return RRCollector(
            polarManager: polarManager(),
            healthKit: HealthKitManager.forTests(settingsProvider: { [settingsManager] in settingsManager.settingsSnapshot }),
            archive: archive,
            rawBackup: TestCollectorStores.rawBackup(in: emptyArchiveDirectory),
            baselineTracker: hermetic.collection.baselineTracker,
            settingsManager: settingsManager,
            services: CollectorServices(hermetic)
        )
    }
}

extension SnapshotFixtures {
    /// A Polar manager that knows no strap and has never connected one. A new
    /// manager loads the pairings saved on the device, which on a test host
    /// are whatever the suites run before it paired; they are cleared here in
    /// memory only, so nothing saved is changed.
    @MainActor
    static func polarManager() -> PolarManager {
        let polar = PolarManager()
        polar.pairings.knownDevices = []
        polar.pairings.lastConnectedTime = nil
        return polar
    }

    /// The sync manager a container over `emptyArchiveDirectory` builds: its
    /// upload queue sits beside that archive, so it holds nothing. The app's
    /// counts the uploads other suites queued.
    @MainActor
    static func syncManager() -> CloudKitSyncManager {
        let hermetic = AppDependencies()
        hermetic.overrides.sessionArchive = SessionArchive(directory: emptyArchiveDirectory)
        return hermetic.storage.cloudKitSyncManager
    }
}

extension XCTestCase {
    /// The health disclaimer, accepted or not, for this test; restored
    /// afterwards. The flag is kept in `UserDefaults`, so on a test host it
    /// holds whatever that simulator or an earlier suite left, and it decides
    /// whether the disclaimer is shown as the first-launch gate.
    @MainActor
    func useHealthDisclaimerAccepted(_ value: Bool) {
        let settings = SettingsManager.shared
        let saved = settings.hasAcceptedDisclaimer
        settings.hasAcceptedDisclaimer = value
        addTeardownBlock { @MainActor in settings.hasAcceptedDisclaimer = saved }
    }

    /// The assistant's data-handling notice, accepted or not, for this test;
    /// restored afterwards. Also kept in `UserDefaults`; it decides whether
    /// the coach opens on the notice or on its home.
    @MainActor
    func useAssistantDisclaimerAccepted(_ value: Bool) {
        let model = AppDependencies.current.assistant.assistantViewModel
        let saved = model.hasAcceptedDisclaimer
        model.hasAcceptedDisclaimer = value
        addTeardownBlock { @MainActor in model.hasAcceptedDisclaimer = saved }
    }

    /// Puts a container in force for this test whose settings are its own,
    /// on fresh-install defaults, in a temporary file; every other service is
    /// the app's. Code the test runs outside a render then reads these rather
    /// than the host's, and the host's settings, and the listeners that act
    /// on every write to them, are never touched. A render puts its own
    /// isolated container in force over this one.
    @MainActor
    func useDefaultSettings() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DefaultSettings-\(UUID().uuidString)", isDirectory: true)
        let settings = SettingsManager(settingsURL: directory.appendingPathComponent("user_settings.json"))
        let dependencies = AppDependencies()
        dependencies.overrides.settingsManager = settings
        let installed = AppDependencies.install(dependencies)
        addTeardownBlock { @MainActor in
            installed.end()
            _ = settings.flushPendingWritesSynchronously()
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: the folder is temporary and may never have been created.
            }
        }
    }
}

extension XCTestCase {
    /// Empties the dashboard's cold-start cache for this test and puts back
    /// what it held afterwards. With no sessions the dashboard paints the
    /// last score it cached, which on the machine running the tests is
    /// whatever that simulator last showed; the cache has no injectable
    /// instance, so this is how an empty-dashboard snapshot stops depending
    /// on it.
    @MainActor
    func useEmptyDashboardCache() {
        let cache = AppDependencies.current.storage.uiStateCache
        let saved = (dashboard: cache.dashboard, fitness: cache.fitness)
        cache.forgetAfterPurge()
        addTeardownBlock { @MainActor in
            if let dashboard = saved.dashboard { cache.setDashboard(dashboard) }
            if let fitness = saved.fitness { cache.setFitness(fitness) }
        }
    }
}

// MARK: - Log screens

extension SnapshotFixtures {
    /// A container whose debug logger holds a few fixed lines, two of them
    /// problems the error catalog lists, in place of the process's own log.
    @MainActor
    static func loggedDependencies() -> AppDependencies {
        let entries: [DebugLogger.LogEntry] = [
            .init(timestamp: anchor.addingTimeInterval(60), message: "[Archive] Loaded 12 sessions from archive",
                  category: "SessionArchive", level: .info),
            .init(timestamp: anchor.addingTimeInterval(120), message: "[Baseline] Loaded 12 data points, baseline: available",
                  category: "BaselineTracker", level: .info),
            .init(timestamp: anchor.addingTimeInterval(180), message: "[HealthKit] Sleep query returned no samples for the night",
                  category: "HealthKitManager", level: .warning),
            .init(timestamp: anchor.addingTimeInterval(240), message: "[CloudKit] Upload failed: the network is unavailable",
                  category: "CloudKitSyncManager", level: .error)
        ]
        let dependencies = AppDependencies()
        dependencies.overrides.debugLogger = DebugLogger(inMemory: entries)
        return dependencies
    }
}

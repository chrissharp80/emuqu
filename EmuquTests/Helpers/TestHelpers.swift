@testable import Emuqu
import MachO
import XCTest

// MARK: - Waiting on work in the background

/// How long a test waits for background work before it gives up. The
/// deadlines in this target were written for a plain run; under Thread
/// Sanitizer every access is instrumented and the whole suite shares one
/// process, so the same work can take many times longer and a deadline sized
/// for a plain run fails a correct test. `s(_:)` widens a deadline on a
/// sanitized run and leaves it as written otherwise. Only a wait for
/// something that should happen is widened; a wait asserting that something
/// does not happen (an inverted expectation) keeps its window.
enum TestTiming {
    /// The widening on a sanitized run.
    static let sanitizedScale: Double = 10

    /// Whether this process runs under Thread Sanitizer:
    /// `check_thread_sanitizer.sh` hands the runner `TSAN_OPTIONS`, and an
    /// Xcode run with the sanitizer on loads its runtime.
    static let isSanitized: Bool = {
        if ProcessInfo.processInfo.environment["TSAN_OPTIONS"] != nil { return true }
        for index in 0 ..< _dyld_image_count() {
            if let name = _dyld_get_image_name(index), String(cString: name).contains("clang_rt.tsan") { return true }
        }
        return false
    }()

    /// `seconds` as written, widened on a sanitized run.
    static func s(_ seconds: TimeInterval) -> TimeInterval {
        isSanitized ? seconds * sanitizedScale : seconds
    }
}

// MARK: - Objects a test case builds

/// An object a test case builds on first use and drops in `tearDown`.
///
/// XCTest keeps every test case it ran until the whole run ends, so an object
/// a test case stores (a collector, a sync manager, a view model) stays
/// alive through every later test and keeps reacting to the process's
/// notices: archive changes, re-upload requests, account changes. Built and
/// held here, it goes when its test does (`release()`).
final class TestOwned<Value: AnyObject> {
    private var value: Value?

    /// The held object, built by `build` when there is none.
    func callAsFunction(_ build: () -> Value) -> Value {
        if let value { return value }
        let built = build()
        value = built
        return built
    }

    /// Drop the held object; the next use builds another.
    func release() {
        value = nil
    }
}

// MARK: - Shared Test Data Generators

/// Create realistic RR points with sine-wave variability (deterministic).
/// - Parameters:
///   - count: Number of RR points to generate.
///   - meanRR: Mean RR interval in milliseconds (default 800).
///   - startMs: Starting timestamp in milliseconds (default 0).
/// - Returns: Array of RRPoint with physiologically clamped intervals.
func createRealisticPoints(count: Int, meanRR: Int = 800, startMs: Int64 = 0) -> [RRPoint] {
    var points: [RRPoint] = []
    var tMs = startMs
    for i in 0 ..< count {
        let variation = Int(sin(Double(i) / 50.0) * 40)
        let rr = max(300, meanRR + variation)
        points.append(RRPoint(t_ms: tMs, rr_ms: rr))
        tMs += Int64(rr)
    }
    return points
}

/// Create uniform RR points (no variability).
/// - Parameters:
///   - count: Number of RR points to generate.
///   - rrMs: Fixed RR interval in milliseconds (default 800).
/// - Returns: Array of RRPoint with identical intervals.
func createUniformPoints(count: Int, rrMs: Int = 800) -> [RRPoint] {
    (0 ..< count).map { i in
        RRPoint(t_ms: Int64(i) * Int64(rrMs), rr_ms: rrMs)
    }
}

/// Build clean artifact flags for every point.
/// - Parameter count: Number of flags to generate.
/// - Returns: Array of clean ArtifactFlags.
/// Now, on a whole second. A workout fixture whose GPS fix times are
/// encoded (to a tenth of a second) and whose samples sit on whole seconds
/// starts here, so a fix lands on the sample it was taken with whatever the
/// clock's fraction when the test runs.
func wholeSecondNow() -> Date {
    Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
}

func cleanFlags(count: Int) -> [ArtifactFlags] {
    Array(repeating: ArtifactFlags.clean, count: count)
}

// MARK: - Language

extension XCTestCase {
    /// Sets the app's language to English for the rest of this test and
    /// registers a teardown that puts the previous choice back.
    ///
    /// Copy reaches the screen through `LanguageManager.appBundle`, which
    /// follows the host's language unless the user picked one. A test that
    /// asserts English text, or renders a snapshot reference recorded in
    /// English, calls this first so it passes on a host set to any language.
    @MainActor
    func pinEnglishLanguage() {
        guard LanguageManager.appLocale.language.languageCode != .english else { return }
        let original = AppLanguage.current
        LanguageManager.shared.setLanguage(.en)
        addTeardownBlock { @MainActor in LanguageManager.shared.setLanguage(original) }
    }

    /// Fails the test, and stops it, when the app's encryption key is out of
    /// reach. Every runner is expected to have it
    /// (`EncryptionManagerTests.testIsAvailable`), so this is a failure, not
    /// a skip: an assertion behind `if EncryptionManager.shared.isAvailable`
    /// passed silently on a runner without the key, and `XCTSkip` would hide
    /// the same thing behind the skip budget.
    func requireEncryptionKey(file: StaticString = #filePath, line: UInt = #line) throws {
        let available: Bool? = EncryptionManager.shared.isAvailable ? true : nil
        _ = try XCTUnwrap(available, "The encryption key is unavailable on this runner", file: file, line: line)
    }
}

/// Keys of the app host's own `UserDefaults.standard`, set aside for a test.
///
/// `setAside(_:)` takes the host's value of every key and removes it;
/// `restore()` puts the values back and removes whatever the test left. Call
/// `restore()` from `tearDown`, after the test's own clean-up (teardown
/// blocks run before `tearDown`).
struct HostDefaults {
    /// `PersistedRecordingState`: the atomic record `load()` reads first,
    /// the legacy three it migrates from, and the dismissed-prompt list
    /// `clear()` wipes. A test that clears them and does not put them back
    /// erases the marker of a recording the host was interrupted in, so the
    /// next launch never offers to recover it.
    static let recordingState = [
        UserDefaultsKeys.persistedRecordingState,
        UserDefaultsKeys.activeRecordingStartTime,
        UserDefaultsKeys.activeRecordingSessionId,
        UserDefaultsKeys.activeRecordingSessionType,
        "RRCollector.dismissedInterruptedSessionIds"
    ]

    /// Which iCloud account this device syncs with, last synced with, and why
    /// the app stopped sync (`CloudAccountIdentity`).
    static let cloudAccountIdentity = [
        CloudAccountIdentity.recordedKey,
        CloudAccountIdentity.lastSyncedKey,
        CloudAccountIdentity.stopReasonKey
    ]

    /// The sync bookkeeping `CloudKitSyncManager.resetLocalSyncState()` and
    /// `boot()` keep in standard defaults whichever manager runs them: the
    /// session zone flag, the last-sync stamp, the legacy change token and
    /// the settings zone flag (`CloudKitSettingsSync.zoneCreatedKey`).
    static let cloudSyncBookkeeping = [
        UserDefaultsKeys.cloudKitZoneCreated,
        UserDefaultsKeys.cloudKitMayHoldSessions,
        UserDefaultsKeys.cloudKitLastSyncDate,
        UserDefaultsKeys.cloudKitChangeToken,
        "cloudkit.settingsZoneCreated"
    ]

    private let keys: [String]
    private let values: [String: Any]

    static func setAside(_ keys: [String]) -> HostDefaults {
        let defaults = UserDefaults.standard
        var values: [String: Any] = [:]
        for key in keys {
            if let value = defaults.object(forKey: key) { values[key] = value }
            defaults.removeObject(forKey: key)
        }
        return HostDefaults(keys: keys, values: values)
    }

    func restore() {
        let defaults = UserDefaults.standard
        for key in keys {
            if let value = values[key] {
                defaults.set(value, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }
}

extension CloudKitSyncManager {
    /// A sync manager of the test's own: over `archive`, with fresh-install
    /// settings unless given others, and its bookkeeping files in
    /// `directory`, loaded (empty) before it is returned. Nothing it records
    /// reaches the app's `CloudKitSyncManager.shared`. What it keeps in
    /// standard defaults is `HostDefaults.cloudSyncBookkeeping`.
    ///
    /// Its account is confirmed while the test stands in for one
    /// (`standInForConfirmedICloudAccount`) and the stand-in is still the
    /// recorded account. It does not read the process's confirmation, which
    /// an account change the system announces during the test withdraws.
    @MainActor
    static func isolated(archive: SessionArchive, directory: URL, settings: SettingsManager? = nil) -> CloudKitSyncManager {
        let standIn = XCTestCase.standInICloudAccount
        let manager = CloudKitSyncManager(
            settingsManager: settings ?? SettingsManager(settingsURL: directory.appendingPathComponent("user_settings.json")),
            archive: archive,
            syncStateURL: directory.appendingPathComponent("sync_state.json"),
            accountConfirmation: { CloudAccountIdentity.recordedAccount == standIn }
        )
        manager.boot()
        return manager
    }
}

extension HealthKitManager {
    /// A manager of the test's own over the settings and archive of the
    /// container in force when a query runs, or the settings it is given.
    /// Its training queries merge that archive's workouts.
    nonisolated static func forTests(
        settingsProvider: @escaping @Sendable () -> UserSettings = { AppDependencies.current.app.settingsManager.settingsSnapshot },
        sampleStore: (any HealthSampleStore)? = nil
    ) -> HealthKitManager {
        HealthKitManager(
            settingsProvider: settingsProvider,
            archiveProvider: { AppDependencies.current.storage.sessionArchive },
            sampleStore: sampleStore
        )
    }
}

extension RecoveryScoreCalculator.ScoreOutcome {
    /// The breakdown of a pass the test expects to score. An unscored pass
    /// fails the test and hands back its display copy, so the assertions
    /// after it still run and report what they see.
    var scoredForTest: RecoveryScoreCalculator.ScoreBreakdown {
        guard let breakdown else {
            XCTFail("expected a scored pass; the calculator returned .notScored")
            return displayBreakdown
        }
        return breakdown
    }
}

extension RecoveryScoreOutcome {
    /// A score of `score` with the sleep and vitals it was scored against:
    /// what a merge's scoring returns when it read those before a refresh
    /// wrote newer ones.
    static func scored(_ score: Double, sleep: SleepData?, vitals: RecoveryVitals?) -> RecoveryScoreOutcome {
        let breakdown = RecoveryScoreCalculator.calculateWithBreakdown(
            RecoveryScoreCalculator.ScoreInputs(
                hrvReadiness: nil, rmssd: 45, meanHR: 52, dfaAlpha1: 0.85, baselineStats: nil,
                sleepData: nil, vitals: nil, typicalSleepHours: 7.5
            ),
            trainingContext: nil,
            config: RecoveryScoreCalculator.ScoringConfiguration(
                enableTrainingLoadIntegration: false, isOnTrainingBreak: false,
                enableSleepIntegration: false, penalizeMissingSleep: false, userAge: 40
            ),
            referenceDate: Date()
        ).scoredForTest
        return RecoveryScoreOutcome(score: score, breakdown: breakdown, sleepSnapshot: sleep, vitalsSnapshot: vitals, trainingContext: nil)
    }
}

extension SleepData {
    /// A night's sleep told apart from another by its time in bed.
    static func inBed(_ minutes: Int) -> SleepData {
        SleepData(date: Date(), totalSleepMinutes: minutes, inBedMinutes: minutes, awakeMinutes: 0, sleepEfficiency: 100, boundarySource: .recordingBounds)
    }
}

extension RecoveryVitals {
    /// A night's vitals told apart from another by the respiratory rate.
    static func breathing(_ rate: Double) -> RecoveryVitals {
        RecoveryVitals(
            respiratoryRate: rate, respiratoryRateBaseline: 14, oxygenSaturation: 97, oxygenSaturationMin: 93,
            wristTemperature: 0.2, wristTemperatureBaseline: 0.1, restingHeartRate: nil
        )
    }
}

// MARK: - Stopping a workout

extension WorkoutRecorder {
    /// `stop()`, then the heart-rate recovery write-back it leaves running.
    /// The capture started at Stop is written to the saved workout (or kept
    /// with an unsaved one) after `stop()` returns, and its archive write
    /// (the reading and its iCloud re-upload request) can land while a test
    /// removes its archive folder, which then fails to delete. The
    /// write-back's last step puts the readings on the summary
    /// (`finishedSession`), so a test waits for that before it ends.
    func stopAndWaitForHRR(requestedStop: Date? = nil) async {
        await stop(requestedStop: requestedStop)
        await waitForHRRWriteBack()
    }

    /// Waits until the summary holds the HRR readings, for at most
    /// `TestTiming.s(10)` seconds.
    func waitForHRRWriteBack() async {
        let deadline = Date().addingTimeInterval(TestTiming.s(10))
        while lifecycle.finishedSession?.workoutMetadata?.hrrSamples == nil, Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

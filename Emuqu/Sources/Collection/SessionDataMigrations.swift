import Foundation

/// One-shot repairs to already-archived sessions, run once per install.
///
/// These migrations open sessions archived long ago, recompute a field an
/// earlier release got wrong, and write them back. They share nothing with
/// recording: they read only the dependencies injected below —
/// `archive`, `healthKit`, `sleepQueries`, `settingsManager`,
/// `baselineTracker` and `reanalysisService` — and call no method of
/// `RRCollector`.
///
/// ## Ordering
///
/// Each migration self-terminates through its own `UserDefaults` flag, so extra
/// calls are cheap no-ops. The order does decide one thing: the training
/// recalibration and the TRIMP repair both rewrite a night's training
/// snapshot (and the readiness derived from it), each with its own anchor,
/// and the TRIMP repair runs second, so its context is the one the archive
/// keeps. Both leave a night HealthKit did not answer for as stored and run
/// again on a later launch (`endMigrationPass`); the TRIMP repair is
/// not marked done before the recalibration is, so it still runs last.
/// Neither moves the recovery score, which does not read training. The
/// stagger spreads the archive reads past the dashboard's first render so the
/// user sees a populated screen before the disk work starts; a cancelled
/// launch stops the chain, and the rest run on a later launch.
@MainActor
final class SessionDataMigrations {
    let archive: SessionArchive
    let healthKit: any HealthKitServiceProtocol
    /// The nap read the nap repair makes.
    let sleepQueries: SleepHealthQueries
    let settingsManager: SettingsManager
    let baselineTracker: BaselineTracker

    /// The reanalysis engine (`SessionReanalysisCoordinator.service`).
    /// Injected rather than rebuilt here, so the migrations' rescores update
    /// the same baseline tracker and archive signal as the rest of the app.
    let reanalysisService: ReanalysisService

    /// Where the migrations' done flags and pass counts are kept.
    let defaults: UserDefaults

    init(
        archive: SessionArchive,
        healthKit: any HealthKitServiceProtocol,
        sleepQueries: SleepHealthQueries,
        settingsManager: SettingsManager,
        baselineTracker: BaselineTracker,
        reanalysisService: ReanalysisService,
        defaults: UserDefaults = .standard
    ) {
        self.archive = archive
        self.healthKit = healthKit
        self.sleepQueries = sleepQueries
        self.settingsManager = settingsManager
        self.baselineTracker = baselineTracker
        self.reanalysisService = reanalysisService
        self.defaults = defaults
    }

    /// One archived session in full, read off the main actor, for the
    /// migrations that walk the archive a session at a time.
    func retrieveOffMain(_ sessionId: UUID, caller: String) async -> HRVSession? {
        let archive = self.archive
        return await Task.detached(priority: .utility) {
            archive.retrieveOrLog(sessionId, caller: caller)
        }.value
    }

    /// Every archived session, oldest first, decoded in full one at a time off
    /// the main actor. Taken afresh by each migration, so later migrations see
    /// what earlier ones wrote. Full sessions, not lightweight ones: a
    /// migration writes them back, and a copy without its beats would erase
    /// them.
    var archivedSessions: ArchivedSessions {
        ArchivedSessions(archive: archive, caller: "SessionDataMigrations")
    }

    /// Run every deferred repair from background priority, one after another,
    /// stopping between them if the launch task is cancelled.
    func runAllIfNeeded() async {
        // An index that did not load lists no sessions: each pass would find
        // nothing to do and set its flag having read nothing.
        guard archive.hasCompleteIndex else {
            debugLog("[SessionDataMigrations] Index not loaded this launch: migrations wait for a launch that reads it", level: .warning)
            return
        }
        for step in migrationSchedule {
            guard !Task.isCancelled else { return }
            await step()
        }
    }

    /// The migrations, in the order they run. They start once the launch's
    /// housekeeping phase does, after the dashboard's first load, and their
    /// archive reads run off the main actor (`archivedSessions`).
    private var migrationSchedule: [@MainActor () async -> Void] {
        [
            { await self.runInsufficientDataMigrationIfNeeded() },
            { await self.runTrainingRecalibrationIfNeeded() },
            { await self.runTrimpRepairMigrationIfNeeded() },
            { await self.runWorkoutSleepCleanupIfNeeded() },
            { await self.runNapRepairMigrationIfNeeded() },
            { await self.runTimeInBedRepairIfNeeded() }
        ]
    }
}

// MARK: - One-shot training migrations that HealthKit has to answer

extension SessionDataMigrations {
    /// Ends a pass of the one-shot migration under `key` (a training,
    /// nap, time-in-bed or workout-sleep repair). Its flag is set when the
    /// pass covered every candidate (`complete`: each one read, answered and
    /// written), or once it has run
    /// `MigrationConstants.maxIncompletePasses` times; otherwise it runs
    /// again on a later launch. True when the flag was set.
    @discardableResult
    nonisolated static func endMigrationPass(key: String, complete: Bool, defaults: UserDefaults = .standard) -> Bool {
        let attemptsKey = key + "_attempts"
        let attempts = defaults.integer(forKey: attemptsKey) + 1
        guard complete || attempts >= MigrationConstants.maxIncompletePasses else {
            defaults.set(attempts, forKey: attemptsKey)
            return false
        }
        defaults.set(true, forKey: key)
        defaults.removeObject(forKey: attemptsKey)
        return true
    }
}

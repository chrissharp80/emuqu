import Foundation

// MARK: - App Configuration

/// Centralized app identifiers — single source of truth for strings that appear
/// in entitlements, Keychain queries, and container lookups.
enum AppConfig {
    /// App Group identifier (must match Signing & Capabilities → App Groups)
    static let appGroupIdentifier = "group.com.chrissharp.flowrecovery"

    /// iCloud container identifier (must match CloudKit entitlement)
    static let iCloudContainerIdentifier = "iCloud.com.chrissharp.flowrecovery"

    /// Keychain service for encryption keys
    static let keychainService = "com.chrissharp.flowrecovery.encryption"

    /// Directory name for session archive storage
    static let archiveDirectoryName = "HRVArchive"

    /// Directory name for raw RR backup storage
    static let backupDirectoryName = "RRBackup"

    /// The developer's address: support, privacy questions, reports of AI
    /// output, and the contact third-party map and elevation services ask for.
    static let contactEmail = "chrissharp80@gmail.com"

    /// A `mailto:` link to `contactEmail`.
    static func contactMailURL(subject: String, body: String? = nil) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = contactEmail
        components.queryItems = [URLQueryItem(name: "subject", value: subject)]
            + (body.map { [URLQueryItem(name: "body", value: $0)] } ?? [])
        return components.url
    }

    /// Resolves the shared App Group container URL, falling back to Documents.
    static func sharedContainerURL() -> URL {
        resolvedSharedContainerURL
    }

    /// Resolved once per process: the container does not move while the app
    /// runs, and a fallback is logged once instead of on every call.
    private static let resolvedSharedContainerURL: URL = resolveSharedContainerURL()

    /// NSLog, not `debugLog`: `DebugLogger`'s initialiser resolves its log
    /// file through `sharedContainerURL()`, so routing this through the
    /// logger would re-enter that initialiser and hang the launch.
    private static func resolveSharedContainerURL() -> URL {
        if let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        ) {
            return container
        }
        // Not `urls(...)[0]`: iOS guarantees a Documents
        // URL exists, but the docs allow `urls(for:in:)` to return an
        // empty array if the search location can't be resolved. A
        // crash here would be catastrophic (called from app start /
        // archive paths), so fall back to a tmp URL on the impossible
        // path rather than trap.
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            NSLog("[AppConfig] App Group container %@ unavailable; using Documents", appGroupIdentifier)
            return docs
        }
        NSLog("[AppConfig] App Group container %@ and Documents unavailable; using the temporary directory", appGroupIdentifier)
        return URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }
}

// MARK: - UserDefaults Keys

/// Centralized registry of all UserDefaults keys used across the app.
/// Each key is defined once here; usage sites reference these constants
/// instead of raw string literals to prevent typos and make auditing easy.
enum UserDefaultsKeys {
    /// -- Recording State (PersistedRecordingState) --
    static let persistedRecordingState = "RRCollector.persistedRecordingState"

    // -- RRCollector --
    static let activeRecordingStartTime = "RRCollector.activeRecordingStartTime"
    static let activeRecordingSessionId = "RRCollector.activeRecordingSessionId"
    static let activeRecordingSessionType = "RRCollector.activeRecordingSessionType"
    static let pausedSessionId = "RRCollector.pausedSessionId"
    static let mergeDataLossRepaired = "RRCollector.mergeDataLossRepaired.v6"

    // -- PolarManager --
    static let knownDevices = "PolarManager.knownDevices"
    static let lastConnectedTime = "PolarManager.lastConnectedTime"
    /// Legacy key, migrated on first load
    static let legacyLastDeviceId = "PolarManager.lastDeviceId"

    // -- CloudKit Sync --
    static let cloudKitZoneCreated = "CloudKitZoneCreated"
    static let cloudKitMayHoldSessions = "CloudKitMayHoldSessions"
    static let cloudKitChangeToken = "CloudKitChangeToken"
    static let cloudKitLastSyncDate = "CloudKitLastSyncDate"

    // -- Debug / Logging --
    static let persistentLoggingEnabled = "PersistentLoggingEnabled"

    /// -- Settings --
    static let disclaimerAccepted = "hasAcceptedHealthDisclaimer"

    /// -- Trial --
    static let lastTrialReminderDate = "lastTrialReminderDate"

    /// -- Apple Health --
    /// Set when onboarding's "Skip for now" is tapped on the Apple Health
    /// page; cleared by any request for access. See
    /// `AppLaunchTasks.requestHealthKitAuthorizationIfOnboarded`.
    static let healthAccessSkipped = "healthAccessSkippedInOnboarding"

    // Legacy recording keys are the same as activeRecording* above —
    // PersistedRecordingState migrates from those 3 keys into a single atomic key.
}

// MARK: - Physical Unit Conversions

/// Canonical physical-unit conversion factors. Single source of truth so the
/// same conversion cannot drift between call sites.
enum UnitConstants {
    /// Metres per international mile (exact).
    static let metersPerMile: Double = 1609.344
    /// Feet per metre (exact: 1 / 0.3048 = 3.280839895…).
    static let feetPerMeter: Double = 3.280_84
    /// Yards per metre (exact: 1 / 0.9144 = 1.093613…).
    static let yardsPerMeter: Double = 1.093_613
    /// Miles per hour per metre-per-second (exact: 3600 / 1609.344 = 2.236936…).
    static let mphPerMetersPerSecond: Double = 2.236_936
    /// Metres per degree of latitude (mean; 1° latitude ≈ 111.32 km).
    static let metersPerDegreeLatitude: Double = 111_320
    /// Seconds in a calendar day of 24 hours.
    static let secondsPerDay: TimeInterval = 86_400
}

// MARK: - Session Lifecycle

enum SessionConstants {
    /// Maximum age (seconds) for a paused session to be considered resumable.
    /// After this threshold, the recording gap is too large to produce a meaningful merged result.
    static let maxResumableSessionAge: TimeInterval = 6 * 3600 // 6 hours
}

// MARK: - Recording, the strap and its link

enum RecorderClaimConstants {
    /// How long a claim on the recorder may be held before it is logged as
    /// stuck (`SessionState.overdueClaims`). Every step under a claim is
    /// bounded (the strap budgets, the Health timeouts, the analysis); half
    /// an hour also covers work the system suspended briefly in the
    /// background. A claim past it stops blocking starts and is reported as
    /// an error.
    static let longestExpectedHold: TimeInterval = 30 * 60
}

enum StrapLinkConstants {
    /// How long the strap is kept after the app goes to the background with
    /// no session: two and a half minutes of wall-clock time.
    ///
    /// Long enough for the trips that end in coming straight back: iOS
    /// Settings → Bluetooth, a reply to a message, a look at Polar Flow. Let
    /// go at once, each of those is a fresh connect on the way back, which
    /// waits for the strap to advertise and repeats the SDK's setup of it
    /// (25–70 s on a busy link, minutes when the strap is slow to advertise).
    /// Short enough that a phone put away for the night, or left in a bag,
    /// lets the strap go within minutes: another app gets it, and an idle
    /// link holding the Heart Rate Service open does not run the strap's and
    /// the phone's batteries.
    static let backgroundGraceSec: TimeInterval = 150
    /// How often a hold looks at the clock and the link while the app is awake.
    static let backgroundHoldCheckSec: TimeInterval = 5
    /// Connection attempts made after the strap turns down a pairing
    /// negotiation, before the user is asked to try again with the strap on
    /// and close. Each attempt is a full connect, so three span a few seconds
    /// of radio trouble without retrying forever.
    static let pairingRejectionLimit = 3
    /// How long one heart-rate attempt before the SDK link has for a beat: a
    /// strap in reach connects, offers the service and sends a beat within a
    /// few seconds, so ten keeps the first beat inside fifteen seconds even
    /// when the first attempt is the one that stalls.
    static let preLinkAttemptSec: TimeInterval = 10
    /// How long a lookup of the strap by name may scan.
    static let preLinkSearchSec: TimeInterval = 8
    /// Silent attempts on a saved identifier before the strap is looked up
    /// by name instead: iOS can know a strap paired again by a new one.
    static let preLinkAttemptsOnSavedId = 2
    /// How long a connect that dropped before the link came up waits before
    /// it is asked for again, by how many such drops came before it since the
    /// last link or the user's connect. The SDK keeps reconnecting on its own
    /// in the meantime; asking again only matters when it stops. Asked for at
    /// once, the SDK's few-second cutoff of each connect turned a strap out of
    /// reach into a new connect every three seconds all night.
    static let preLinkReconnectDelays: [TimeInterval] = [2, 5, 10, 20, 30]
    /// A link that comes up within this long of the app asking for it was
    /// already open: another app on the phone holds the strap, and iOS hands
    /// its link over. In the phone logs behind this, every link iOS handed
    /// over came within 20 ms of the request, and every link the app made
    /// itself took 0.8 s or more.
    static let sharedLinkMaxSec: TimeInterval = 0.25
    /// A connect asked for this soon after the app's own link ended is not
    /// judged: iOS may not have taken that link down yet. In the same logs a
    /// reconnect 0.9 s after the app's own drop already had to build a new
    /// link.
    static let ownLinkSettleSec: TimeInterval = 5
    /// How long a shared link may go without a beat or a ready feature
    /// before the user is told another app is slowing the strap's setup. A
    /// strap the app connects itself shows one of the two within ten seconds.
    static let sharedLinkNoticeSec: TimeInterval = 10

    /// The wait before the connect is asked for again after `drops` earlier
    /// drops before the link; the last delay repeats.
    static func preLinkReconnectDelay(afterDrops drops: Int, delays: [TimeInterval] = preLinkReconnectDelays) -> TimeInterval {
        guard let last = delays.last else { return 0 }
        return drops < delays.count ? delays[max(drops, 0)] : last
    }
}

enum LedgerConstants {
    /// At most this many strap rescues are listed, the newest: each strap
    /// start rescues at most what the strap holds, so the list stays short,
    /// and a strap that keeps being rescued cannot grow it.
    static let strapRescueLimit = 60
    /// At most this many readings whose Apple Health export failed are kept,
    /// the newest failures: an export that keeps failing (Health access
    /// turned off) cannot grow the list.
    static let pendingNightExportLimit = 60
}

enum RecoveryConstants {
    /// Minimum beat count required for HRV analysis to succeed. Backups
    /// below this can never become a recovered session (listing them would
    /// loop the user through "Recover All → fails → still shown"), so they
    /// are kept but not listed.
    static let minRecoverableBeatCount = 120
    /// A stored capture date keeps whole seconds; a resume is never within a
    /// second of its parent's start.
    static let parentClockTolerance: TimeInterval = 1
    /// How long a rescue is looked at, from the recording's start: its night
    /// is finished within days, and each look reads the whole backup. An
    /// older rescue that found no night stays in Lost Sessions.
    static let rescueMergeWindow: TimeInterval = 7 * UnitConstants.secondsPerDay
}

enum VitalsBackfillConstants {
    /// How far back the automatic vitals passes look, by the night's end. A
    /// Watch writes a night's vitals within hours, or at its next sync with
    /// the phone; a week also covers a Watch left off the phone for days. An
    /// older night is filled when its Recovery detail screen is opened.
    static let recentSpan: TimeInterval = 7 * UnitConstants.secondsPerDay
    /// The most nights one pass reads, newest first.
    static let maxNightsPerPass = 10
}

enum MigrationConstants {
    /// Passes a one-shot repair runs while some of its nights stay unread or
    /// unanswered (HealthKit locked before first unlock, a timeout, a failed
    /// write). Those nights are left as stored on every pass, so giving up
    /// after this many only stops the retries; nothing is rewritten from an
    /// unanswered query.
    static let maxIncompletePasses = 5
}

enum BaselineSyncConstants {
    /// Below this (ms) two RMSSD values are the same reading stored twice.
    static let rmssdTolerance = 0.001
}

// MARK: - Workouts

enum WorkoutConstants {
    /// Active seconds from which a workout is always saved
    /// (`WorkoutAccidentalStart`).
    static let accidentalStartMaxActiveSec: TimeInterval = 60
    /// The open pause's motion readings kept, oldest dropped first.
    static let maxPausedReadings = 300
    /// How far the Watch's clock may run behind the phone's for a tap
    /// stamped just before a change (an auto-resume, say) to still count as
    /// made after it. A paired Watch takes its time from the phone, so they
    /// differ by well under a second; a control sent longer before the
    /// change than this was answered by it.
    static let watchClockTolerance: TimeInterval = 2
    /// How far along the route a named turn may sit from the turn it names.
    static let turnNameMatchMeters: Double = 30
    /// A lookup of a route's street names that found none (no road data
    /// reachable yet) is tried again after this long.
    static let turnNameRetrySec: TimeInterval = 120
    /// Turns ahead given to the coach.
    static let turnsAheadLimit = 5
    /// Climbs ahead given to the coach; most loops have one to three.
    static let climbsAheadLimit = 5
}

// MARK: - Entitlement

enum EntitlementConstants {
    /// How far the merged high-water mark may run ahead of the latest time
    /// this install can vouch for. Two honest devices' clocks differ by
    /// seconds; a day covers that with room to spare and bounds what one
    /// device's wrong clock can take from the trial on every other.
    static let maxHighWaterLead: TimeInterval = UnitConstants.secondsPerDay
    /// How long past a subscription's expiry access is held while the renewal
    /// has not reached the device: the phone was offline when the period
    /// ended, or the launch gate runs before the entitlement sweep that
    /// brings the new period in. A subscription StoreKit says will not renew
    /// is not held (`PaywallGatePolicy.awaitsRenewal`); one that does not
    /// renew loses access within this window.
    static let renewalHold: TimeInterval = 3 * UnitConstants.secondsPerDay
}

// MARK: - Archive, iCloud and keys

enum ArchiveConstants {
    /// Days the Trash keeps a deleted session; Help tells the user 90. A raw
    /// backup is kept at least this long too (`RawBackupRetention`).
    static let trashKeepDays = 90
    /// More hops than a real fold chain has (a recording folded into a copy
    /// the cleanup retired later): a cycle in a damaged file ends here.
    static let maxFoldHops = 8
}

enum ReanalysisConstants {
    /// Archive-rebuilt baselines remembered at once (`ArchivedBaselineMemo`).
    static let baselineMemoCapacity = 64
}

enum CloudSyncConstants {
    /// Sessions pushed between two saves of the sync state. A sync keeps
    /// pushing batch after batch while each one moves at least one session
    /// into iCloud (`drain`), so a backlog goes up in one sync. A batch that
    /// moves nothing (iCloud unreachable, every save failing) ends the push
    /// for this sync: a failing backlog costs one batch per sync, not a pass
    /// over all of it.
    static let pushBatchLimit = 25
    /// The launch's full sync is skipped when the last one ran this recently,
    /// whichever path starts it (the index loading, the launch tasks).
    static let launchFullSyncMinInterval: TimeInterval = 30 * 60
    /// The cap on deleting the iCloud zones, the account check included.
    static let remoteDeletionTimeoutSec: TimeInterval = 30
}

enum EncryptionConstants {
    /// How soon after a Keychain read a blob no held key opens reads the
    /// store again, for a key that arrived since.
    static let keyRefreshInterval: TimeInterval = 10
}

// MARK: - Beat consistency

enum BeatConsistencyPriorsWait {
    /// Earlier overnights a night's beat consistency is scored against.
    static let priorNights = 28
    /// The longest a reader waits for the warm-up before scoring with the
    /// nights cached so far; the card always resolves.
    static let maxWaitSec: TimeInterval = 20
}

// MARK: - Trend displays

/// How the trend rows read a change against an average. Display only: no
/// score reads these. The recovery score's own HRV band
/// (`RecoveryScoreCalculator.hrvBaselineBand`) decides HRV against the
/// baseline wherever one exists.
enum TrendBands {
    /// A delta within ±this percent is coloured neutral: inside day-to-day
    /// noise for any metric shown with a delta.
    static let neutralDeltaPercent: Double = 5
    /// A worsening beyond this percent is coloured as a warning rather than
    /// a caution.
    static let warningDeltaPercent: Double = 15
    /// Before a baseline exists, RMSSD within ±this percent of the recent
    /// average reads as consistent with it.
    static let hrvConsistentPercent: Double = 10
    /// Before or with a baseline, an RMSSD change beyond this percent is
    /// worded as strong.
    static let hrvStrongChangePercent: Double = 20
}

// MARK: - HRV Analysis

enum HRVConstants {
    /// Minimum/maximum physiologically valid RR intervals (ms)
    enum RRInterval {
        static let minimum: Int = HRVThresholds.minimumRRIntervalMs
        static let maximum: Int = HRVThresholds.maximumRRIntervalMs

        static let range: ClosedRange<Int> = minimum ... maximum

        /// Check if an RR interval is physiologically valid
        static func isValid(_ ms: Int) -> Bool {
            range.contains(ms)
        }
    }

    /// Duration thresholds for analysis
    enum MinimumDuration {
        /// Minimum analysis window duration in milliseconds for reliable scoring (5 minutes)
        static let forReliableWindowMs: Int64 = 300_000
        /// Minimum session duration in seconds to trust a below-baseline score.
        /// Anything shorter without organized recovery is insufficient data, not a bad night.
        /// 3 hours covers at least the first two sleep cycles and reaches the recovery zone.
        static let forOvernightSessionSeconds: TimeInterval = 10800
    }

    /// Beat count thresholds for analysis
    enum MinimumBeats {
        static let forAnalysis: Int = 300 // Minimum for reliable HRV metrics
        static let forTriangularIndex: Int = 20
        static let forDFA: Int = 256 // Minimum for fractal analysis
    }

    /// Frequency domain band boundaries (Hz)
    enum FrequencyBands {
        // HRV bands VLF 0.003–0.04, LF 0.04–0.15, HF 0.15–0.40 Hz — Task Force
        // ESC/NASPE, Circulation 1996;93:1043-1065
        static let vlfLow: Double = 0.003
        static let vlfHigh: Double = 0.04
        static let lfLow: Double = 0.04
        static let lfHigh: Double = 0.15
        static let hfLow: Double = 0.15
        static let hfHigh: Double = 0.4

        /// Minimum window duration for VLF analysis (minutes)
        static let minimumVLFWindowMinutes: Double = 5.0
    }

    /// DFA (Detrended Fluctuation Analysis) parameters
    enum DFA {
        // DFA: integrate→box linear detrend→RMS→log-log slope; α1 boxes 4–16,
        // α2 16–64 — Peng et al., Chaos 1995;5:82-87
        static let alpha1ScaleMin: Int = 4
        static let alpha1ScaleMax: Int = 16
        static let alpha2ScaleMin: Int = 16
        static let alpha2ScaleMax: Int = 64

        /// α1 intensity-domain boundaries (Rogers/Gronwald durability
        /// literature): above `alpha1AerobicThreshold` is the aerobic /
        /// correlated regime; below `alpha1AnaerobicThreshold` is heavy
        /// uncorrelated effort. Centralized here rather than inline `0.75` /
        /// `0.5` literals at the 8+ sites across the fitness report views.
        /// DFA-α1 ≈0.75 ↔ aerobic threshold (VT1), ≈0.5 ↔ anaerobic (VT2) —
        /// Rogers, Gronwald et al., Front Physiol 2021;11:596567.
        static let alpha1AerobicThreshold: Double = 0.75
        static let alpha1AnaerobicThreshold: Double = 0.5
    }

    /// Artifact detection thresholds
    enum Artifacts {
        static let maxPercentForAnalysis: Double = 15.0
        static let warnPercentThreshold: Double = 5.0
        static let windowSize: Int = 50
    }

    /// RR-interval physiological validity gates. The
    /// LOWER bound is the 300 ms (~200 bpm) literature floor EVERYWHERE: a
    /// sub-300 ms interval is a technical artifact regardless of source (Kubios;
    /// Lipponen & Tarvainen 2019). Only the UPPER bound stays deliberately
    /// source-specific:
    /// • Polar BLE stream gate (300–2000 ms = 30–200 bpm): tight — the strap
    ///   reports a per-sample error estimate and the tighter band cuts PPI
    ///   noise at the source.
    /// • Watch RR synthesis gate (300–2500 ms, exclusive): wider ceiling only —
    ///   Watch RR is synthesized from averaged HR payloads, so a 2000 ms ceiling
    ///   would clip legitimately long reconstructed intervals and bias the
    ///   series. The floor matches the strap gate; the ceiling is the one
    ///   deliberate difference.
    enum RRValidity {
        static let polarStreamRange: ClosedRange<Int> = HRVConstants.RRInterval.range
        static let watchSynthesisMinExclusive: Int = HRVThresholds.minimumRRIntervalMs
        static let watchSynthesisMaxExclusive: Int = 2500
    }
}

// MARK: - Sleep Analysis

enum SleepConstants {
    /// Default split gap (minutes). Configurable via UserSettings.sleepSplitGapMinutes.
    /// Gaps >= this in sleep data are treated as separate sessions.
    /// ENGINEERING BOUND (no sleep-science basis): gap that splits a sleep
    /// record into separate sessions.
    static let defaultSplitGapMinutes: Int = 20

    /// Threshold (minutes) for disagreement between HealthKit and HR-estimated
    /// sleep boundaries. When they differ by more than this, HR is preferred.
    /// ENGINEERING BOUND (no sleep-science basis): boundary-source disagreement
    /// tolerance before HR is preferred over HealthKit.
    static let boundaryDisagreementMinutes: Int = 15

    /// Ceiling for HR-estimated sleep-onset latency (minutes from recording
    /// start). The recording starts at bedtime, so onset can't plausibly be an
    /// hour of lying awake — typical sleep-onset latency is 10-20 min (>30 min
    /// is clinically prolonged). Bounds the HR estimators, which otherwise read
    /// the light→deep transition (~1 h) as the moment of falling asleep. See
    /// `HRSleepEstimator` and `SleepBoundaryResolver.detectSleepOnset`.
    /// SOL clamp 20 min: typical adult SOL 10–20 min, >30 clinically prolonged
    /// — Ohayon et al., Sleep 2004;27(7):1255-73; AASM/ICSD-3.
    ///
    /// A detection past the ceiling is not moved to it. Every detector already
    /// returns its FIRST qualifying onset, so there is no earlier candidate to
    /// fall back on, and minute 20 would be a fabricated value reported as if
    /// detected (a genuine hour awake would read as 20 min, and the awake
    /// windows after minute 20 would be staged as sleep). Such a detection is
    /// evidence the
    /// detector misfired, so onset is undetermined: the caller falls back to
    /// the recording (in-bed) start, where `SleepData.sleepLatencyMinutes`
    /// reads nil — latency unknown, not 0 and not 20.
    static let maxHREstimatedOnsetLatencyMin: Int = 20

    /// Whether an HR-detected onset `latencyMs` after the recording start, on
    /// the wall clock, is within `maxHREstimatedOnsetLatencyMin`. The one test
    /// every HR onset detector applies, so all three measure the cap the same
    /// way.
    static func isPlausibleHROnsetLatency(wallClockMs latencyMs: Int64) -> Bool {
        latencyMs <= Int64(maxHREstimatedOnsetLatencyMin) * 60_000
    }

    /// Minimum fraction of the SHORTER of {recording span, sleep span} that the
    /// two must overlap before a HealthKit sleep block can be auto-attached to a
    /// recording (see `SleepData.plausiblyBelongsToRecording`). Guards against
    /// HealthKit handing back a whole night's block for a short pre-sleep clip
    /// (~0% overlap → rejected) while still accepting every legitimate shape:
    /// recording spanning the sleep, strap removed before wake, and — critically
    /// — the strap left running for hours PAST wake (recording ≫ sleep).
    /// ENGINEERING BOUND (no sleep-science basis): minimum overlap fraction
    /// before a HealthKit sleep block may auto-attach to a recording.
    static let minSleepRecordingOverlapRatio: Double = 0.5

    /// Minimum length (minutes) for a single daytime nap episode to count toward
    /// 24-hour sleep DURATION. Naps shorter than this restore alertness but carry
    /// little physiological recovery and are more likely to be misdetected
    /// sedentary time, so they are not credited (PeerJ 14460 napping review;
    /// only longer naps reliably reach slow-wave sleep).
    static let napMinimumMinutesToCount: Int = 20

    /// Gap (minutes) that separates two distinct daytime sleep episodes when
    /// grouping HealthKit nap samples, so the per-episode minimum is applied to
    /// each real nap rather than to scattered samples summed together.
    static let napEpisodeGapMinutes: Int = 60

    /// Sleep efficiency thresholds (percentage)
    /// Sleep efficiency <85% = standard abnormal/insomnia cutoff — AASM Clinical
    /// Practice Guideline (Sateia et al.), J Clin Sleep Med 2017;13(2):307
    static let goodEfficiency: Double = 85.0
}

// MARK: - Training Load

enum TrainingConstants {
    /// Acute:Chronic Workload Ratio thresholds
    enum ACR {
        static let detraining: Double = 0.8
        static let building: Double = 1.3
        static let overreaching: Double = 1.5
    }

    /// TRIMP calculation constants (Bannister method)
    enum TRIMP {
        /// Banister TRIMP exponential weighting coefficients (Morton, Fitz-Clarke
        /// & Banister 1990): intensityFactor = a·e^(b·HRR), male a=0.64 b=1.92,
        /// female a=0.86 b=1.67. These are the `b` exponents.
        /// Banister TRIMP: dur_min × HRR × A·e^(b·HRR) — Morton, Fitz-Clarke &
        /// Banister, J Appl Physiol 1990;69(3):1171-1177 (coeffs: Banister 1991,
        /// Physiological Testing of Elite Athletes).
        static let maleWeighting: Double = 1.92
        static let femaleWeighting: Double = 1.67
        /// The `A` scaling coefficients of the same Banister formula (male 0.64,
        /// female 0.86). Centralized here so the two TRIMP
        /// implementations (`HealthWorkoutSummary.calculateTrimp` summary-level and
        /// `WorkoutAnalyzer.banisterTRIMP` per-beat) read ONE source instead of
        /// hard-coding 0.64/0.86 inline, where an edit to one silently desynced
        /// the other. Same source as the `b` exponents above.
        static let maleScale: Double = 0.64
        static let femaleScale: Double = 0.86
        /// Corruption backstops — the ONLY load guards with an evidence base
        /// ("cap only at non-physiological extremes"; TrainingPeaks/intervals.icu/
        /// GoldenCheetah validate-and-cap, they do NOT discard long/easy sessions).
        /// A legitimate 15–24 h ultra is only ~600–700 TSS, well under these, so
        /// real training is untouched; a corrupt record is bounded here instead of
        /// craterng ATL. There are deliberately no duration/HR-reserve/recovered
        /// ZEROING thresholds here (no peer-reviewed basis; they make load read
        /// "way too low"). See `WorkoutSummary.effectiveLoad`.
        /// ENGINEERING BOUND (no peer-reviewed basis): corrupt-recording
        /// backstop; a 15–24h ultra ≈ 600–700 TSS, so real training is untouched.
        static let maxSingleWorkoutLoad: Double = 1000
        static let maxDailyLoad: Double = 1200
    }

    /// EWMA decay constants
    enum EWMA {
        static let acuteDays: Int = 7 // ATL window
        static let chronicDays: Int = 42 // CTL window
    }
}

/// The range every user-facing 0-100 score is clamped to, and the value a
/// non-finite input degrades to.
///
/// One definition so the two composite paths
/// (`computeBreakdown` and `blendingPerceivedReadiness`) cannot disagree about
/// what "clamped" means, and so a NaN can never map to a *maximum* score by
/// falling through a band table.
enum ScoringBounds {
    static let minScore: Double = 0.0
    static let maxScore: Double = 100.0
    /// Midpoint. Used when an input is non-finite: "we do not know" must not
    /// read as "excellent".
    static let neutralScore: Double = 50.0
    /// Same idea for a subjective 0-1 answer that arrives non-finite.
    static let neutralSubjectiveScore: Double = 50.0
}

// MARK: - Recovery Scoring Weights

/// Weights for composite recovery score calculation.
/// Separated from algorithm code so all tunable weights live in one place.
///
/// **Post-ACWR removal** — the recovery score architecture
/// is `HRV + Sleep + Vitals`, not `HRV + Sleep + Training`. Training
/// load is not part of the recovery score (it lives on the parallel
/// Load & Trajectory surface). Rationale: per Impellizzeri et al. (2020/2021)
/// the ACWR-injury association is statistically indistinguishable from random
/// numbers in the chronic denominator (Sports Med 51:581–592). Per Altini's
/// 2025 systematic review of 14 commercial composite scores (Doherty et al.,
/// Translational Exercise Biomedicine 2(2):128–144) and his consistent
/// HRV4Training methodology, training load already manifests downstream as
/// suppressed HRV / elevated RHR / altered respiratory rate — including it
/// as an independent score factor double-counts the same physiological event.
/// Vitals (RHR / RR / wrist temperature) catch what HRV misses (illness,
/// inflammation, dehydration) before HRV fully responds.
///
/// **Weights are calibrated against published practitioner heuristics**
/// (Plews 2013 SWC, Buchheit 2014 stability-as-readiness, Altini's "trust
/// HRV when proxies disagree"), **not validated against outcomes**. The
/// methodology page surfaces this honestly, in
/// `RecoveryMethodologyView.validationSection`.
///
/// `validationSection` is what makes that claim true — the page must keep
/// saying the weights are unvalidated.
enum ScoringWeights {
    /// Tier 3 weights: HRV + Sleep + Vitals all available (full-signal day).
    /// Replaces the pre-ACWR-removal Tier3 (HRV/Sleep/Training 0.50/0.20/0.30).
    enum Tier3 {
        static let hrv: Double = 0.60
        static let sleep: Double = 0.25
        static let vitals: Double = 0.15
    }

    /// Tier 2 weights: HRV + Sleep (no vitals data, e.g. older Apple Watch
    /// without wrist-temperature, or first-week users before RR/temp baselines
    /// stabilize). Proportional renormalisation of the Tier-3 0.60/0.25 split.
    enum Tier2 {
        /// Normal case
        static let hrvNormal: Double = 0.70
        static let sleepNormal: Double = 0.30
        /// Dampened case (poor HRV + poor sleep)
        static let hrvDampened: Double = 0.85
        static let sleepDampened: Double = 0.15
    }

    /// Comeback-mode weights (returning from illness/injury, 21-day window).
    /// HRV is the strongest single signal of autonomic recovery; vitals are
    /// shown as observational only because illness can leave them noisy for
    /// weeks. Per the Comeback-mode spec.
    enum Comeback {
        static let hrv: Double = 0.80
        static let sleep: Double = 0.20
        static let vitals: Double = 0.0
    }

    /// Sleep sub-score component weights
    enum Sleep {
        static let duration: Double = 0.35
        static let efficiency: Double = 0.25
        static let deepSleep: Double = 0.25
        static let remSleep: Double = 0.15

        /// Target share of the night for each stage, used by
        /// `RecoveryScoreCalculator.stageRatio`. Kept here so no numeric
        /// literals live inside a scoring function.
        static let deepSleepTargetProportion: Double = 0.20
        static let remSleepTargetProportion: Double = 0.25
    }

    /// Blend applied to the HRV factor when the recording itself was unusable
    /// and the user supplied a subjective readiness answer. Must sum to 1.
    enum PerceivedReadiness {
        static let baseline: Double = 0.70
        static let subjective: Double = 0.30
    }

    /// Vitals sub-score rules — applied within the 15% Vitals factor.
    ///
    /// The three sub-inputs (RHR, respiratory rate, wrist temperature) are
    /// weighted EQUALLY, and `VitalsScoring.calculateVitalsScore` implements
    /// that as a plain mean of whichever sub-scores exist. Averaging over the
    /// present inputs is the same thing as redistributing a missing input's
    /// weight evenly across the rest, which is the intended behaviour:
    /// a user without wrist-temperature data is not penalised for
    /// missing it.
    ///
    /// This enum deliberately declares no per-vital weights
    /// (`restingHeartRate` / `respiratoryRate` / `wristTemperature`). Such
    /// constants would be dead config describing a weighted-sum mechanism the
    /// scorer does not use, and copy written from them drifts from the
    /// scorer. The mean IS the weighting, and one statement of it cannot
    /// disagree with itself.
    enum Vitals {
        // Sub-score scoring rules. Defined here so the algorithm code can
        // reference them rather than embed magic numbers.

        /// RHR: 100 if at/below personal baseline; linear penalty of N points
        /// per +1 SD above baseline; floor at 0.
        static let rhrPenaltyPerSD: Double = 10.0

        /// Respiratory rate: 100 if within ±N br/min of baseline; linear
        /// penalty of M points per br/min above baseline; floor at 0.
        static let respiratoryRateBandBreathsPerMin: Double = 1.0
        static let respiratoryRatePenaltyPerBreath: Double = 15.0

        /// Population-norm fallback for nights when the
        /// user's personal 7-day respiratory baseline doesn't exist
        /// yet (new user, intermittent Watch sleep tracking, etc.).
        /// Healthy adult overnight respiratory rate sits in 12–18
        /// br/min (Park 2017, Apple's own Health-app displayed range).
        /// We don't penalize the user for "no baseline yet" — we use
        /// the population window to grade their actual reading until
        /// their personal baseline catches up, then switch over
        /// automatically (the per-user path stays preferred when
        /// available because the deviation against THEIR baseline is
        /// more informative than against the population).
        ///
        /// Inside [popMin, popMax] → score 100.
        /// Above popMax → same `respiratoryRatePenaltyPerBreath`
        /// gradient as the baseline path (15 pts per br/min above
        /// popMax), floored at 0.
        /// Below popMin → flat 90 (mild ding; very low overnight RR
        /// is generally not a recovery deficit — it's the same
        /// signal as a low resting HR — but flag it gently because
        /// sustained <10 with other symptoms can mean over-sedation).
        static let respiratoryRatePopulationMinBPM: Double = 12.0
        static let respiratoryRatePopulationMaxBPM: Double = 18.0
        static let respiratoryRateBelowPopulationScore: Double = 90.0

        /// Wrist temperature deviation bands. Step function on the
        /// POSITIVE deviation from baseline only — penalizes fever /
        /// inflammation but never penalizes a cooler-than-baseline
        /// reading (those reflect bedroom temp, lighter bedding,
        /// deeper SWS, or cycle phase, none of which indicate impaired
        /// recovery). Asymmetric rather than an abs(dev) penalty, which
        /// has no support in the literature.
        static let temperatureBandNormalCelsius: Double = 0.3   // ≤ +0.3 → 100
        static let temperatureBandMildCelsius: Double = 0.5     // +0.3–+0.5 → 75
        static let temperatureBandModerateCelsius: Double = 1.0 // +0.5–+1.0 → 50; > +1.0 → 25
        static let temperatureScoreMild: Double = 75.0
        static let temperatureScoreModerate: Double = 50.0
        static let temperatureScoreSevere: Double = 25.0
    }
}

// MARK: - Analysis Windows

enum WindowConstants {
    /// Histogram bin width for triangular index (ms)
    static let triangularIndexBinWidth: Double = 7.8125 // 1/128 second
}

// MARK: - Stress / ANS Normative References

/// Normative reference values for PNS and SNS index computation (Kubios-style z-scores).
/// Based on healthy adults at rest, supine position.
///
/// Sources, per value:
/// - Mean RR 926 ± 90 ms and RMSSD 42 ± 15 ms (range 19–75): Nunan,
///   Sandercock, Brodie, PACE 2010;33:1407-1417, Table 6.
/// - SD1 and its spread: derived from the RMSSD reference, since
///   SD1 = RMSSD/√2 for the same recording (Brennan, Palaniswami, Kamen,
///   IEEE Trans Biomed Eng 2001;48:1342-1347).
/// - Mean HR, SD2 and the Baevsky Stress Index: Emuqu's own resting reference
///   values. Nunan 2010 reports none of them.
enum StressNormativeConstants {
    // -- PNS Index references --

    /// Mean RR interval reference (ms) — healthy adult supine
    static let refMeanRR: Double = 926.0
    /// SD of mean RR across population (ms)
    static let refMeanRR_SD: Double = 90.0

    /// RMSSD reference (ms)
    static let refRMSSD: Double = 42.0
    /// SD of RMSSD across population (ms). 19 ms is the bottom of Nunan's
    /// range, not its SD.
    static let refRMSSD_SD: Double = 15.0

    /// Poincaré SD1 reference (ms): 42 / √2.
    static let refSD1: Double = 29.7
    /// SD of SD1 across population (ms): 15 / √2.
    static let refSD1_SD: Double = 10.6

    // -- SNS Index references --

    /// Mean heart rate reference (bpm)
    static let refMeanHR: Double = 66.0
    /// SD of mean HR across population (bpm)
    static let refMeanHR_SD: Double = 9.0

    /// Baevsky Stress Index reference (normal resting mean)
    static let refSI: Double = 100.0
    /// SD of Stress Index (wide to account for individual variability)
    static let refSI_SD: Double = 50.0

    /// Poincaré SD2 reference (ms)
    static let refSD2: Double = 65.0
    /// SD of SD2 across population (ms)
    static let refSD2_SD: Double = 20.0

    // -- Readiness score thresholds --

    /// RMSSD-to-baseline ratio band considered optimal (inner)
    static let rmssdRatioOptimalLow: Double = 0.85
    static let rmssdRatioOptimalHigh: Double = 1.15

    /// RMSSD-to-baseline ratio band considered acceptable (mid)
    static let rmssdRatioAcceptableLow: Double = 0.70
    static let rmssdRatioAcceptableHigh: Double = 1.30

    /// RMSSD-to-baseline ratio extremes that trigger penalty
    static let rmssdRatioExtremeLow: Double = 0.60
    static let rmssdRatioExtremeHigh: Double = 1.50

    /// Absolute RMSSD thresholds for fit individuals (VO2max > 50)
    static let rmssdFitHigh: Double = 60.0
    static let rmssdFitMid: Double = 40.0
    static let rmssdFitLow: Double = 25.0

    /// Absolute RMSSD thresholds — standard population
    static let rmssdStandardHigh: Double = 50.0
    static let rmssdStandardMid: Double = 30.0
    static let rmssdStandardLow: Double = 20.0

    /// VO2max threshold above which fit-individual RMSSD thresholds apply
    static let vo2MaxFitThreshold: Double = 50.0

    /// Fitness multiplier centering VO2max value
    static let fitnessMultiplierCenterVO2: Double = 40.0
    /// Fitness multiplier divisor (scales VO2 deviation)
    static let fitnessMultiplierDivisor: Double = 100.0
    /// Fitness multiplier floor
    static let fitnessMultiplierMin: Double = 0.8
    /// Fitness multiplier ceiling
    static let fitnessMultiplierMax: Double = 1.3

    /// ANS balance thresholds — PNS minus SNS
    static let ansBalanceStrongParasympathetic: Double = 1.0
    static let ansBalanceMildSympathetic: Double = -1.0

    // -- Baevsky Stress Index algorithm parameters --

    /// Histogram bin width (ms) for Baevsky's SI computation (standard value)
    static let stressIndexBinWidthMs: Double = 50.0

    /// Minimum RR intervals required for Stress Index computation
    static let stressIndexMinRRCount: Int = 20

    // -- Readiness score weights --
    // These score deltas are added to a neutral baseline to produce a 1-10 readiness score.
    // Healthy adult reference values (Task Force, 1996)

    /// Neutral starting score for readiness calculation
    static let readinessNeutralBaseline: Double = 5.0

    /// RMSSD-to-baseline ratio in optimal band
    static let readinessRMSSDOptimalBonus: Double = 2.0
    /// RMSSD-to-baseline ratio in acceptable band
    static let readinessRMSSDAcceptableBonus: Double = 1.0
    /// RMSSD-to-baseline ratio in extreme band (penalty)
    static let readinessRMSSDExtremePenalty: Double = 2.0

    /// Absolute RMSSD above high threshold (no baseline)
    static let readinessAbsoluteRMSSDHighBonus: Double = 1.5
    /// Absolute RMSSD above mid threshold (no baseline)
    static let readinessAbsoluteRMSSDMidBonus: Double = 0.5
    /// Absolute RMSSD below low threshold (no baseline, penalty)
    static let readinessAbsoluteRMSSDLowPenalty: Double = 1.5

    /// DFA α1 flexible range upper bound for readiness scoring
    static let readinessDFAAlpha1FlexibleUpper: Double = 1.25
    /// DFA α1 in optimal range
    static let readinessDFAOptimalBonus: Double = 2.0
    /// DFA α1 in flexible range
    static let readinessDFAFlexibleBonus: Double = 0.5
    /// DFA α1 outside all acceptable ranges (penalty)
    static let readinessDFAPenalty: Double = 1.0

    /// ANS balance: strong parasympathetic dominance
    static let readinessANSStrongParaBonus: Double = 1.5
    /// ANS balance: balanced or slight parasympathetic
    static let readinessANSBalancedBonus: Double = 0.5
    /// ANS balance: mild sympathetic dominance (penalty)
    static let readinessANSMildSympPenalty: Double = 0.5
    /// ANS balance: strong sympathetic dominance (penalty)
    static let readinessANSStrongSympPenalty: Double = 1.5
}

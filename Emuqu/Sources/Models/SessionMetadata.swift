import Foundation
import UIKit

// The session (`HRVSession`), where it came from (`DeviceProvenance`), what
// kind it is (`SessionType`) and how good its HRV is (`HRVDataQuality`).
// `SessionArchiveEntry.swift` holds the archive's index entry;
// `HRVSession.swift` holds the lightweight-decoding flag, reading tags and the
// hex `Color` helper.

// MARK: - Device Provenance

/// Metadata about the source device for RR data
struct DeviceProvenance: Codable, Equatable {
    /// Device identifier (e.g., "Polar H10 A1B2C3D4")
    let deviceId: String
    /// Device model (e.g., "Polar H10")
    let deviceModel: String
    /// Firmware version if available (e.g., "5.0.0")
    let firmwareVersion: String?
    /// Recording mode used
    let recordingMode: RecordingMode
    /// App version that collected the data
    let appVersion: String
    /// iOS version at time of collection
    let osVersion: String
    /// Timestamp when provenance was captured
    let capturedAt: Date
    /// The strap the recording was made on, typed. Nil for a recording not
    /// made on a Polar strap, or one saved before the type was stored.
    var deviceType: StoredDeviceType?

    enum RecordingMode: String, Codable {
        case deviceInternal = "device_internal" // H10 internal memory recording
        case streaming // Real-time BLE streaming
        case imported // Imported from external source

        /// A mode a newer build added reads as `.streaming`, the live mode
        /// most recordings use (nothing decides on it), instead of failing
        /// the session; `HRVSession` then reads the payload as newer, so it
        /// is not re-saved over.
        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = RecordingMode(rawValue: raw) ?? .streaming
        }
    }

    /// Create provenance for current device. `deviceType` is the connected
    /// strap's type, nil when the recording is not a Polar strap's.
    static func current(
        deviceId: String, deviceModel: String, deviceType: PolarDeviceType?,
        firmwareVersion: String? = nil, recordingMode: RecordingMode
    ) -> DeviceProvenance {
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        return DeviceProvenance(
            deviceId: deviceId,
            deviceModel: deviceModel,
            firmwareVersion: firmwareVersion,
            recordingMode: recordingMode,
            appVersion: appVersion,
            osVersion: DeviceInfo.systemVersion,
            capturedAt: Date(),
            deviceType: deviceType.map(StoredDeviceType.init)
        )
    }

    /// Whether the recording was made on a Verity Sense. The stored type
    /// answers first; without one, a model name this app writes
    /// (`PolarDeviceType.recorded(modelName:)`). Nil when neither answers, so
    /// the caller decides by the strap connected now.
    var recordedOnVeritySense: Bool? {
        (deviceType?.type ?? PolarDeviceType.recorded(modelName: deviceModel)).map { $0 == .veritySense }
    }

}

/// A strap type as stored in a recording's provenance. A raw value this
/// build does not know decodes as nil instead of failing the session, and
/// `HRVSession` then reads the payload as newer (`payloadSchemaVersion`), so
/// it is not re-saved over.
struct StoredDeviceType: Codable, Equatable {
    let type: PolarDeviceType?

    init(_ type: PolarDeviceType) {
        self.type = type
    }

    init(from decoder: Decoder) throws {
        type = try PolarDeviceType(rawValue: decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        guard let type else { return try container.encodeNil() }
        try container.encode(type.rawValue)
    }
}

// MARK: - Session Type

/// Type of HRV session - affects how it's stored and analyzed
enum SessionType: String, Codable, CaseIterable {
    case overnight // Primary daily reading (used in trends)
    case nap // Nap recording (separate from daily readings)
    case quick // Quick spot-check readings (2-5 min)
    case breathe // Apple Watch Breathe app HRV reading (SDNN only)
    case workout // Fitness effort capture — pairs with HRVSession.workoutMetadata

    var displayName: String {
        switch self {
        case .overnight: String(localized: "Overnight", bundle: LanguageManager.appBundle)
        case .nap: String(localized: "Nap", bundle: LanguageManager.appBundle)
        case .quick: String(localized: "Quick Reading", bundle: LanguageManager.appBundle)
        case .breathe: String(localized: "Watch Breathe", bundle: LanguageManager.appBundle)
        case .workout: String(localized: "Workout", bundle: LanguageManager.appBundle)
        }
    }

    var icon: String {
        switch self {
        case .overnight: "moon.stars.fill"
        case .nap: "powersleep"
        case .quick: "bolt.fill"
        case .breathe: "applewatch"
        case .workout: "figure.run"
        }
    }
}

extension SessionType {
    /// The type of a recording that states none (a recovered backup with no
    /// recorded type, a single-file RR import, an Emuqu export from before
    /// the `session_type` column): an overnight when it holds at least
    /// `overnightMinimumBeats` beats over at least `overnightMinimumDuration`
    /// (about an hour at 65 bpm, the least that reads as a night under the
    /// strap), otherwise a quick reading. A typical night holds 28,000 beats
    /// or more. A short recording typed as an overnight is scored as a night,
    /// and the archive's same-night merge folds it into the real night beside
    /// it; a quick reading is never folded into a night.
    static func ofUntypedRecording(beatCount: Int, duration: TimeInterval) -> SessionType {
        beatCount >= overnightMinimumBeats && duration >= overnightMinimumDuration ? .overnight : .quick
    }

    static let overnightMinimumBeats = 4_000
    static let overnightMinimumDuration: TimeInterval = 60 * 60
}

// MARK: - HRV Data Quality

/// Quality classification of HRV recording relative to actual sleep.
/// Used to decide whether recorded HRV should drive the score or be
/// replaced with baseline + subjective input.
enum HRVDataQuality: String, Codable, CaseIterable {
    /// Recording overlaps with HealthKit sleep — normal scoring path
    case good
    /// Recording ended before sleep started (strap disconnected pre-sleep)
    case preSleep
    /// Recording too short for reliable analysis (< 2 minutes of clean data)
    case insufficient

    /// Whether a reading of this quality may feed HRV aggregates: everything
    /// but `.insufficient` and `.preSleep`, and a legacy `nil` (unrated)
    /// reading qualifies. The one rule `HRVSession` and `SessionArchiveEntry`
    /// both apply.
    static func allowsHRVAggregates(_ quality: HRVDataQuality?) -> Bool {
        quality != .insufficient && quality != .preSleep
    }

    /// Whether the score leaves a reading of this quality out and scores the
    /// HRV part at the baseline (`calculateWithBreakdown(useBaselineHRV:)`):
    /// exactly the readings kept out of HRV aggregates. The scorer and every
    /// screen that describes the night's HRV read this one rule.
    static func scoresHRVAtBaseline(_ quality: HRVDataQuality?) -> Bool {
        !allowsHRVAggregates(quality)
    }
}

/// Why the score left a night's HRV reading out
/// (`HRVDataQuality.scoresHRVAtBaseline`). Nil from `init` when the reading
/// was used.
enum HRVReadingSetAside: Equatable, Sendable {
    /// `.insufficient`: the recording was too short or too noisy to trust.
    case tooShortOrNoisy
    /// `.preSleep`: the recording did not overlap sleep.
    case beforeSleep

    init?(_ quality: HRVDataQuality?) {
        guard HRVDataQuality.scoresHRVAtBaseline(quality) else { return nil }
        self = quality == .preSleep ? .beforeSleep : .tooShortOrNoisy
    }

    /// The reason when the score replaced the reading with the baseline: set
    /// aside, and a baseline there to stand in. With no baseline the score
    /// uses the reading as recorded, so nil.
    static func replacedByBaseline(_ quality: HRVDataQuality?, baselineKnown: Bool) -> HRVReadingSetAside? {
        baselineKnown ? HRVReadingSetAside(quality) : nil
    }
}

// MARK: - HRV Session

/// Represents a complete HRV collection session
struct HRVSession: Codable, Identifiable, Sendable {
    static let currentSchemaVersion = 1

    /// Schema version read from the payload during decode; nil for sessions
    /// constructed in memory (never decoded). Transient — deliberately NOT
    /// encoded: `encode(to:)` always writes `currentSchemaVersion`, because a
    /// re-encode by this build produces this build's schema.
    ///
    /// Decode must not DISCARD the version (`_ = decodeIfPresent`):
    /// that makes newer-format payloads silently destructible. A v2 session
    /// pulled from CloudKit onto an older build decodes lossily (unknown keys
    /// dropped), and the next re-archive would overwrite the file with the
    /// lossy copy, permanently destroying the v2-only fields. Decoding still
    /// SUCCEEDS for display compatibility; `SessionArchive._archive` consults
    /// this flag and refuses the destructive re-write.
    ///
    /// What decodes leniently: unknown keys (dropped), and a `SessionState`,
    /// `SessionType` or `HRVDataQuality` case this build does not know (read
    /// as `.complete`, `.quick` and `.insufficient`, and the payload then
    /// reads as newer than this build — `payloadSchemaVersion`). Nested
    /// enums degrade the same way rather than failing the session: a
    /// recording mode, sleep-boundary source, sleep stage, artifact type or
    /// score-factor impact this build does not know reads as its fallback
    /// case. An unknown recording mode, sleep-boundary source, artifact type
    /// or score-factor impact makes the payload read as newer too, since a
    /// re-save would write the fallback over the newer value. A field whose TYPE a newer build changed still fails the decode;
    /// that is a breaking format change and needs a migration, not a lenient
    /// read.
    var sourceSchemaVersion: Int?

    let id: UUID
    let startDate: Date
    var endDate: Date?
    var state: SessionState
    var sessionType: SessionType
    var rrSeries: RRSeries?
    var artifactFlags: [ArtifactFlags]?
    var analysisResult: HRVAnalysisResult?
    /// Composite recovery score on a 0-10 scale (maps to ReadinessConstants).
    /// Under the v3.oct2026 architecture: combines HRV readiness, sleep
    /// quality, and vitals (resp rate / wrist temp / sleep HR dip) via
    /// RecoveryScoreCalculator. Comeback mode shifts the weights to
    /// HRV 80 / Sleep 20 / Vitals 0 for 21 days. Initially set to the
    /// HRV-only readiness (ANSMetrics.readinessScore) as a fallback until
    /// the full composite is computed by RRCollector.computeRecoveryScore().
    var recoveryScore: Double?
    var tags: [ReadingTag]
    var notes: String?
    var importedMetrics: ImportedMetrics?
    /// Device provenance - tracks source device, firmware, and collection method
    var deviceProvenance: DeviceProvenance?
    /// Sleep start time in milliseconds relative to recording start (from HealthKit)
    /// Used to filter pre-sleep data from overnight stats (nadir HR, peak HRV, etc.)
    var sleepStartMs: Int64?
    /// Sleep end time in milliseconds relative to recording start (from HealthKit)
    var sleepEndMs: Int64?
    /// Sleep segments for split nights (nil for single-segment sessions or legacy data)
    /// Each segment is a (startMs, endMs) pair relative to recording start
    var sleepSegments: [SleepSegmentMs]?
    /// IDs of sessions linked to this one (same recovery period, pause/resume chain)
    var linkedSessionIds: [UUID]?
    /// When this session was paused (nil if never paused)
    var pausedDate: Date?
    /// Summary of which data source was chosen and why (nil for non-overnight sessions)
    var dataSourceSummary: DataSourceSummary?
    /// Frozen sleep data snapshot from acceptance time.
    /// When present, dashboard and PDF use this instead of re-fetching from HealthKit,
    /// ensuring recovery score and sleep metrics stay stable throughout the day.
    var sleepSnapshot: SleepData?
    /// Whether the user explicitly adjusted sleep data (excluded segments, changed
    /// boundaries). When true, the snapshot is the source of truth and HealthKit
    /// must NOT overwrite it. When false (auto-captured at acceptance), HealthKit
    /// can still update the snapshot if it finds more complete data (e.g. a second
    /// sleep segment that synced after acceptance).
    var sleepUserAdjusted: Bool?
    /// Whether the user explicitly selected a custom analysis window via
    /// DraggableAnalysisWindow. When true, "Reanalyze All" will skip this
    /// session to preserve the user's manual selection.
    var windowUserAdjusted: Bool?
    /// Set by the one-time nap-repair backfill once it has evaluated this
    /// overnight session for daytime-nap sleep (and, if a qualifying nap existed,
    /// folded it into the recovery score's duration). `true` means "already
    /// checked" — the per-session idempotency guard — regardless of whether a nap
    /// was actually found, so the backfill never reprocesses a session. Also lets
    /// the app surface which nights were nap-adjusted.
    var napRepaired: Bool?
    /// The recovery result the app AUTO-selected before the user picked their
    /// own analysis window. Captured on the FIRST manual pick so the UI can
    /// show a persistent "you chose X (score N) vs auto picked Y (score M)"
    /// comparison. Local-only — stripped from the iCloud payload. nil when the
    /// window was never user-adjusted.
    var autoWindowResult: HRVAnalysisResult?
    /// Recovery score (0–10) of the auto-selected window, paired with
    /// `autoWindowResult`. Stored explicitly because the score is not part of
    /// HRVAnalysisResult and `recoveryScore` gets overwritten by the manual pick.
    var autoWindowScore: Double?
    /// Frozen recovery vitals snapshot from acceptance time.
    /// Prevents vitals changes during the day from altering the displayed recovery score.
    var vitalsSnapshot: RecoveryVitals?
    /// Frozen training context captured at waking (ATL/CTL/TSB through yesterday).
    /// Once set, this NEVER changes — history always reads from this field.
    /// The dashboard shows live training metrics separately.
    var trainingSnapshot: TrainingContext?
    /// Frozen score breakdown captured at acceptance time.
    /// Stores the exact factor scores and penalties that produced the frozen
    /// `recoveryScore`, preventing live baseline drift from making the
    /// breakdown inconsistent with the displayed composite.
    var scoreBreakdown: RecoveryScoreCalculator.ScoreBreakdown?
    /// Frozen training readiness (0-10) captured at acceptance time.
    /// Ensures history and dashboard show the same readiness for a given session.
    /// The dashboard may show a different *live* readiness for today if the user exercises.
    var frozenReadiness: Double?

    /// Quality classification of the HRV recording relative to sleep.
    /// Set during acceptance when the recording doesn't overlap with actual sleep.
    var hrvDataQuality: HRVDataQuality?

    /// Whether this session's HRV is trustworthy enough to feed ROLLING
    /// AGGREGATES — the rolling baseline, trend charts, "vs your average"
    /// cards, the dashboard/notification HRV headline, and the AI fact layer.
    ///
    /// Excludes both quality flags the analyzer sets when it can't trust the
    /// measured HRV (`SessionAcceptanceService` forces `useBaselineHRV` for
    /// exactly these):
    ///   - `.insufficient` — awake / too-short partial (e.g. a pre-sleep
    ///     recording paused while the user was still up). Its depressed RMSSD
    ///     is not a real overnight value.
    ///   - `.preSleep` — the recording ended before sleep began, so the raw
    ///     RMSSD is an AWAKE reading, not overnight recovery.
    /// `.good` and legacy `nil`-quality sessions qualify. This is the single
    /// canonical gate — every aggregation site should use it rather than an
    /// ad-hoc `!= .insufficient`, so `.insufficient` and `.preSleep` are always
    /// treated consistently.
    var isReliableForHRVAggregates: Bool {
        HRVDataQuality.allowsHRVAggregates(hrvDataQuality)
    }

    /// Whether the score left this reading's HRV out and scored the HRV part
    /// at the baseline (`HRVDataQuality.scoresHRVAtBaseline`).
    var scoresHRVAtBaseline: Bool {
        HRVDataQuality.scoresHRVAtBaseline(hrvDataQuality)
    }

    /// Why the score left this reading's HRV out; nil when it was used.
    var hrvSetAside: HRVReadingSetAside? {
        HRVReadingSetAside(hrvDataQuality)
    }

    /// Timestamp of when this workout was successfully
    /// pushed to HealthKit as an `HKWorkout`. nil = never exported (or
    /// exported under an older build that didn't track it). Used by
    /// `HealthKitBackfill.backfillWorkoutsToHealthKit()` so we can
    /// scan the archive for un-exported sessions after the user
    /// finally grants workout-write permission, without double-publishing.
    var healthKitExportedAt: Date?

    /// Count of failed HealthKit export attempts. Bumped
    /// each time the backfill retry hits this session and HK rejects
    /// the write. After `HRVSession.healthKitExportRetryCeiling` the
    /// backfill loop stops re-trying so the same 2-of-27 doesn't
    /// hammer the API every cycle. Reset to nil on a successful
    /// export (so re-granting a missing permission gives the session
    /// a fresh start).
    var healthKitExportFailureCount: Int?
    static let healthKitExportRetryCeiling: Int = 5

    /// When the content of this session was last changed by an edit that is
    /// sent to iCloud (a feeling, tags or notes, a trim, a picked window). Set by
    /// the archive whenever a write requests a re-upload, and
    /// uploaded with the session, so a device that already holds an older copy
    /// replaces it only with a strictly newer one (last writer wins). nil for
    /// sessions never edited since the field was added.
    var modifiedAt: Date?

    /// Frozen AI-context snapshot for the
    /// session. Flat string→string dictionary for third-party interop:
    /// keys are simple, self-describing, machine-readable; values are
    /// stringified primitives (numbers as decimal strings, booleans as
    /// "true"/"false", ISO-8601 dates). Captured at session finalize
    /// from the live snapshot the AI was reasoning over (sport,
    /// elapsed_sec, recovery_score, training_readiness, atl, ctl, tsb,
    /// units_preference, etc.).
    ///
    /// **Not surfaced in the UI** — this is a developer / data-export
    /// concern, not user-facing. Included in the full data export so
    /// third-party integrators have the same view of the session the
    /// AI did when it generated coaching for it. Optional so older
    /// sessions decode cleanly.
    var aiContext: [String: String]?

    /// User's subjective readiness (0.0 = terrible, 1.0 = peak).
    /// Offered when HRV data quality is poor. Blended into the HRV factor
    /// at 30% weight alongside the 70% baseline fallback.
    var perceivedReadiness: Double?

    /// User's morning feeling (1–5 scale: 1=Terrible … 5=Great).
    /// Asked *before* the score is revealed so the answer isn't anchored to
    /// the number. Stored as a parallel signal — NOT blended into the
    /// composite score. Used for divergence detection: when the user's
    /// feeling disagrees with their HRV by >1 category, the morning
    /// narrative flags it ("Your HRV looks good but you reported feeling
    /// poor — consider a lighter day").
    var morningFeeling: Int?

    /// Optional context tags when morningFeeling is 1 or 2. Lets the
    /// divergence narrative route to specific advice (e.g. viral infection
    /// → rest, allergies → train expecting less, hangover → easy day).
    /// Empty or nil on good-feeling days and when the user skipped tagging.
    var morningFeelingTags: [MorningFeelingTag]?

    /// Workout-specific fields, populated only when `sessionType == .workout`.
    /// Contains sport, GPS track, splits/laps, HRR samples, decoupling, TRIMP/TSS.
    /// RR data continues to live in `rrSeries`; HRV analysis continues to live
    /// in `analysisResult`. See WorkoutMetadata.swift.
    var workoutMetadata: WorkoutMetadata?

    /// Records which data source was selected for overnight analysis and the comparison stats
    struct DataSourceSummary: Codable, Equatable {
        /// Which source was ultimately used: "internal", "streaming", or
        /// "composite" (`DataSource`'s raw values). Read through `source`.
        let selectedSource: String
        /// Number of beats from BLE streaming
        let streamingBeats: Int
        /// Number of beats from device internal memory (nil if not fetched)
        let deviceBeats: Int?
        /// Total beats used for analysis (may exceed both if composite filled gaps)
        let totalBeats: Int
        /// Percentage difference between streaming and device beat counts (nil if device unavailable)
        let beatDifferencePercent: Double?
        /// Number of BLE reconnections during the recording
        let reconnectCount: Int
        /// Device model name (e.g. "Polar H10", "Polar Verity Sense") — nil for legacy data
        let deviceModel: String?

        /// Backward-compatible initializer (deviceModel defaults to nil)
        init(
            selectedSource: String,
            streamingBeats: Int,
            deviceBeats: Int?,
            totalBeats: Int,
            beatDifferencePercent: Double?,
            reconnectCount: Int,
            deviceModel: String? = nil
        ) {
            self.selectedSource = selectedSource
            self.streamingBeats = streamingBeats
            self.deviceBeats = deviceBeats
            self.totalBeats = totalBeats
            self.beatDifferencePercent = beatDifferencePercent
            self.reconnectCount = reconnectCount
            self.deviceModel = deviceModel
        }

        /// The stored tag as a `DataSource`; nil for a tag this build does not
        /// know, which never counts as the strap's beats.
        var source: DataSource? { DataSource(rawValue: selectedSource) }

        /// Whether the stored model is the name this app writes for a Verity
        /// Sense (`PolarDeviceType.recorded(modelName:)`); any other name,
        /// or none, is not.
        private var isVeritySense: Bool {
            deviceModel.flatMap(PolarDeviceType.recorded(modelName:)) == .veritySense
        }

        /// What happened to the data, in the app's language, for the Morning
        /// Results data-source card.
        var description: String {
            let b = LanguageManager.appBundle
            switch source {
            case .composite?:
                let pct = beatDifferencePercent.map { String(format: "%.1f", locale: LanguageManager.appLocale, $0) } ?? "?"
                return String(localized: "Streamed + strap merged — \(pct)% more beats recovered", bundle: b)
            case .internal?:
                if let db = deviceBeats, db > 0 {
                    return String(localized: "Strap recording (\(db) beats)", bundle: b)
                }
                return String(localized: "Strap recording", bundle: b)
            case .streaming?:
                return streamingDescription
            case nil:
                return String(localized: "\(selectedSource) data used", bundle: b)
            }
        }

        private var streamingDescription: String {
            let b = LanguageManager.appBundle
            if isVeritySense {
                return String(localized: "Streamed from Verity Sense", bundle: b)
            }
            if let db = deviceBeats {
                return String(localized: "Streamed (\(streamingBeats) streamed, \(db) on strap)", bundle: b)
            }
            return String(localized: "Streamed from strap", bundle: b)
        }
    }

    /// A sleep segment boundary in milliseconds relative to recording start
    struct SleepSegmentMs: Codable, Equatable {
        let startMs: Int64
        let endMs: Int64
    }

    enum SessionState: String, Codable {
        case collecting
        case analyzing
        case complete
        case paused // Scored, archived, resumable
        case failed
    }

    /// Whether this session can be resumed
    var isResumable: Bool {
        state == .paused
    }

    /// Metrics imported from external sources (e.g., Elite HRV summary)
    struct ImportedMetrics: Codable {
        let rmssd: Double
        let rmssdRaw: Double
        let artifactPercent: Double
        let source: String
        /// SDNN value (ms) — used by Apple Watch Breathe sessions which only provide SDNN
        let sdnn: Double?

        /// The `source` the Elite HRV summary importer writes.
        static let eliteHRVSource = "Elite HRV"

        init(rmssd: Double, rmssdRaw: Double, artifactPercent: Double, source: String, sdnn: Double? = nil) {
            self.rmssd = rmssd
            self.rmssdRaw = rmssdRaw
            self.artifactPercent = artifactPercent
            self.source = source
            self.sdnn = sdnn
        }
    }

    init(startDate: Date = Date(), tags: [ReadingTag] = [], sessionType: SessionType = .overnight, deviceProvenance: DeviceProvenance? = nil) {
        id = UUID()
        self.startDate = startDate
        state = .collecting
        self.sessionType = sessionType
        self.tags = tags
        self.deviceProvenance = deviceProvenance
    }

    init(
        id: UUID,
        startDate: Date,
        endDate: Date?,
        state: SessionState,
        sessionType: SessionType = .overnight,
        rrSeries: RRSeries?,
        analysisResult: HRVAnalysisResult?,
        artifactFlags: [ArtifactFlags]?,
        recoveryScore: Double? = nil,
        tags: [ReadingTag] = [],
        notes: String? = nil,
        importedMetrics: ImportedMetrics? = nil,
        deviceProvenance: DeviceProvenance? = nil,
        sleepStartMs: Int64? = nil,
        sleepEndMs: Int64? = nil,
        sleepSegments: [SleepSegmentMs]? = nil,
        linkedSessionIds: [UUID]? = nil,
        pausedDate: Date? = nil,
        dataSourceSummary: DataSourceSummary? = nil
    ) {
        self.id = id
        self.startDate = startDate
        self.endDate = endDate
        self.state = state
        self.sessionType = sessionType
        self.rrSeries = rrSeries
        self.analysisResult = analysisResult
        self.artifactFlags = artifactFlags
        self.recoveryScore = recoveryScore
        self.tags = tags
        self.notes = notes
        self.importedMetrics = importedMetrics
        self.deviceProvenance = deviceProvenance
        self.sleepStartMs = sleepStartMs
        self.sleepEndMs = sleepEndMs
        self.sleepSegments = sleepSegments
        self.linkedSessionIds = linkedSessionIds
        self.pausedDate = pausedDate
        self.dataSourceSummary = dataSourceSummary
    }

    /// Validate perceived readiness at the trust boundary.
    ///
    /// The documented domain is 0.0...1.0 and the UI honours
    /// it (`SubjectiveReadinessCard` divides a bounded slider by 10), but this
    /// decoder is also fed by CloudKit-synced records and by archive files
    /// written by other builds. An out-of-domain value reaching
    /// `RecoveryScoreCalculator.subjectiveScore` produces composites like
    /// -99.6 and 3050.4. Out-of-domain is treated as ABSENT rather than
    /// clamped: a value we cannot trust should not silently become a
    /// plausible-looking answer the user never gave.
    static func validPerceivedReadiness(_ raw: Double?) -> Double? {
        raw.flatMap { (0.0 ... 1.0).contains($0) ? $0 : nil }
    }

    // spec:long-function A 40-field Codable decoder cannot be decomposed in
    // Swift. Stored properties must all be initialized before any method on
    // `self` may be called, so `private mutating func decodeSleep(...)` is
    // rejected with "variable 'self.state' captured by a closure before being
    // initialized"; and `id`/`startDate` are `let`, which only `init` may
    // assign. The alternatives are to default every property in its
    // declaration (which weakens the type — a missing assignment stops being a
    // compile error) or to restructure the on-disk JSON into nested groups
    // (a migration, for a formatting rule). Neither is worth it.
    //
    // The order deliberately mirrors `encodeIdentity` /
    // `encodeSleep` / `encodeScoring` / `encodeSubjective`, and the MARK-style
    // group comments below are the read-order contract, so a field added to one
    // side has an obvious home on the other.
    /// Custom decoder to handle missing fields in old data.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        // MARK: identity — mirrors encodeIdentity
        // Schema version: absent in legacy data → defaults to 0. Kept on the
        // session (not discarded) so the archive can refuse to destructively
        // re-write payloads from a NEWER schema than this build.
        sourceSchemaVersion = try Self.payloadSchemaVersion(in: container)
        id = try container.decode(UUID.self, forKey: .id)
        startDate = try container.decode(Date.self, forKey: .startDate)
        endDate = try container.decodeIfPresent(Date.self, forKey: .endDate)
        state = try container.decodeKnown(SessionState.self, forKey: .state, unknown: .complete)
        sessionType = try container.decodeKnownIfPresent(SessionType.self, forKey: .sessionType, unknown: .quick) ?? .overnight
        // Skip heavyweight rrSeries when the lightweight flag is set (dashboard loading)
        rrSeries = decoder.userInfo[.skipRRSeries] as? Bool == true
            ? nil
            : try container.decodeIfPresent(RRSeries.self, forKey: .rrSeries)
        artifactFlags = try container.decodeIfPresent([ArtifactFlags].self, forKey: .artifactFlags)
        if artifactFlags?.contains(where: \.holdsUnknownType) == true {
            sourceSchemaVersion = max(sourceSchemaVersion ?? 0, Self.currentSchemaVersion + 1)
        }
        analysisResult = try container.decodeIfPresent(HRVAnalysisResult.self, forKey: .analysisResult)
        recoveryScore = try container.decodeIfPresent(Double.self, forKey: .recoveryScore)
        tags = try container.decodeIfPresent([ReadingTag].self, forKey: .tags) ?? []
        notes = try container.decodeIfPresent(String.self, forKey: .notes)

        // MARK: sleep — mirrors encodeSleep. All nil for legacy data.
        importedMetrics = try container.decodeIfPresent(ImportedMetrics.self, forKey: .importedMetrics)
        let isLegacyEliteImport = analysisResult?.isLegacyEliteImport(source: importedMetrics?.source) == true
        analysisResult = analysisResult?.withLegacyImportProvenance(source: importedMetrics?.source)
        deviceProvenance = try container.decodeIfPresent(DeviceProvenance.self, forKey: .deviceProvenance)
        sleepStartMs = try container.decodeIfPresent(Int64.self, forKey: .sleepStartMs)
        sleepEndMs = try container.decodeIfPresent(Int64.self, forKey: .sleepEndMs)
        sleepSegments = try container.decodeIfPresent([SleepSegmentMs].self, forKey: .sleepSegments)
        linkedSessionIds = try container.decodeIfPresent([UUID].self, forKey: .linkedSessionIds)
        pausedDate = try container.decodeIfPresent(Date.self, forKey: .pausedDate)
        dataSourceSummary = try container.decodeIfPresent(DataSourceSummary.self, forKey: .dataSourceSummary)
        sleepSnapshot = try container.decodeIfPresent(SleepData.self, forKey: .sleepSnapshot)
        sleepUserAdjusted = try container.decodeIfPresent(Bool.self, forKey: .sleepUserAdjusted)

        // MARK: scoring — mirrors encodeScoring. `trainingSnapshot` migrates
        // out of `analysisResult` for sessions written before it was frozen.
        napRepaired = try container.decodeIfPresent(Bool.self, forKey: .napRepaired)
        vitalsSnapshot = try container.decodeIfPresent(RecoveryVitals.self, forKey: .vitalsSnapshot)
        trainingSnapshot = try container.decodeIfPresent(TrainingContext.self, forKey: .trainingSnapshot)
            ?? analysisResult?.trainingContext
        scoreBreakdown = try container.decodeIfPresent(RecoveryScoreCalculator.ScoreBreakdown.self, forKey: .scoreBreakdown)
        frozenReadiness = try container.decodeIfPresent(Double.self, forKey: .frozenReadiness)
        windowUserAdjusted = try container.decodeIfPresent(Bool.self, forKey: .windowUserAdjusted)
        autoWindowResult = try container.decodeIfPresent(HRVAnalysisResult.self, forKey: .autoWindowResult)
        autoWindowScore = try container.decodeIfPresent(Double.self, forKey: .autoWindowScore)
        hrvDataQuality = try container.decodeKnownIfPresent(HRVDataQuality.self, forKey: .hrvDataQuality, unknown: .insufficient)
        // A legacy Elite import's score was a readiness made from RMSSD alone,
        // not a score the app computed: it is dropped with what it was built on.
        if isLegacyEliteImport {
            recoveryScore = nil
            frozenReadiness = nil
            scoreBreakdown = nil
        }

        // MARK: subjective — mirrors encodeSubjective
        aiContext = try container.decodeIfPresent([String: String].self, forKey: .aiContext)
        perceivedReadiness = Self.validPerceivedReadiness(
            try container.decodeIfPresent(Double.self, forKey: .perceivedReadiness)
        )
        morningFeeling = try container.decodeIfPresent(Int.self, forKey: .morningFeeling)
        // Decode via MorningFeelingTagArray so unknown tags (from a newer
        // build that added tags) are silently dropped rather than failing.
        morningFeelingTags = try (container.decodeIfPresent(MorningFeelingTagArray.self, forKey: .morningFeelingTags))?.tags
        workoutMetadata = try container.decodeIfPresent(WorkoutMetadata.self, forKey: .workoutMetadata)
        healthKitExportedAt = try container.decodeIfPresent(Date.self, forKey: .healthKitExportedAt)
        healthKitExportFailureCount = try container.decodeIfPresent(Int.self, forKey: .healthKitExportFailureCount)
        modifiedAt = try container.decodeIfPresent(Date.self, forKey: .modifiedAt)
    }

    /// The payload's schema version (0 when absent) — or, when it carries a
    /// `SessionState`, `SessionType` or `HRVDataQuality` case this build does
    /// not know, or a recording mode, strap type or sleep-boundary source it
    /// does not know (`DeviceProvenance.RecordingMode`, `StoredDeviceType`,
    /// `SleepBoundarySource`), one
    /// newer than `currentSchemaVersion` whatever it states: a newer build
    /// wrote it, and the decode is lossy, so the archive must refuse to
    /// re-write it. A score-factor impact this build does not know marks it
    /// the same way (`breakdownHoldsUnknownImpact`); an unknown artifact type
    /// is marked by `init(from:)` from the decoded flags
    /// (`ArtifactFlags.holdsUnknownType`), which saves a second walk over
    /// one flag per beat.
    private static func payloadSchemaVersion(in container: KeyedDecodingContainer<CodingKeys>) throws -> Int {
        let stated = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
        let unknownCase = try container.holdsUnknownCase(SessionState.self, forKey: .state)
            || container.holdsUnknownCase(SessionType.self, forKey: .sessionType)
            || container.holdsUnknownCase(HRVDataQuality.self, forKey: .hrvDataQuality)
            || nestedHoldsUnknownCase(DeviceProvenance.RecordingMode.self, in: .deviceProvenance, field: .recordingMode, of: container)
            || nestedHoldsUnknownCase(PolarDeviceType.self, in: .deviceProvenance, field: .deviceType, of: container)
            || nestedHoldsUnknownCase(SleepBoundarySource.self, in: .sleepSnapshot, field: .boundarySource, of: container)
            || breakdownHoldsUnknownImpact(in: container)
        return unknownCase ? max(stated, currentSchemaVersion + 1) : stated
    }

    /// The fields inside a nested value whose cases `payloadSchemaVersion`
    /// checks.
    private enum NestedCaseKey: String, CodingKey {
        case recordingMode, deviceType, boundarySource, factors, impact
    }

    /// Whether the object at `key` holds, at `field`, a string that is not a
    /// case of `T`. False when `key` is absent or null.
    private static func nestedHoldsUnknownCase<T: RawRepresentable>(
        _ type: T.Type, in key: CodingKeys, field: NestedCaseKey, of container: KeyedDecodingContainer<CodingKeys>
    ) throws -> Bool where T.RawValue == String {
        guard container.contains(key), try !container.decodeNil(forKey: key) else { return false }
        return try container.nestedContainer(keyedBy: NestedCaseKey.self, forKey: key).holdsUnknownCase(type, forKey: field)
    }

    /// Whether a factor of the stored score breakdown holds an impact that is
    /// not a case of `ScoreFactor.Impact`. False without a breakdown or
    /// factors; a breakdown holds a handful of factors, so the walk is cheap.
    private static func breakdownHoldsUnknownImpact(in container: KeyedDecodingContainer<CodingKeys>) throws -> Bool {
        guard container.contains(.scoreBreakdown), try !container.decodeNil(forKey: .scoreBreakdown) else { return false }
        let breakdown = try container.nestedContainer(keyedBy: NestedCaseKey.self, forKey: .scoreBreakdown)
        guard breakdown.contains(.factors), try !breakdown.decodeNil(forKey: .factors) else { return false }
        var factors = try breakdown.nestedUnkeyedContainer(forKey: .factors)
        while !factors.isAtEnd {
            let factor = try factors.nestedContainer(keyedBy: NestedCaseKey.self)
            if try factor.holdsUnknownCase(RecoveryScoreCalculator.ScoreFactor.Impact.self, forKey: .impact) { return true }
        }
        return false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try encodeIdentity(into: &container)
        try encodeSleep(into: &container)
        try encodeScoring(into: &container)
        try encodeSubjective(into: &container)
    }

    /// Schema, identity and lifecycle state.
    private func encodeIdentity(into container: inout KeyedEncodingContainer<CodingKeys>) throws {
        try container.encode(Self.currentSchemaVersion, forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        try container.encode(startDate, forKey: .startDate)
        try container.encodeIfPresent(endDate, forKey: .endDate)
        try container.encode(state, forKey: .state)
        try container.encode(sessionType, forKey: .sessionType)
        try container.encodeIfPresent(rrSeries, forKey: .rrSeries)
        try container.encodeIfPresent(artifactFlags, forKey: .artifactFlags)
        try container.encodeIfPresent(analysisResult, forKey: .analysisResult)
        try container.encodeIfPresent(recoveryScore, forKey: .recoveryScore)
        try container.encode(tags, forKey: .tags)
        try container.encodeIfPresent(notes, forKey: .notes)
    }

    /// Sleep boundaries, segments and the frozen sleep snapshot.
    private func encodeSleep(into container: inout KeyedEncodingContainer<CodingKeys>) throws {
        try container.encodeIfPresent(importedMetrics, forKey: .importedMetrics)
        try container.encodeIfPresent(deviceProvenance, forKey: .deviceProvenance)
        try container.encodeIfPresent(sleepStartMs, forKey: .sleepStartMs)
        try container.encodeIfPresent(sleepEndMs, forKey: .sleepEndMs)
        try container.encodeIfPresent(sleepSegments, forKey: .sleepSegments)
        try container.encodeIfPresent(linkedSessionIds, forKey: .linkedSessionIds)
        try container.encodeIfPresent(pausedDate, forKey: .pausedDate)
        try container.encodeIfPresent(dataSourceSummary, forKey: .dataSourceSummary)
        try container.encodeIfPresent(sleepSnapshot, forKey: .sleepSnapshot)
        try container.encodeIfPresent(sleepUserAdjusted, forKey: .sleepUserAdjusted)
    }

    /// Frozen scoring inputs and results — the snapshot set that keeps a
    /// stored score reproducible even as the live calculators change.
    private func encodeScoring(into container: inout KeyedEncodingContainer<CodingKeys>) throws {
        try container.encodeIfPresent(napRepaired, forKey: .napRepaired)
        try container.encodeIfPresent(vitalsSnapshot, forKey: .vitalsSnapshot)
        try container.encodeIfPresent(trainingSnapshot, forKey: .trainingSnapshot)
        try container.encodeIfPresent(scoreBreakdown, forKey: .scoreBreakdown)
        try container.encodeIfPresent(frozenReadiness, forKey: .frozenReadiness)
        try container.encodeIfPresent(windowUserAdjusted, forKey: .windowUserAdjusted)
        try container.encodeIfPresent(autoWindowResult, forKey: .autoWindowResult)
        try container.encodeIfPresent(autoWindowScore, forKey: .autoWindowScore)
        try container.encodeIfPresent(hrvDataQuality, forKey: .hrvDataQuality)
    }

    /// What the user told us, plus workout and HealthKit-export state.
    /// Empty tag arrays are omitted rather than written as `[]`.
    private func encodeSubjective(into container: inout KeyedEncodingContainer<CodingKeys>) throws {
        try container.encodeIfPresent(aiContext, forKey: .aiContext)
        try container.encodeIfPresent(perceivedReadiness, forKey: .perceivedReadiness)
        try container.encodeIfPresent(morningFeeling, forKey: .morningFeeling)
        if let tags = morningFeelingTags, !tags.isEmpty {
            try container.encode(MorningFeelingTagArray(tags), forKey: .morningFeelingTags)
        }
        try container.encodeIfPresent(workoutMetadata, forKey: .workoutMetadata)
        try container.encodeIfPresent(healthKitExportedAt, forKey: .healthKitExportedAt)
        try container.encodeIfPresent(healthKitExportFailureCount, forKey: .healthKitExportFailureCount)
        try container.encodeIfPresent(modifiedAt, forKey: .modifiedAt)
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id, startDate, endDate, state, sessionType, rrSeries, artifactFlags
        case analysisResult, recoveryScore, tags, notes, importedMetrics, deviceProvenance
        case sleepStartMs, sleepEndMs, sleepSegments, linkedSessionIds, pausedDate
        case dataSourceSummary, sleepSnapshot, sleepUserAdjusted, napRepaired, vitalsSnapshot, trainingSnapshot
        case scoreBreakdown, windowUserAdjusted, frozenReadiness
        case autoWindowResult, autoWindowScore
        case hrvDataQuality, perceivedReadiness, morningFeeling, morningFeelingTags
        case aiContext
        case workoutMetadata
        case healthKitExportedAt
        case healthKitExportFailureCount
        case modifiedAt
    }

    /// Duration of the session
    var duration: TimeInterval? {
        guard let endDate else { return nil }
        return endDate.timeIntervalSince(startDate)
    }

    /// Check if session has valid data for analysis
    var isValidForAnalysis: Bool {
        guard let series = rrSeries else { return false }
        return series.points.count >= 120
    }

    // MARK: - Analysis Convenience Accessors

    /// RMSSD from the analysis result (ms)
    var rmssd: Double? {
        analysisResult?.timeDomain.rmssd
    }

    /// Mean heart rate from the analysis result (bpm)
    var meanHR: Double? {
        analysisResult?.timeDomain.meanHR
    }

    /// HRV readiness score (0-10 scale) from ANS metrics
    var readinessScore: Double? {
        analysisResult?.ansMetrics?.readinessScore
    }

    /// Stress index from ANS metrics
    var stressIndex: Double? {
        analysisResult?.ansMetrics?.stressIndex
    }

    // MARK: - Workout Convenience

    /// Sport for workout sessions; nil for all other session types.
    var sport: Sport? { workoutMetadata?.sport }
}

extension HRVSession {
    /// The workout's moving time in seconds, the one figure pace, calories,
    /// race predictions, history baselines and a TCX lap's timer time are
    /// measured on: `WorkoutMetadata.movingSeconds(wallClockDuration:)`, so a
    /// coffee stop mid-run is not counted as running. A session without
    /// workout metadata has no pauses to leave out, so its positive duration
    /// is its moving time. Nil when neither is known.
    var activeWorkoutSeconds: Double? {
        if let workoutMetadata { return workoutMetadata.movingSeconds(wallClockDuration: duration) }
        guard let duration, duration > 0 else { return nil }
        return duration
    }
}

// MARK: - Lenient enum decoding

extension KeyedDecodingContainer {
    /// A `String`-backed enum, with a case this build does not know (written
    /// by a newer build) read as `unknown` instead of failing the whole
    /// payload. A missing key or a non-string value still throws, as
    /// `decode` does.
    func decodeKnown<T: RawRepresentable>(_ type: T.Type, forKey key: Key, unknown: T) throws -> T where T.RawValue == String {
        T(rawValue: try decode(String.self, forKey: key)) ?? unknown
    }

    /// `decodeKnown` for an optional field: nil when the key is absent.
    func decodeKnownIfPresent<T: RawRepresentable>(_ type: T.Type, forKey key: Key, unknown: T) throws -> T? where T.RawValue == String {
        try decodeIfPresent(String.self, forKey: key).map { T(rawValue: $0) ?? unknown }
    }

    /// Whether the key holds a string that is not a case of `T`.
    func holdsUnknownCase<T: RawRepresentable>(_ type: T.Type, forKey key: Key) throws -> Bool where T.RawValue == String {
        guard let raw = try decodeIfPresent(String.self, forKey: key) else { return false }
        return T(rawValue: raw) == nil
    }
}

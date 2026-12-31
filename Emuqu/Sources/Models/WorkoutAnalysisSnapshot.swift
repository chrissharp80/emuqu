import Foundation

// MARK: - Workout Analysis Snapshot
//
// Pre-computed, persistable derivatives of a workout session's raw
// sample stream. Built ONCE at finalize time by
// `WorkoutAnalysisSnapshotBuilder` and stored on
// `WorkoutMetadata.analysisSnapshot`. Every summary render then reads
// cached fields instead of iterating the 3 000+ sample array on every
// SwiftUI body pass (multiple O(n) scans per render is what makes
// post-summary loading feel blocking).
//
// Persisting the snapshot also means the post-workout summary and the
// AI context (the assistant's workout and session facts) read the same
// cached insights. The CSV and PDF exporters do not read it; they work
// from the session and its metadata.
//
// Additive-only field layout. New fields decode to nil for older
// snapshots, so the schema evolves without breaking stored sessions.
struct WorkoutAnalysisSnapshot: Codable, Equatable {
    /// Schema marker for safe forward migration. Bump when the *computation
    /// logic* inside `WorkoutAnalysisSnapshotBuilder` changes such that a
    /// stored snapshot is no longer an accurate reflection of the source
    /// samples. Views that open a session with an older `schemaVersion`
    /// re-run the builder and write the result back so history rebuilds
    /// itself one-visit-at-a-time — no blocking launch-time migration.
    ///
    /// Version history:
    /// - v1: initial schema.
    /// - v2: α1 first-cross detector gained a 120 s warmup
    ///   window + 30 s sustain requirement (so a Zone-1 walk does not
    ///   report a threshold crossing at 4:00). Moving-time detection
    ///   switched from "pace > 0" (which failed at casual walk speeds
    ///   because of a 2.5-m GPS-delta gate upstream) to OR-of-three-signals
    ///   + elapsed-seconds accumulation. Stored v1 snapshots carry the
    ///   old, wrong numbers — rebuild on next view.
    /// - v3: calories are active energy (`WorkoutEnergy`), the load sentence
    ///   reads the workout's TSS-scale load, and percentages are rounded.
    ///
    /// The load sentence's bands (`TrainingLoadBands`) are not a reason to
    /// rebuild: a rebuild recomputes the whole snapshot at today's max HR
    /// and weight, so a stored workout keeps the sentence it was saved with.
    static let currentVersion = 3
    let schemaVersion: Int

    // MARK: α1 physiology

    let alpha1Mean: Double?
    let alpha1Max: Double?
    let alpha1Min: Double?
    /// Seconds the user spent in each α1 regime.
    let secondsBelowAT1: Int?      // α1 ≥ 0.75  (easy — below aerobic threshold)
    let secondsBetweenAT1AT2: Int? // 0.50 ≤ α1 < 0.75 (threshold band)
    let secondsAboveAT2: Int?      // α1 < 0.50  (hard — above anaerobic)
    /// First downward α1 = 0.75 crossing — the α1-derived LT1 estimate.
    let firstAT1CrossingOffsetSec: Int?
    var firstAT1CrossingHR: Int?
    /// The α1 band (easy / threshold / hard) the user spent the most time
    /// in. The hero's pill shows `effort`, not this.
    let dominantAlpha1BandRaw: String?

    /// How hard the session was, read from the stored band times, so a
    /// workout saved by any build is named by the rule in force. Nil without
    /// α1.
    var effort: SessionEffort? {
        guard let secondsBelowAT1, let secondsBetweenAT1AT2, let secondsAboveAT2 else { return nil }
        return SessionEffort(.init(easy: secondsBelowAT1, threshold: secondsBetweenAT1AT2, veryHard: secondsAboveAT2))
    }

    // MARK: HR zone distribution

    /// Time in each of Z1..Z5 in seconds. Zones derived from
    /// user-max-HR at finalize time (not session peak).
    private(set) var hrZoneSeconds: [Int]?
    private(set) var dominantHRZone: Int?   // 1-5
    private(set) var dominantHRZonePercent: Int?  // 0-100

    // MARK: Splits

    /// Index of the fastest split (1-based). Nil for indoor / no-track.
    private(set) var fastestSplitIndex: Int?
    private(set) var fastestSplitPaceSecPerKm: Double?
    private(set) var slowestSplitIndex: Int?
    private(set) var slowestSplitPaceSecPerKm: Double?

    // MARK: Derived energy / economy

    let movingTimeSec: Int?
    let movingTimePercent: Int?
    private(set) var vamMetersPerHour: Double?           // vertical ascent rate
    private(set) var calorieRatePerHour: Double?         // kcal/hr
    private(set) var estimatedTotalCalories: Double?
    private(set) var strideLengthMeters: Double?
    let powerHRRatio: Double?               // W/bpm (running economy proxy)
    private(set) var gradeAdjustedPaceSecPerKm: Double?

    // MARK: Relative effort / context

    /// "Hardest session in the last N days" label if applicable. nil
    /// when no history context was available.
    let relativeEffortLabel: String?

    // MARK: Session narrative

    /// The "how you did" coach-style narrative string, pre-generated so
    /// the in-app card and the assistant's session facts quote the same
    /// text. Nil rather than empty when there was nothing to say.
    private(set) var howYouDidNarrative: String?
    /// Hero plain-English α1 summary ("Solid aerobic-base effort…").
    var heroNarrative: String?
    /// Locale identifier of the language the narratives were written in.
    /// Nil on snapshots stored before it was recorded.
    var narrativeLanguage: String?

    /// The narratives are stored as text in one language. A snapshot from
    /// an older schema, or written in a language other than the app's
    /// current one (a language switch, or a workout synced from a device set
    /// to another language), is rebuilt when the workout is opened.
    var needsRebuild: Bool {
        schemaVersion < Self.currentVersion || narrativeLanguage != LanguageManager.appLocale.identifier
    }

    // MARK: Init

    // spec:long-function A memberwise initializer is one assignment per stored
    // property and nothing else — no branches, no calls, no logic to extract.
    // Swift additionally forbids calling a helper on `self` before every stored
    // property is initialized, so the body cannot be split even mechanically.
    // Splitting the TYPE would be the real fix; that is tracked separately and
    // is not a formatting change.
    init(
        schemaVersion: Int = WorkoutAnalysisSnapshot.currentVersion,
        alpha1Mean: Double? = nil,
        alpha1Max: Double? = nil,
        alpha1Min: Double? = nil,
        secondsBelowAT1: Int? = nil,
        secondsBetweenAT1AT2: Int? = nil,
        secondsAboveAT2: Int? = nil,
        firstAT1CrossingOffsetSec: Int? = nil,
        firstAT1CrossingHR: Int? = nil,
        dominantAlpha1BandRaw: String? = nil,
        hrZoneSeconds: [Int]? = nil,
        dominantHRZone: Int? = nil,
        dominantHRZonePercent: Int? = nil,
        fastestSplitIndex: Int? = nil,
        fastestSplitPaceSecPerKm: Double? = nil,
        slowestSplitIndex: Int? = nil,
        slowestSplitPaceSecPerKm: Double? = nil,
        movingTimeSec: Int? = nil,
        movingTimePercent: Int? = nil,
        vamMetersPerHour: Double? = nil,
        calorieRatePerHour: Double? = nil,
        estimatedTotalCalories: Double? = nil,
        strideLengthMeters: Double? = nil,
        powerHRRatio: Double? = nil,
        gradeAdjustedPaceSecPerKm: Double? = nil,
        relativeEffortLabel: String? = nil,
        howYouDidNarrative: String? = nil,
        heroNarrative: String? = nil,
        narrativeLanguage: String? = LanguageManager.appLocale.identifier
    ) {
        self.schemaVersion = schemaVersion
        self.alpha1Mean = alpha1Mean
        self.alpha1Max = alpha1Max
        self.alpha1Min = alpha1Min
        self.secondsBelowAT1 = secondsBelowAT1
        self.secondsBetweenAT1AT2 = secondsBetweenAT1AT2
        self.secondsAboveAT2 = secondsAboveAT2
        self.firstAT1CrossingOffsetSec = firstAT1CrossingOffsetSec
        self.firstAT1CrossingHR = firstAT1CrossingHR
        self.dominantAlpha1BandRaw = dominantAlpha1BandRaw
        self.hrZoneSeconds = hrZoneSeconds
        self.dominantHRZone = dominantHRZone
        self.dominantHRZonePercent = dominantHRZonePercent
        self.fastestSplitIndex = fastestSplitIndex
        self.fastestSplitPaceSecPerKm = fastestSplitPaceSecPerKm
        self.slowestSplitIndex = slowestSplitIndex
        self.slowestSplitPaceSecPerKm = slowestSplitPaceSecPerKm
        self.movingTimeSec = movingTimeSec
        self.movingTimePercent = movingTimePercent
        self.vamMetersPerHour = vamMetersPerHour
        self.calorieRatePerHour = calorieRatePerHour
        self.estimatedTotalCalories = estimatedTotalCalories
        self.strideLengthMeters = strideLengthMeters
        self.powerHRRatio = powerHRRatio
        self.gradeAdjustedPaceSecPerKm = gradeAdjustedPaceSecPerKm
        self.relativeEffortLabel = relativeEffortLabel
        self.howYouDidNarrative = howYouDidNarrative?.isEmpty == true ? nil : howYouDidNarrative
        self.heroNarrative = heroNarrative?.isEmpty == true ? nil : heroNarrative
        self.narrativeLanguage = narrativeLanguage
    }

    /// This snapshot with its calories set to the energy the workout was
    /// saved with (`WorkoutMetadata.activeKilocalories`), the rate scaled
    /// over the same moving time. Unchanged when it had no calories.
    func withActiveEnergy(_ kilocalories: Double) -> WorkoutAnalysisSnapshot {
        guard let total = estimatedTotalCalories, total > 0 else { return self }
        var copy = self
        copy.estimatedTotalCalories = kilocalories
        copy.calorieRatePerHour = calorieRatePerHour.map { $0 * kilocalories / total }
        return copy
    }

    /// This snapshot with `kilocalories` as its calories and the calorie
    /// rate over the active `durationSec`, as the builder sets them
    /// (`WorkoutProfileFiguresRestore`, on a copy that has none).
    func withCalories(_ kilocalories: Double, durationSec: TimeInterval) -> WorkoutAnalysisSnapshot {
        var copy = self
        copy.estimatedTotalCalories = kilocalories
        copy.calorieRatePerHour = durationSec > 0 ? kilocalories / (durationSec / 3_600.0) : nil
        return copy
    }

    /// The time in each heart-rate zone with the zone that took the most and
    /// its share, as the snapshot stores them.
    struct HeartRateZones: Equatable, Sendable {
        let seconds: [Int]?
        let dominantZone: Int?
        let dominantPercent: Int?

        /// No zone figures.
        static let withheld = HeartRateZones(seconds: nil, dominantZone: nil, dominantPercent: nil)
    }

    /// This snapshot with its zone figures replaced by `zones`
    /// (`HealthDataShaping.withProfileFigures`).
    func withHeartRateZones(_ zones: HeartRateZones) -> WorkoutAnalysisSnapshot {
        var copy = self
        (copy.hrZoneSeconds, copy.dominantHRZone, copy.dominantHRZonePercent) = (zones.seconds, zones.dominantZone, zones.dominantPercent)
        return copy
    }

    /// This snapshot without its calories and calorie rate, worked out at a
    /// body weight (`HealthDataShaping.withProfileFigures`).
    func withoutCalories() -> WorkoutAnalysisSnapshot {
        var copy = self
        copy.estimatedTotalCalories = nil
        copy.calorieRatePerHour = nil
        return copy
    }

    /// This snapshot without the figures measured from the workout's
    /// distance alone: the grade-adjusted pace and the stride length
    /// (`HealthDataShaping`, when the pedometer measured that distance).
    func withoutDistancePace() -> WorkoutAnalysisSnapshot {
        var copy = self
        copy.strideLengthMeters = nil
        copy.gradeAdjustedPaceSecPerKm = nil
        return copy
    }

    /// This snapshot without what was measured along a route read from Apple
    /// Health (`WorkoutMetadata.routeFromAppleHealth`): the fastest and
    /// slowest split paces and the figures measured from the distance; and,
    /// when the elevation was measured along it (`elevation`), the vertical
    /// ascent rate and the how-you-did narrative, which quotes the climb. The
    /// narrative is marked for a rebuild (`needsRebuild`), so each device
    /// writes it again from what it holds.
    func withoutAppleHealthRoute(elevation: Bool) -> WorkoutAnalysisSnapshot {
        var copy = withoutDistancePace()
        (copy.fastestSplitIndex, copy.fastestSplitPaceSecPerKm) = (nil, nil)
        (copy.slowestSplitIndex, copy.slowestSplitPaceSecPerKm) = (nil, nil)
        guard elevation else { return copy }
        copy.vamMetersPerHour = nil
        copy.howYouDidNarrative = nil
        copy.narrativeLanguage = nil
        return copy
    }

    /// This snapshot with `local`'s zone figures where it has none, and
    /// `local`'s calories and calorie rate where it has neither: an upload
    /// left them out because they rest on a profile value Apple Health
    /// filled in (`CloudSessionPayload.withoutProfileFigures`). Only when
    /// both describe the same workout span (`movingTimeSec`).
    func restoringProfileFigures(from local: WorkoutAnalysisSnapshot) -> WorkoutAnalysisSnapshot {
        guard movingTimeSec == local.movingTimeSec else { return self }
        var merged = self
        if hrZoneSeconds == nil, dominantHRZone == nil, dominantHRZonePercent == nil {
            merged = merged.withHeartRateZones(HeartRateZones(
                seconds: local.hrZoneSeconds, dominantZone: local.dominantHRZone, dominantPercent: local.dominantHRZonePercent
            ))
        }
        if estimatedTotalCalories == nil, calorieRatePerHour == nil {
            merged.estimatedTotalCalories = local.estimatedTotalCalories
            merged.calorieRatePerHour = local.calorieRatePerHour
        }
        return merged
    }

    /// This snapshot with `local`'s figures put back where an upload left
    /// them out (`withoutDistancePace`, `withoutAppleHealthRoute`), when both
    /// describe the same workout span (`movingTimeSec`). The narrative comes
    /// back only beside a hero narrative in the same language.
    func restoringAppleHealthFigures(from local: WorkoutAnalysisSnapshot) -> WorkoutAnalysisSnapshot {
        guard movingTimeSec == local.movingTimeSec else { return self }
        var merged = self
        merged.strideLengthMeters = strideLengthMeters ?? local.strideLengthMeters
        merged.gradeAdjustedPaceSecPerKm = gradeAdjustedPaceSecPerKm ?? local.gradeAdjustedPaceSecPerKm
        if fastestSplitIndex == nil, slowestSplitIndex == nil {
            (merged.fastestSplitIndex, merged.fastestSplitPaceSecPerKm) = (local.fastestSplitIndex, local.fastestSplitPaceSecPerKm)
            (merged.slowestSplitIndex, merged.slowestSplitPaceSecPerKm) = (local.slowestSplitIndex, local.slowestSplitPaceSecPerKm)
        }
        merged.vamMetersPerHour = vamMetersPerHour ?? local.vamMetersPerHour
        if howYouDidNarrative == nil, heroNarrative != nil, heroNarrative == local.heroNarrative {
            merged.howYouDidNarrative = local.howYouDidNarrative
            merged.narrativeLanguage = local.narrativeLanguage
        }
        return merged
    }
}

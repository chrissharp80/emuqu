// A workout's load on the TSS scale: power, heart rate, METs, Banister TRIMP or
// the route-history estimate, in precedence order.

import Foundation

extension WorkoutMetadata {
    // MARK: - Preferred training load (cross-source resolver)
    //
    // Published research (TrainingPeaks, Stryd RSS, Coggan)
    // is consistent: power-based TSS is significantly more accurate than
    // HR-based TSS for variable-intensity work because HR lags and
    // undercounts surges. When a power meter contributed to the session,
    // powerTSS is the canonical load number — not a fallback. This
    // resolver makes that the rule across the app: display tiles, the
    // recent-workouts list, the AI coach, and load-trajectory rows all
    // pick the best available source through the same property.
    //
    // Scale note: powerTSS, hrTSS and the METs load are calibrated so
    // 100 = one hour at threshold. luciaTRIMP (used only when no hrTSS was
    // stored: HRmax or HRrest unknown at finalize, or a legacy session) and
    // extrapolatedTRIMP (`RouteTRIMPEstimator`, the backup for HR-dropout
    // sessions) are stored on Banister's TRIMP scale, and are placed on the
    // TSS scale through the hrTSS rule (`HeartRateAnchors.tss`) before they
    // are shown, summed or compared, so every tier reads on one scale.
    enum TrainingLoadSource: String {
        /// Coggan power-based TSS. Best available; HR-independent.
        case power
        /// HR-based TSS (HRSS formulation). Solid for steady efforts.
        case hr
        /// Metabolic-equivalent-of-task load derived from
        /// the workout's per-sample `mets` curve (which itself comes
        /// from sport × pace × grade). Works on any workout that has
        /// GPS or foot-pod pace — no HR, no power, no saved route
        /// required. Stored when the rows are saved (`metLoad`), and worked
        /// out from the rows for a workout that has none stored.
        case mets
        /// Banister Lucia TRIMP. Older scale, last-resort.
        case banister
        /// Route-history extrapolation when HR was lost mid-workout.
        case routeHistory

        /// Whether the value stored for this source is on Banister's TRIMP
        /// scale, so it goes through the hrTSS rule (`HeartRateAnchors.tss`)
        /// before it meets a TSS.
        var isTRIMPScale: Bool { self == .banister || self == .routeHistory }

        /// Canonical short label for a workout's load. Every source's value
        /// is on the TSS scale by the time it is shown (`preferredTrainingLoad`,
        /// `effectiveLoad`), so every source reads "LOAD".
        var displayLabel: String { String(localized: "LOAD", bundle: LanguageManager.appBundle) }
    }

    /// METs-based load on the same TSS scale (100 = 1 h
    /// at threshold). Sum METs × dt across the sample stream to get
    /// MET-hours, then normalize against a 12-MET threshold anchor
    /// (Friel / ACSM convention for lactate-threshold metabolic rate
    /// in a fit endurance athlete). The math is honest on its scale:
    ///   • 1 hr steady walk at 4 METs → 33 (matches "easy aerobic")
    ///   • 30 min hard run at 14 METs → 58 (matches "tempo")
    ///   • 1 hr threshold ride at 12 METs → 100 (anchor)
    ///
    /// Why this is a sensible fallback above luciaTRIMP for HR-missing
    /// sessions: it uses real captured physical motion (pace + grade)
    /// rather than a synthesized HR. For the user's daily walk where
    /// the strap dropped, this returns ~30–40 instead of 1.
    ///
    /// Uses the richest path the data supports: the per-sample stream, else
    /// one bucket from distance and duration. The bucket's duration comes
    /// from the per-second samples, so a session with a distance but no
    /// samples returns nil, as does one with no usable motion data at all.
    var computedMETLoad: Double? {
        perSampleMETLoad() ?? bucketMETLoad()
    }

    /// The METs load the load reads: the one stored with the rows
    /// (`metLoad`), else worked out from the rows held now.
    var storedOrComputedMETLoad: Double? {
        metLoad ?? computedMETLoad
    }

    /// Stores the METs load of the rows as they now stand, where the rows
    /// are saved or rebuilt (Stop, a recovery or trim, a rebuild from Apple
    /// Health). A copy whose pedometer rows lost their readings in iCloud
    /// (`holdsMETLoadReadings`) keeps the load stored by the device that
    /// held them: worked out again here it would count less.
    mutating func storeMETLoad() {
        guard holdsMETLoadReadings || metLoad == nil else { return }
        metLoad = computedMETLoad
    }

    /// Whether this copy holds the readings its METs load is worked out
    /// from: no row may be the pedometer's, or a row that may be still
    /// carries its pace or METs. A copy pulled from iCloud by a device that
    /// never held the workout has those left out
    /// (`HealthDataShaping.withoutMotionReadings`).
    var holdsMETLoadReadings: Bool {
        let rows = pedometerRows
        guard !rows.isEmpty else { return true }
        return (samples ?? []).contains { rows.contains($0.offsetSec) && ($0.mets != nil || $0.paceSecPerKm != nil) }
    }

    /// Path A — per-sample integration. Most accurate; uses every pace+grade
    /// tick. Skipped when the stream is too sparse or all-nil, and abandoned
    /// unless at least a quarter of the samples carried a usable METs reading —
    /// below that the foot pod / GPS usually stopped reporting pace partway
    /// through, and integrating would dramatically underestimate the real effort.
    private func perSampleMETLoad() -> Double? {
        guard let samples, samples.count >= 30 else { return nil }
        let sorted = samples.sorted { $0.offsetSec < $1.offsetSec }
        var metHours = 0.0
        var validRows = 0
        for i in 0 ..< sorted.count {
            guard let mets = sorted[i].mets, mets > 0 else { continue }
            metHours += mets * Self.sampleSeconds(sorted, at: i) / 3600.0
            validRows += 1
        }
        guard validRows * 4 >= sorted.count, metHours > 0.01 else { return nil }
        return loadFromMETHours(metHours)
    }

    /// How long the sample at `i` represents. Capped at 30 s — anything longer
    /// is a real recording gap (pause, GPS dropout) and we shouldn't claim the
    /// user was working at the prior MET level through it.
    private static func sampleSeconds(_ sorted: [WorkoutSample], at i: Int) -> Double {
        guard i + 1 < sorted.count else { return 1.0 }
        let gap = sorted[i + 1].offsetSec - sorted[i].offsetSec
        return min(30.0, max(1.0, Double(gap)))
    }

    /// Path B — single-bucket fallback. Uses total distance, moving
    /// duration and sport, so a walk whose per-sample pace was too sparse
    /// for Path A (GPS dropped, or the Stryd didn't carry per-second pace)
    /// still gets a load number here. The moving duration is the last
    /// sample's offset (`totalDurationSec`), so a workout with no samples at
    /// all gets nil from this path too.
    ///
    /// This is the path that keeps strap-dropped daily
    /// walks from landing at "1 TRIMP" when every other tier returns nil.
    /// Coarse but honest: the same MET table each per-sample MET uses
    /// (`METLookup`), read once at the session's mean speed.
    private func bucketMETLoad() -> Double? {
        guard let distance = distanceMeters, distance > 50,
              let avgKmh = averageKmh(),
              let bucketMETs = METLookup.mets(sport: sport, speedKmh: avgKmh), bucketMETs > 0,
              let durationSec = totalDurationSec(), durationSec >= 60
        else { return nil }
        return loadFromMETHours(bucketMETs * (durationSec / 3600.0))
    }

    /// Mean km/h from the session totals — distance / elapsed.
    /// Used by the single-bucket METs fallback when per-sample pace
    /// isn't usable.
    private func averageKmh() -> Double? {
        guard let distance = distanceMeters, distance > 0,
              let durationSec = totalDurationSec(), durationSec > 0
        else { return nil }
        let km = distance / 1000.0
        let hours = durationSec / 3600.0
        let kmh = km / hours
        // Sanity ceiling at 60 km/h — anything above means GPS
        // accumulated noise (e.g. car-leg in the track). Don't
        // claim a 30 MET sprint in that case.
        guard kmh > 0.5, kmh < 60 else { return nil }
        return kmh
    }

    /// Moving seconds: the last sample's offset. The ticker stamps each
    /// sample with the moving-time counter and records none while paused,
    /// so this excludes paused stretches. Nil without samples — the caller
    /// is welcome to use `endDate - startDate` from the parent session.
    func totalDurationSec() -> Double? {
        if let last = samples?.max(by: { $0.offsetSec < $1.offsetSec })?.offsetSec {
            return Double(last)
        }
        return nil
    }

    private func loadFromMETHours(_ metHours: Double) -> Double? {
        guard metHours > 0.01 else { return nil }
        // Threshold-equivalent MET-hour for normalisation. 12 METs
        // is a reasonable anchor for a fit endurance athlete's
        // lactate threshold (ACSM / Friel). Could later be
        // personalised from the user's VO2max, but a fixed anchor
        // keeps the ratio self-consistent across sessions and
        // across users until we do that work properly.
        let thresholdMETs = 12.0
        let load = metHours / thresholdMETs * 100.0
        return load > 0.5 ? load : nil
    }

    /// Power TSS: the stored figure when there is one, otherwise derived at
    /// read time from the stored NP and `ftp` (the user's effective FTP,
    /// `FTPAnchors.current`), so a workout finalized before an FTP was known
    /// gains one without a re-archive.
    ///
    /// Coggan formula: `IF² × moving hours × 100`, where
    /// `IF = NP / FTP`, computed by `TrainingLoadPrecedence.readTimePowerTSS`
    /// so this figure and the one ATL/CTL count are the same. Nil when NP or
    /// FTP is missing.
    func powerTSS(ftp: TrainingLoadPrecedence.FTPAnchors) -> Double? {
        storedPowerTSS ?? TrainingLoadPrecedence.readTimePowerTSS(self, ftp: ftp)
    }

    /// The power TSS frozen at finalize, re-derived over MOVING time.
    ///
    /// TSS is IF² × hours of effort × 100, and NP is computed over the moving
    /// samples only, so the hours must be moving hours too. A stored value can
    /// cover start-to-stop wall-clock time, so a 60-minute ride with a 30-minute
    /// café stop at IF 0.8 stores 96 TSS instead of 64. When the frozen
    /// IF (which carries the FTP of that day) and the per-second samples are
    /// both present, the moving-time figure is returned; otherwise the stored
    /// value. Stored fields only, so it is safe off the main actor.
    var storedPowerTSS: Double? {
        if let intensity = intensityFactor, intensity > 0,
           let movingSec = totalDurationSec(), movingSec > 60 {
            return intensity * intensity * (movingSec / 3600.0) * 100.0
        }
        guard let stored = powerTSS, stored > 0 else { return nil }
        return stored
    }

    /// Confidence `RouteTRIMPEstimator` gives an estimate built with no
    /// prior run of the route (today's own ratio, scaled). Anything above
    /// it was built from at least one prior run.
    static let routeEstimateNoPriorConfidence = 0.4

    /// The recorded HR load must be below this share of the route estimate
    /// for the estimate to replace it. The estimate blends 60 % prior and
    /// 40 % recorded, so recorded < 0.5 × estimate means the recorded load
    /// is under ~37 % of the user's usual load on that route — a strap
    /// dropout (TRIMP ≈ 2), not an easy day (which the 60/40 blend would
    /// otherwise inflate).
    static let routeDropoutRecordedShare = 0.5

    /// True when the route-history estimate, not the recorded HR load, is
    /// this workout's load: the estimate rests on prior runs of the same
    /// route, and the recorded TRIMP is a dropout fraction of it. Stored
    /// fields only, so `TrainingLoadPrecedence` applies the same rule.
    var routeEstimateReplacesHRLoad: Bool {
        guard let estimate = extrapolatedTRIMP, estimate > 0,
              let confidence = extrapolationConfidence,
              confidence > Self.routeEstimateNoPriorConfidence
        else { return false }
        return (luciaTRIMP ?? 0) < Self.routeDropoutRecordedShare * estimate
    }

    /// Preferred numeric load + the source it came from: the tier
    /// `TrainingLoadPrecedence.stored` picks under the FTPs `ftp`
    /// (`FTPAnchors.current(settings)` of the settings the caller renders
    /// with), on the TSS scale at `heartRate` (`TrainingLoadPrecedence.onTSSScale`),
    /// the figure ATL/CTL count. Order is by published accuracy:
    ///   1. powerTSS (Coggan, with Stryd / cycling power; either
    ///      the stored value over moving time OR derived at read time
    ///      from NP and the current effective FTP — incl. auto-estimate)
    ///   2. extrapolatedTRIMP, only when `routeEstimateReplacesHRLoad`:
    ///      the strap dropped, so every HR-derived figure below is a
    ///      fraction of the real effort
    ///   3. hrTSS (HRSS, with HR + LTHR)
    ///   4. METs-based load (per-sample sport+pace+grade)
    ///   5. luciaTRIMP (Banister, HR-only)
    ///   6. extrapolatedTRIMP (route-history, when nothing else exists)
    ///
    /// Callers use the source tag to label the displayed number
    /// honestly ("Coggan · power", "METs · partial", etc.).
    /// The TSS-scale load the training-load series counts for this workout
    /// (`preferredTrainingLoad`); 0 when it has none.
    nonisolated func countedTrainingLoad(
        ftp: TrainingLoadPrecedence.FTPAnchors, heartRate: TrainingLoadSeries.HeartRateAnchors
    ) -> Double {
        preferredTrainingLoad(ftp: ftp, heartRate: heartRate)?.value ?? 0
    }

    nonisolated func preferredTrainingLoad(
        ftp: TrainingLoadPrecedence.FTPAnchors, heartRate: TrainingLoadSeries.HeartRateAnchors
    ) -> (value: Double, source: TrainingLoadSource)? {
        TrainingLoadPrecedence.stored(self, ftp: ftp).map { TrainingLoadPrecedence.onTSSScale($0, anchors: heartRate) }
    }
}

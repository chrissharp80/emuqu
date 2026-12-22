import CoreLocation
import Foundation

// MARK: - Workout Analyzer
//
// Pure-value transforms that turn an RR stream + GPS track into a populated
// WorkoutMetadata. Called from WorkoutRecorder.finalizeSession before archive
// write so persisted sessions carry metrics end-to-end.
//
// Metrics produced here:
//   • Banister TRIMP — exponential, HRR-based, sex-aware. Persisted in the
//     `luciaTRIMP` field (misnamed field retained for schema compat; a
//     future migration can rename).
//   • hrTSS — HRSS formulation: session TRIMP ÷ 1-hour-at-LTHR TRIMP × 100.
//   • Pa:Hr decoupling — first-half vs second-half pace/HR efficiency drift
//   • Efficiency factor — normalized-pace / avg HR for the session
//   • Splits — auto-emitted every 1 km (metric) or 1 mile (imperial)
//   • gpsPolyline — Google-style polyline encoding of the track
//
// HRR capture is a separate service (HRRCaptureService) because it needs a
// live post-stop window, not a retrospective pass over data.
//
// ─────────────────────────────────────────────────────────────────
// SCIENTIFIC BASIS (what's implemented and why):
//
// TRIMP (Banister 1991):
//   • Formula: TRIMP = Σ (dur_min × HRR × A × e^(k·HRR))
//   • Male:   A = 0.64, k = 1.92
//   • Female: A = 0.86, k = 1.67
//     From Banister's original sex-split lactate-HR regressions. Yes, the
//     sex binary is 1970s-era; more recent work (Manresa-Rocamora 2021 and
//     others) shows individual variability exceeds the male/female gap,
//     but a properly-individual TRIMPi (Manzi 2009, r = 0.77-0.87 with
//     race performance) requires lab blood-lactate testing users don't
//     have. Banister's coefficients are the best accepted defaults when
//     we only have HR + HRmax + HRrest.
//   • HRR = (HR − HRrest) / (HRmax − HRrest) — Karvonen heart-rate reserve.
//     Accounts for resting HR, which Edwards's %HRmax zone method ignores
//     (a fit person with resting HR 50 and a novice with resting HR 75 at
//     the same HR 150 are NOT doing the same internal work).
//   • Range: 0-4.37 TRIMP/min male, 0-4.57 TRIMP/min female (at HRR = 1).
//   • Continuous integration, not zoned — no spurious jumps across zone
//     lines (a limitation of Edwards's method cited across the literature).
//
// hrTSS (HRSS formulation):
//   • Formula: hrTSS = (session TRIMP / 1hr-at-LTHR TRIMP) × 100
//   • Rationale: TSS's canonical meaning is "1 hour at threshold = 100".
//     TrainingPeaks's actual proprietary formula isn't published; this
//     HRSS derivation (Fellrnr; intervals.icu uses an equivalent method)
//     reaches the same definitional endpoint using Banister on the
//     reference-hour baseline. Cleaner than `duration × IF² × 100`,
//     which is definitionally correct only for mid-range intensities and
//     breaks down at the tails.
//   • Requires HRmax and HRrest; returns nil rather than guess if either is
//     missing. LTHR is OPTIONAL and falls back to 0.88 × HRmax (see below).
//     `WorkoutAnalyzerMathTests` pins this behaviour.
//
// LTHR:
//   • User override preferred. Friel's 30-min TT / last-20-min-avg
//     protocol is the gold standard; he explicitly rejects %HRmax
//     heuristics ("do not use 220-age... as likely wrong as right").
//   • Heuristic fallback: 0.88 × HRmax (midpoint of Friel's 85-90 %
//     band for fit endurance athletes).
//   • Rogers & Gronwald 2021 showed DFA α1 crossing 0.75 during
//     exercise corresponds to VT1 within ~2 bpm on average (ICC 0.96 for
//     HR in 15 men; individual limits about ±10 bpm, weaker in later
//     cohorts — see the LiveDFAAnalyzer header). The post-summary
//     shows this HR as an LT1 (aerobic-threshold) estimate only. It is
//     NOT offered as an LTHR value: LT1 sits well below LTHR, and using
//     it as the hrTSS denominator would inflate every later load figure
//     (see ThresholdCards+LT1Estimate.swift). It never modifies TRIMP / hrTSS
//     inputs.
//
// What's NOT implemented and why:
//   • Lucia TRIMP (2003, 3-zone VT-based) — published but "no training
//     study on Lucia's method has been conducted to validate it by
//     demonstrating dose-response relationships" (Fellrnr review).
//   • Edwards TRIMP (1993, 5-zone %HRmax) — kept only as the fallback
//     when HRrest is unknown. Known limitations: arbitrary zone
//     boundaries, linear weighting understates high-intensity cost.
//   • Stagno modified TRIMP (2007) — validated for team sports
//     (correlation with ΔVO2max r = 0.8) but uses group-average zone
//     weights; no real advantage over Banister for endurance.
//   • Power-TSS — gold standard for cycling / power-meter running.
//     Computed outside this analyzer (`powerTSS`) when power and an FTP
//     (user-set or auto-estimated) exist, and preferred over TRIMP then.
//   • TRIMPi (Manzi 2009) — most predictive (r=0.77-0.87) but needs
//     blood lactate testing.
//
// Source links:
//   • Banister:    https://fellrnr.com/wiki/TRIMP
//   • Lucia (and validation gap): https://www.trainingimpulse.com/lucias-trimp-0
//   • Manzi TRIMPi: https://pubmed.ncbi.nlm.nih.gov/19812506/
//   • Rogers & Gronwald α1 2021: https://pmc.ncbi.nlm.nih.gov/articles/PMC7845545/
//   • 2024 α1 reliability study: https://www.frontiersin.org/journals/physiology/articles/10.3389/fphys.2024.1329360/full
//   • Friel LTHR protocol:       https://www.trainingpeaks.com/learn/articles/joe-friel-s-quick-guide-to-setting-zones/
// ─────────────────────────────────────────────────────────────────
enum WorkoutAnalyzer {
    // MARK: - Public entry point

    /// Sex coefficients for Banister's exponential TRIMP (Banister 1991).
    /// Men:   y = 0.64 × e^(1.92 × HRR)
    /// Women: y = 0.86 × e^(1.67 × HRR)
    enum BanisterSex: Codable, Sendable {
        case male, female

        /// The coefficients for a biological-sex setting: female for
        /// `.female`, else male (the published default) rather than a guess.
        init(_ setting: UserSettings.BiologicalSex?) {
            self = setting == .female ? .female : .male
        }
    }

    /// Steps of a track (step `i` runs from fix `i - 1` to fix `i`) that a
    /// paused stretch makes not count: `paused` steps add neither distance nor
    /// time, `gaps` (the step across a resume) add distance but not time.
    /// `breaks` are the steps into a new recorded segment (`TrackSegments`):
    /// nothing was recorded across them, so they add neither distance, time
    /// nor heart rate, and the stored track keeps them as segment starts.
    struct TrackPauses: Equatable, Sendable {
        var paused: Set<Int> = []
        var gaps: Set<Int> = []
        var breaks: Set<Int> = []

        /// Whether step `i` adds neither distance nor time.
        func leavesOut(_ i: Int) -> Bool {
            paused.contains(i) || breaks.contains(i)
        }
    }

    /// Compute all workout-flavoured metrics from the raw inputs.
    /// - Parameters:
    ///   - rrPoints: RR interval points captured during the session.
    ///   - startDate: Absolute session start (used to align GPS fixes).
    ///   - track: GPS fixes, in chronological order. Empty for indoor sports.
    ///   - userMaxHR: User's physiological max HR (from Settings, else 208 − 0.7 × age).
    ///     Used as the canonical denominator for %HRmax zoning. Session-peak fallback
    ///     only when this is nil — which it never is in practice, but keeps the
    ///     function pure / testable in isolation.
    ///   - sex: Banister coefficients. Callers with no recorded sex pass the
    ///     default `.male` — the more common published default, with slightly
    ///     higher weighting at high intensities.
    /// - Returns: A populated WorkoutMetadata ready to merge into the existing one.
    static func analyze(
        sport: Sport,
        rrPoints: [RRPoint],
        startDate: Date,
        track: [CLLocation],
        userMaxHR: Int? = nil,
        userRestingHR: Int? = nil,
        userLTHR: Int? = nil,
        sex: BanisterSex = .male,
        splitDistanceMeters: Double = 1_000,
        pauses: TrackPauses = TrackPauses()
    ) -> WorkoutMetadata {
        // luciaTRIMP is Banister — continuous, HRR-based, sex-aware. It falls
        // back to Edwards 5-zone when resting HR / max HR aren't both known, so
        // the analyzer still returns something meaningful in edge cases.
        var metadata = WorkoutMetadata(sport: sport)
        metadata.luciaTRIMP = computeTRIMP(
            rrPoints: rrPoints, userMaxHR: userMaxHR, userRestingHR: userRestingHR, sex: sex
        )
        // HRSS-style hrTSS: session TRIMP normalised against the TRIMP of one
        // hour at LTHR. Equals 100 for exactly 1 hour at threshold — the
        // definitional meaning of a "1-hour threshold effort = 100 TSS".
        metadata.hrTSS = computeHrTSS(rrPoints: rrPoints, userMaxHR: userMaxHR, userRestingHR: userRestingHR, userLTHR: userLTHR, sex: sex)
        if !track.isEmpty {
            attachGPSDerived(
                to: &metadata, track: track, rrPoints: rrPoints,
                startDate: startDate, splitDistanceMeters: splitDistanceMeters, pauses: pauses
            )
        }
        return metadata
    }

    /// Distance, polyline, splits and decoupling — everything that needs a GPS
    /// track.
    ///
    /// Elevation is deliberately NOT computed here. WorkoutLocationManager is
    /// the single source of truth: it uses CMAltimeter when available (±0.5 m)
    /// and falls back to GPS altitude with a proper noise gate only when no
    /// barometer is present. Summing raw GPS altitude deltas here (no gate)
    /// produces ~2x inflated gain and would overwrite the live barometric
    /// measurement in the finalize step.
    private static func attachGPSDerived(
        to metadata: inout WorkoutMetadata,
        track: [CLLocation],
        rrPoints: [RRPoint],
        startDate: Date,
        splitDistanceMeters: Double,
        pauses: TrackPauses
    ) {
        metadata.distanceMeters = computeDistance(track: track, pauses: pauses)
        metadata.gpsPolyline = encodePolyline(track: track)
        metadata.gpsFixTimes = encodeFixTimes(track: track)
        let starts = TrackSegments.starts(Array(pauses.breaks), count: track.count)
        metadata.gpsSegmentStarts = starts.isEmpty ? nil : starts
        // Splits carry no α1 yet: the per-second samples are attached after
        // this analyzer runs. `splitsEnrichedWithAlpha1` fills the column in
        // once they are.
        metadata.splits = computeSplits(
            track: track, rrPoints: rrPoints,
            startDate: startDate, splitDistanceMeters: splitDistanceMeters, pauses: pauses
        )
        let decoupling = computeDecoupling(track: track, rrPoints: rrPoints, startDate: startDate, pauses: pauses)
        metadata.decouplingPercent = decoupling.decouplingPercent
        metadata.efficiencyFactor = decoupling.overallEfficiencyFactor
    }

    // MARK: - TRIMP (Banister exponential, HRR-based)

    /// Banister 1991 TRIMP: continuous integration, sex-dependent exponential
    /// scaling on heart-rate reserve. Per-beat contribution:
    ///
    ///   TRIMP = Σ (durMin × HRR × A × e^(k × HRR))
    ///
    /// where HRR = (HR − HRrest) / (HRmax − HRrest) and (A, k) are
    /// sex-specific coefficients: (0.64, 1.92) for men, (0.86, 1.67) for
    /// women. The asymmetry reflects observed differences in the
    /// lactate-vs-HR curve across sexes in Banister's original work.
    /// Range at HRR = 1: 0.64·e^1.92 ≈ 4.37 TRIMP/min for men,
    /// 0.86·e^1.67 ≈ 4.57 TRIMP/min for women.
    ///
    /// Why Banister instead of Edwards zone TRIMP:
    ///   • Continuous — no "jump" in stress score when HR crosses a zone line.
    ///   • HRR-based — accounts for resting HR, so a fit person with HRrest
    ///     50 and HR 150 doesn't score the same as an unfit person with
    ///     HRrest 75 and HR 150.
    ///   • Exponential — the scientifically observed relationship between
    ///     HR and blood lactate is non-linear; linear zone weights
    ///     dramatically understate the physiological cost of Zone 5 work.
    ///
    /// Needs BOTH userMaxHR and userRestingHR to compute HRR properly. When
    /// either is missing we fall back to Edwards 5-zone with userMaxHR (or
    /// session peak in the deepest fallback) so the function always returns
    /// *something* meaningful — but callers should strongly prefer providing
    /// the real numbers for day-to-day comparability.
    static func computeTRIMP(
        rrPoints: [RRPoint],
        userMaxHR: Int? = nil,
        userRestingHR: Int? = nil,
        sex: BanisterSex = .male
    ) -> Double? {
        guard rrPoints.count >= 30 else { return nil }
        let hrs = rrPoints.compactMap { point -> (Double, Double)? in
            guard point.rr_ms > 0 else { return nil }
            return (60_000.0 / Double(point.rr_ms), Double(point.rr_ms) / 1_000.0)
        }
        guard !hrs.isEmpty else { return nil }
        // Banister when we have both HRmax and HRrest; otherwise Edwards, so
        // older callers and test doubles still get a number.
        guard let maxHR = userMaxHR, maxHR > 0,
              let restHR = userRestingHR, restHR > 0, maxHR > restHR
        else { return edwardsTRIMPFallback(hrs: hrs, userMaxHR: userMaxHR) }
        return banisterTRIMP(hrs: hrs, maxHR: Double(maxHR), restHR: Double(restHR), sex: sex)
    }

    /// Core Banister integration. `hrs` is a list of (HR-bpm, duration-seconds)
    /// tuples — one per RR beat. Returns the integrated TRIMP across all beats.
    static func banisterTRIMP(
        hrs: [(Double, Double)],
        maxHR: Double,
        restHR: Double,
        sex: BanisterSex
    ) -> Double {
        let range = maxHR - restHR
        guard range > 0 else { return 0 }
        return hrs.reduce(0.0) { total, beat in
            total + banisterTRIMP(minutes: beat.1 / 60.0, heartRateReserve: (beat.0 - restHR) / range, sex: sex)
        }
    }

    /// Banister TRIMP of one stretch at one intensity — the single
    /// implementation of the weighting, for a beat here and for a whole
    /// workout at its average HR (`HealthWorkoutSummary.calculateTrimp`).
    ///
    /// Banister TRIMP: dur_min × HRR × A·e^(b·HRR); male A=0.64 b=1.92,
    /// female A=0.86 b=1.67 — Morton, Fitz-Clarke & Banister, J Appl Physiol
    /// 1990;69(3):1171-1177 (coeffs: Banister 1991, Physiological Testing of
    /// Elite Athletes). A and b come from TrainingConstants.TRIMP; the code
    /// calls them `scale` and `weighting`. HRR (Karvonen):
    /// (HR − HRrest)/(HRmax − HRrest) — Karvonen, Kentala & Mustala, Ann Med
    /// Exp Biol Fenn 1957;35(3):307-315. Clamped to [0,1] so a spike past max
    /// HR doesn't explode the exponential.
    static func banisterTRIMP(minutes: Double, heartRateReserve: Double, sex: BanisterSex) -> Double {
        let scale: Double = (sex == .male) ? TrainingConstants.TRIMP.maleScale : TrainingConstants.TRIMP.femaleScale
        let weighting: Double = (sex == .male) ? TrainingConstants.TRIMP.maleWeighting : TrainingConstants.TRIMP.femaleWeighting
        let hrr = max(0, min(heartRateReserve, 1.0))
        return minutes * hrr * (scale * exp(weighting * hrr))
    }

    /// Edwards 5-zone fallback. Used only when userRestingHR isn't known,
    /// so the function still returns a sensible-ish number in edge cases
    /// (direct callers, tests). Production path always provides HRrest.
    private static func edwardsTRIMPFallback(
        hrs: [(Double, Double)],
        userMaxHR: Int?
    ) -> Double? {
        let denominator: Double
        if let userMax = userMaxHR, userMax > 0 {
            denominator = Double(userMax)
        } else {
            guard let peakHR = hrs.map(\.0).max(), peakHR > 0 else { return nil }
            denominator = peakHR
        }
        return hrs.reduce(0.0) { total, beat in
            let frac = beat.0 / denominator
            guard let bin = edwardsBins.first(where: { $0.range.contains(frac) }) else { return total }
            return total + (beat.1 / 60.0) * bin.weight
        }
    }

    /// Edwards' five %HRmax bands and their linear weights.
    private static let edwardsBins: [(range: ClosedRange<Double>, weight: Double)] = [
            (0.50 ... 0.60, 1),
            (0.60 ... 0.70, 2),
            (0.70 ... 0.80, 3),
            (0.80 ... 0.90, 4),
            (0.90 ... 2.00, 5)
        ]

    // MARK: - hrTSS (HRSS-style: session TRIMP vs 1-hour-at-LTHR TRIMP)

    /// Heart-rate Training Stress Score via the HRSS formulation
    /// (Fellrnr / intervals.icu): normalise the session's Banister TRIMP
    /// against the TRIMP produced by exactly one hour at the user's LTHR.
    ///
    ///   hrTSS = session_TRIMP / TRIMP_1hr_at_LTHR × 100
    ///
    /// This gives the definitionally-correct meaning of TSS — "a 1-hour
    /// effort at threshold = 100 points." It's superior to the older
    /// `duration × IF² × 100` approximation because (a) it uses Banister's
    /// physiologically-grounded exponential rather than a squared ratio,
    /// and (b) it naturally rewards steady threshold work the way power-TSS
    /// does without needing power data.
    ///
    /// LTHR defaults to 0.88 × userMaxHR when `userLTHR` is nil. Friel
    /// explicitly warns the %HRmax estimate is less accurate than a field-
    /// tested LTHR — once the user runs a 30-min time trial and sets LTHR
    /// in Settings, all subsequent hrTSS comparisons become more reliable.
    /// hrTSS (HRSS): session_TRIMP / TRIMP(1h at LTHR) × 100 —
    /// intervals.icu/Fellrnr; LTHR≈0.88·HRmax est. per Friel.
    static func computeHrTSS(
        rrPoints: [RRPoint],
        userMaxHR: Int? = nil,
        userRestingHR: Int? = nil,
        userLTHR: Int? = nil,
        sex: BanisterSex = .male
    ) -> Double? {
        guard let sessionTRIMP = computeTRIMP(
            rrPoints: rrPoints, userMaxHR: userMaxHR, userRestingHR: userRestingHR, sex: sex
        ), sessionTRIMP > 0 else { return nil }
        // HRmax and HRrest are REQUIRED — without them there is no heart-rate
        // reserve to anchor against, so skip hrTSS rather than publish a number
        // built on guesses.
        //
        // LTHR is optional and falls back to 0.88 × HRmax (the standard
        // population approximation); a missing LTHR does NOT skip the metric.
        // `WorkoutAnalyzerMathTests` pins this behaviour.
        guard let maxHR = userMaxHR, maxHR > 0,
              let restHR = userRestingHR, restHR > 0,
              maxHR > restHR
        else { return nil }
        let lthr = (userLTHR.map { $0 > 0 ? Double($0) : nil } ?? nil) ?? Double(maxHR) * TrainingLoadSeries.HeartRateAnchors.estimatedLTHRFractionOfMaxHR
        return hrTSS(fromTRIMP: sessionTRIMP, lthr: lthr, maxHR: Double(maxHR), restHR: Double(restHR), sex: sex)
    }

    /// A Banister TRIMP on the TSS scale (HRSS): `trimp` divided by the TRIMP
    /// of one hour at `lthr` through the same coefficients, times 100, so one
    /// hour at threshold is 100 as it is for power TSS. The one rule every
    /// TRIMP-scale load goes through before it is added to or compared with a
    /// TSS: the strap's stored hrTSS, an Apple Health workout scored from its
    /// average HR, a stored TRIMP or route estimate with no hrTSS. Nil when
    /// the anchors leave no reserve, or LTHR sits at or below resting HR.
    static func hrTSS(fromTRIMP trimp: Double, lthr: Double, maxHR: Double, restHR: Double, sex: BanisterSex) -> Double? {
        guard maxHR > restHR else { return nil }
        let reference = banisterTRIMP(minutes: 60, heartRateReserve: (lthr - restHR) / (maxHR - restHR), sex: sex)
        guard reference > 0 else { return nil }
        return trimp / reference * 100.0
    }

    // MARK: - GPS derivations

    static func computeDistance(track: [CLLocation], pauses: TrackPauses = TrackPauses()) -> Double {
        guard !pauses.paused.isEmpty || !pauses.breaks.isEmpty else { return WorkoutGeometry.trackLengthMeters(track) }
        guard track.count >= 2 else { return 0 }
        return (1 ..< track.count).reduce(0.0) { total, i in
            pauses.leavesOut(i) ? total : total + track[i].distance(from: track[i - 1])
        }
    }

    /// Raw sum of upward altitude steps. Only for slices too short to smooth;
    /// over a real track GPS altitude noise roughly doubles this.
    static func computeElevationGain(track: [CLLocation]) -> Double {
        guard track.count >= 2 else { return 0 }
        var gain = 0.0
        for i in 1 ..< track.count {
            let delta = track[i].altitude - track[i - 1].altitude
            if delta > 0 { gain += delta }
        }
        return gain
    }

    // MARK: - Splits

    static func computeSplits(
        track: [CLLocation],
        rrPoints: [RRPoint],
        startDate: Date,
        splitDistanceMeters: Double = 1_000,
        pauses: TrackPauses = TrackPauses()
    ) -> [Split] {
        guard let firstFix = track.first, track.count >= 2 else { return [] }
        // Beats on the wall clock, consumed step by step so each split averages
        // the HR of its own moving steps.
        var beats = HRCursor(samples: hrSamplesWithWallClock(rrPoints: rrPoints, startDate: startDate))
        _ = beats.take(through: firstFix.timestamp, counting: false)
        var splits: [Split] = []
        var splitStartIdx = 0
        var run = SplitRun()
        for i in 1 ..< track.count {
            run.add(step: i, of: track, pauses: pauses, beats: &beats)
            guard run.distance >= splitDistanceMeters else { continue }
            splits.append(split(index: splits.count + 1, track: track, from: splitStartIdx, to: i, run: run, breaks: pauses.breaks))
            splitStartIdx = i
            run = SplitRun()
        }
        return splits
    }

    /// Distance, moving time and HR accumulated since the last split, leaving
    /// out what `TrackPauses` marks: a paused step adds nothing and its beats
    /// are dropped; a gap (the step across a resume) adds its distance but
    /// neither time nor HR — the same rule as `movingHalves`.
    private struct SplitRun {
        var distance = 0.0
        var seconds = 0.0
        var hrSum = 0.0
        var hrCount = 0

        mutating func add(step i: Int, of track: [CLLocation], pauses: TrackPauses, beats: inout HRCursor) {
            let moving = !pauses.leavesOut(i) && !pauses.gaps.contains(i)
            let taken = beats.take(through: track[i].timestamp, counting: moving)
            guard !pauses.leavesOut(i) else { return }
            distance += track[i].distance(from: track[i - 1])
            guard moving else { return }
            seconds += track[i].timestamp.timeIntervalSince(track[i - 1].timestamp)
            hrSum += taken.sum
            hrCount += taken.count
        }
    }

    private static func split(
        index splitIndex: Int,
        track: [CLLocation],
        from splitStartIdx: Int,
        to i: Int,
        run: SplitRun,
        breaks: Set<Int>
    ) -> Split {
        let distance = run.distance
        let duration = run.seconds
        return Split(
            index: splitIndex,
            distanceMeters: distance,
            durationSeconds: duration,
            averageHR: run.hrCount > 0 ? run.hrSum / Double(run.hrCount) : nil,
            averagePaceSecPerKm: duration > 0 ? (duration / (distance / 1_000)) : nil,
            elevationGainMeters: splitElevationGain(track: track, from: splitStartIdx, to: i, breaks: breaks),
            averageAlpha1: nil // populated by enrichSplitsWithAlpha1 post-pass
        )
    }

    /// A split's climb through the same smoothed, sustained-run filter the
    /// session total uses (`BarometricAltitudeProcessor`), so the splits add
    /// up to roughly the headline gain instead of ~2× it from summing raw GPS
    /// altitude jitter. Slices too short to smooth fall back to the raw sum.
    /// Summed per recorded segment of the slice, so no climb is taken across
    /// a join between segments (`TrackPauses.breaks`).
    private static func splitElevationGain(track: [CLLocation], from start: Int, to end: Int, breaks: Set<Int>) -> Double {
        let starts = breaks.filter { $0 > start && $0 <= end }.map { $0 - start }
        return TrackSegments.split(Array(track[start ... end]), starts: starts).reduce(0.0) { $0 + splitElevationGain($1) }
    }

    private static func splitElevationGain(_ fixes: [CLLocation]) -> Double {
        guard fixes.count >= 3 else { return computeElevationGain(track: fixes) }
        return BarometricAltitudeProcessor.process(
            samples: fixes.map { (timestamp: $0.timestamp, altitudeMeters: $0.altitude) },
            smootherWindow: min(15, fixes.count)
        ).gainMeters
    }

    /// `metadata`'s splits with each one's mean α1 from the samples already on
    /// it, or its splits unchanged when it has no samples. Call once the
    /// samples are attached (workout finalize) and again whenever α1
    /// re-analysis rewrites them. The split windows come from the splits' own
    /// moving times (`enrichSplitsWithAlpha1`); the stored polyline, its fixes
    /// spread across `duration`, only anchors the first fix, which its
    /// reconstruction places at `startDate`.
    static func splitsEnrichedWithAlpha1(
        _ metadata: WorkoutMetadata,
        startDate: Date,
        duration: TimeInterval?
    ) -> [Split]? {
        guard let splits = metadata.splits, let samples = metadata.samples else { return metadata.splits }
        let track = metadata.gpsPolyline.map { GPXExporter.decode(polyline: $0, startDate: startDate, duration: duration) } ?? []
        return enrichSplitsWithAlpha1(splits: splits, samples: samples, startDate: startDate, track: track)
    }

    /// Post-pass that adds `averageAlpha1` to each split using the workout
    /// samples' α1 column. Splits are emitted from `computeSplits` first
    /// (which only knows GPS + RR), then this enrichment runs once the
    /// samples exist.
    ///
    /// Samples are stamped in ACTIVE seconds (the clock stops while paused),
    /// and a split's `durationSeconds` is its moving time, pauses excluded.
    /// So each split's window is laid end to end on the active clock: it
    /// starts where the previous one ended (the first at the first fix's
    /// offset, normally the GPS warm-up before it) and lasts the split's
    /// moving time. Neither the paused stretches nor the GPS steps taken
    /// while paused shift the windows, and no track timestamps are needed
    /// past the first.
    static func enrichSplitsWithAlpha1(
        splits: [Split],
        samples: [WorkoutSample],
        startDate: Date,
        track: [CLLocation]
    ) -> [Split] {
        guard !splits.isEmpty else { return splits }
        let alphaPoints = alphaOffsets(of: samples)
        guard !alphaPoints.isEmpty else { return splits }
        var windowStart = track.first.map { max(0, $0.timestamp.timeIntervalSince(startDate)) } ?? 0
        return splits.map { split in
            let windowEnd = windowStart + split.durationSeconds
            var enrichedSplit = split
            enrichedSplit.averageAlpha1 = averageAlpha1(
                of: alphaPoints, from: Int(windowStart.rounded()), to: Int(windowEnd.rounded())
            )
            windowStart = windowEnd
            return enrichedSplit
        }
    }

    /// (offsetSec, alpha1) for every sample that carried an α1 value.
    private static func alphaOffsets(of samples: [WorkoutSample]) -> [(Int, Double)] {
        samples.compactMap { sample in
            guard let alpha = sample.alpha1 else { return nil }
            return (sample.offsetSec, alpha)
        }
    }

    /// Mean α1 over one split's window, or nil when no sample fell inside it.
    private static func averageAlpha1(of alphaPoints: [(Int, Double)], from start: Int, to end: Int) -> Double? {
        let inWindow = alphaPoints.filter { $0.0 >= start && $0.0 < end }
        guard !inWindow.isEmpty else { return nil }
        return inWindow.map(\.1).reduce(0, +) / Double(inWindow.count)
    }

    // MARK: - Decoupling & Efficiency Factor

    struct DecouplingResult {
        let decouplingPercent: Double?
        let overallEfficiencyFactor: Double?
    }

    /// Pa:Hr decoupling — first-half vs second-half efficiency drift.
    /// A positive % means the second half required higher HR for the same pace
    /// (aerobic efficiency loss); small values (<5%) mean the athlete is at or
    /// below their aerobic threshold.
    ///
    /// The halves split the MOVING time, and paused steps (`pauses`) count
    /// toward neither pace nor HR: a mid-run café stop otherwise sat in one
    /// half as slow moving time and read as a large efficiency loss.
    ///
    /// Minimums: ≥ 5 minutes AND ≥ 500 m of moving session
    /// (`isLongEnoughForDecoupling`). Below those, the
    /// half-session efficiency ratio explodes into nonsense values
    /// (observed "-274.4%" for a 2-minute house walk). Return nil instead
    /// and let the UI hide the metric.
    static func computeDecoupling(
        track: [CLLocation],
        rrPoints: [RRPoint],
        startDate: Date,
        pauses: TrackPauses = TrackPauses()
    ) -> DecouplingResult {
        let empty = DecouplingResult(decouplingPercent: nil, overallEfficiencyFactor: nil)
        guard track.count >= 4 else { return empty }
        let hrSamples = hrSamplesWithWallClock(rrPoints: rrPoints, startDate: startDate)
        let halves = movingHalves(track: track, hrSamples: hrSamples, pauses: pauses)
        guard isLongEnoughForDecoupling(halves.first.merged(with: halves.second)),
              let ef1 = halves.first.efficiency, let ef2 = halves.second.efficiency, ef1 > 0 else { return empty }
        return DecouplingResult(
            decouplingPercent: (ef1 - ef2) / ef1 * 100.0,
            // Overall EF uses the whole moving session.
            overallEfficiencyFactor: halves.first.merged(with: halves.second).efficiency
        )
    }

    /// Moving distance, moving time and HR beats of one half of a session.
    struct MovingHalf {
        var distance = 0.0
        var seconds = 0.0
        var hrSum = 0.0
        var hrCount = 0

        /// Pace (m/s) per bpm, or nil without movement or heart rate.
        var efficiency: Double? {
            guard seconds > 0, distance > 0, hrCount > 0 else { return nil }
            let avgHR = hrSum / Double(hrCount)
            return avgHR > 0 ? (distance / seconds) / avgHR : nil
        }

        func merged(with other: MovingHalf) -> MovingHalf {
            MovingHalf(
                distance: distance + other.distance, seconds: seconds + other.seconds,
                hrSum: hrSum + other.hrSum, hrCount: hrCount + other.hrCount
            )
        }
    }

    /// Walks the track's steps once, filling the first half until half the
    /// moving time is used, then the second. A paused step adds nothing; a
    /// gap (the step across a resume) adds its distance but neither time nor
    /// HR. Beats are swept with a forward-only cursor, so this stays linear.
    private static func movingHalves(
        track: [CLLocation],
        hrSamples: [HRWallClockSample],
        pauses: TrackPauses
    ) -> (first: MovingHalf, second: MovingHalf) {
        var halves = (first: MovingHalf(), second: MovingHalf())
        guard let firstFix = track.first, track.count > 1 else { return halves }
        let halfTime = movingSeconds(track: track, pauses: pauses) / 2
        var cursor = HRCursor(samples: hrSamples)
        _ = cursor.take(through: firstFix.timestamp, counting: false)
        for i in 1 ..< track.count {
            let counted = !pauses.leavesOut(i) && !pauses.gaps.contains(i)
            let beats = cursor.take(through: track[i].timestamp, counting: counted)
            guard !pauses.leavesOut(i) else { continue }
            let seconds = counted ? track[i].timestamp.timeIntervalSince(track[i - 1].timestamp) : 0
            let step = MovingHalf(distance: track[i].distance(from: track[i - 1]), seconds: seconds, hrSum: beats.sum, hrCount: beats.count)
            if halves.first.seconds < halfTime {
                halves.first = halves.first.merged(with: step)
            } else {
                halves.second = halves.second.merged(with: step)
            }
        }
        return halves
    }

    private static func movingSeconds(track: [CLLocation], pauses: TrackPauses) -> Double {
        guard track.count > 1 else { return 0 }
        return (1 ..< track.count).reduce(0.0) { total, i in
            pauses.leavesOut(i) || pauses.gaps.contains(i)
                ? total : total + track[i].timestamp.timeIntervalSince(track[i - 1].timestamp)
        }
    }

    /// Forward-only walk over time-ordered HR samples.
    private struct HRCursor {
        let samples: [HRWallClockSample]
        var index = 0

        /// Consumes every sample up to and including `end`; returns their HR
        /// sum and count when `counting`, else drops them.
        mutating func take(through end: Date, counting: Bool) -> (sum: Double, count: Int) {
            var sum = 0.0
            var count = 0
            while index < samples.count, samples[index].timestamp <= end {
                if counting {
                    sum += samples[index].hr
                    count += 1
                }
                index += 1
            }
            return (sum, count)
        }
    }

    /// Friel's 5% decoupling line, applied to the pace too: decoupling
    /// compares pace per beat between the halves, so it reads drift only when
    /// the pace was held. Halves whose pace differs by more than the drift the
    /// ratio reads cannot tell drift from pacing.
    static let decouplingSteadyPacePercent = 5.0

    /// The second half's average speed against the first's, in percent, by
    /// time from the first sample with a distance to the last; nil without
    /// distance in both halves.
    static func halfPaceChangePercent(_ samples: [WorkoutSample]) -> Double? {
        let moving = samples.filter { $0.distanceMeters != nil }
        guard let first = moving.first, let last = moving.last, last.offsetSec > first.offsetSec else { return nil }
        let midOffset = first.offsetSec + (last.offsetSec - first.offsetSec) / 2
        guard let mid = moving.first(where: { $0.offsetSec >= midOffset }),
              mid.offsetSec > first.offsetSec, last.offsetSec > mid.offsetSec,
              let d0 = first.distanceMeters, let d1 = mid.distanceMeters, let d2 = last.distanceMeters else { return nil }
        let firstSpeed = (d1 - d0) / Double(mid.offsetSec - first.offsetSec)
        let secondSpeed = (d2 - d1) / Double(last.offsetSec - mid.offsetSec)
        guard firstSpeed > 0 else { return nil }
        return (secondSpeed - firstSpeed) / firstSpeed * 100
    }

    /// Whether decoupling over `samples` reads drift: the pace changed by no
    /// more than `decouplingSteadyPacePercent` between the halves. True when
    /// the samples hold too little distance to tell.
    static func decouplingMeasuresDrift(_ samples: [WorkoutSample]) -> Bool {
        guard let change = halfPaceChangePercent(samples) else { return true }
        return abs(change) <= decouplingSteadyPacePercent
    }

    /// Shortest moving time decoupling is reported for, live or finished.
    static let decouplingMinimumMovingSeconds = 300
    /// Shortest moving distance decoupling is reported for.
    static let decouplingMinimumDistanceMeters = 500.0

    /// Below 5 minutes or 500 m the half-session efficiency ratio explodes into
    /// nonsense (an observed "-274.4%" for a 2-minute house walk), so the
    /// metric is withheld rather than shown. Read on the moving session the
    /// halves are built from (`movingHalves`), so a pause neither counts
    /// toward the minimum nor sits in a half.
    static func isLongEnoughForDecoupling(_ moving: MovingHalf) -> Bool {
        moving.seconds >= Double(decouplingMinimumMovingSeconds) && moving.distance >= decouplingMinimumDistanceMeters
    }

    // MARK: - Polyline encoding

    /// Google-style polyline encoding (precision 5). Compact, widely supported
    /// for downstream rendering. Altitude is encoded as a parallel series
    /// concatenated after the coordinate polyline, separated by `\n`.
    static func encodePolyline(track: [CLLocation]) -> Data? {
        guard !track.isEmpty else { return nil }
        let coordPoly = encode(coordinates: track.map(\.coordinate))
        let altPoly = encode(altitudes: track.map(\.altitude))
        let joined = "\(coordPoly)\n\(altPoly)"
        return joined.data(using: .utf8)
    }

    /// When each fix of the track was taken, in the polyline value encoding:
    /// the first fix's time in tenths of a second since the reference date,
    /// then each fix's difference from the one before. Stored beside the
    /// polyline (`WorkoutMetadata.gpsFixTimes`) so an export can give each
    /// point its real time. Nil for an empty track.
    static func encodeFixTimes(track: [CLLocation]) -> Data? {
        guard !track.isEmpty else { return nil }
        var result = ""
        var previous = 0
        for fix in track {
            let tenths = scaledInt(fix.timestamp.timeIntervalSinceReferenceDate, by: 10)
            result += encode(value: tenths - previous)
            previous = tenths
        }
        return result.data(using: .utf8)
    }

    /// Scale a coordinate or altitude to the fixed-point integer the polyline
    /// format uses, without trapping.
    ///
    /// `Int(_:)` on a `Double` is a TRAP, not a throw, for NaN, infinity, and
    /// anything outside `Int`'s range — an immediate process kill with no catch
    /// site. A malformed `<ele>` in an imported GPX file reaches exactly this
    /// conversion.
    ///
    /// `GPXImporter` rejects those values at the parse boundary. This is the
    /// second line: an encoder that cannot crash regardless of what reaches it,
    /// because the importer is one caller and this is shared by every
    /// track-producing path.
    ///
    /// The clamp is ±`Int.max / 8`, not `Int.min ... Int.max`: the encoders
    /// subtract the previous value (`lat - prevLat`) and then shift the
    /// difference left one bit, so a value at `Int.max` after one at a negative
    /// value would trap on the subtraction. Two values within ±2⁶⁰ differ by at
    /// most 2⁶¹, which survives both the subtraction and the shift. Real
    /// coordinates (±18 000 000 at 1e5) and altitudes are far inside it.
    private static func scaledInt(_ value: Double, by factor: Double) -> Int {
        guard value.isFinite else { return 0 }
        let limit = Double(Int.max / 8)
        return Int(min(max((value * factor).rounded(), -limit), limit))
    }

    private static func encode(coordinates: [CLLocationCoordinate2D]) -> String {
        var result = ""
        var prevLat = 0
        var prevLon = 0
        for coord in coordinates {
            let lat = scaledInt(coord.latitude, by: 1e5)
            let lon = scaledInt(coord.longitude, by: 1e5)
            result += encode(value: lat - prevLat)
            result += encode(value: lon - prevLon)
            prevLat = lat
            prevLon = lon
        }
        return result
    }

    private static func encode(altitudes: [Double]) -> String {
        var result = ""
        var prev = 0
        for alt in altitudes {
            let scaled = scaledInt(alt, by: 10)
            result += encode(value: scaled - prev)
            prev = scaled
        }
        return result
    }

    private static func encode(value: Int) -> String {
        var v = value < 0 ? ~(value << 1) : (value << 1)
        var result = ""
        while v >= 0x20 {
            let chunk = ((0x20 | (v & 0x1f)) + 63)
            if let scalar = Unicode.Scalar(chunk) {
                result.append(Character(scalar))
            }
            v >>= 5
        }
        if let scalar = Unicode.Scalar(v + 63) {
            result.append(Character(scalar))
        }
        return result
    }

    // MARK: - HR wall-clock helpers

    struct HRWallClockSample {
        let timestamp: Date
        let hr: Double
    }

    /// Build (wall-clock Date, HR bpm) pairs on the gap-corrected timeline
    /// (`gapCorrectedOffsetsMs`), so HR lines up with GPS time after dropouts.
    static func hrSamplesWithWallClock(rrPoints: [RRPoint], startDate: Date) -> [HRWallClockSample] {
        zip(rrPoints, gapCorrectedOffsetsMs(rrPoints)).compactMap { point, offsetMs in
            guard point.rr_ms > 0 else { return nil }
            let timestamp = startDate.addingTimeInterval(Double(offsetMs) / 1000.0)
            return HRWallClockSample(timestamp: timestamp, hr: 60_000.0 / Double(point.rr_ms))
        }
    }

    /// Each beat's offset from session start (ms) on the wall-clock timeline.
    /// `t_ms` counts only received beats, so it stops advancing during a
    /// Bluetooth dropout while GPS time keeps going. Where beats carry
    /// `wallClockMs` (ms since the stream started, which the workout starts
    /// with itself), the time lost to each dropout is added back: the
    /// correction is the running maximum of how far wall-clock time has
    /// pulled ahead of `t_ms`, so it grows at each gap and ignores the small
    /// jitter of beats delivered in batches. It is measured from the stream's
    /// start, not from the first beat: `t_ms` starts at zero with the first
    /// beat received, which comes only once the strap links, so measured
    /// from it every beat would sit that link wait too early against the
    /// GPS, the samples and the stop. Recordings without `wallClockMs` (H10 internal)
    /// have no gaps and keep `t_ms` as is.
    static func gapCorrectedOffsetsMs(_ rrPoints: [RRPoint]) -> [Int64] {
        var correctionMs: Int64 = 0
        return rrPoints.map { point in
            if let wall = point.wallClockMs {
                correctionMs = max(correctionMs, wall - point.t_ms)
            }
            return point.t_ms + correctionMs
        }
    }

    /// The beats at or before `endDate`, placed on the wall clock with the
    /// time lost to strap dropouts added back (`gapCorrectedOffsetsMs`): the
    /// beats' own clock sums received intervals and falls behind the wall
    /// clock at each dropout, so a beat received after `endDate` can carry a
    /// `t_ms` before it.
    static func rrPoints(_ points: [RRPoint], endingAt endDate: Date, sessionStart: Date) -> [RRPoint] {
        let endMs = Int64((endDate.timeIntervalSince(sessionStart) * 1000).rounded())
        return zip(points, gapCorrectedOffsetsMs(points))
            .filter { $0.1 <= endMs }
            .map(\.0)
    }
}

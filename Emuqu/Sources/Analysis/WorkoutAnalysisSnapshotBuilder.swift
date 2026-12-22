import Foundation

// MARK: - WorkoutAnalysisSnapshotBuilder
//
// Pure-function pipeline that turns the session's raw sample stream +
// metadata context into a persistable `WorkoutAnalysisSnapshot`. One
// pass over `samples[]` computes every derivation the UI and the PDF
// surface, so neither SwiftUI re-renders nor the PDF generator ever
// need to iterate the raw array again.
//
// Single responsibility: take observed values in, produce analytic
// derivatives out. No I/O, no side effects, safe to call from any
// thread.
enum WorkoutAnalysisSnapshotBuilder {
    /// Inputs bundle — makes the signature readable without a
    /// proliferation of positional args.
    struct Inputs {
        let sport: Sport
        let durationSec: TimeInterval
        let distanceMeters: Double?
        let elevationGainMeters: Double?
        let elevationLossMeters: Double?
        let meanHR: Double?
        let userMaxHR: Int
        let bodyWeightKg: Double
        /// The energy the workout was saved with
        /// (`WorkoutMetadata.activeKilocalories`); nil works it out from
        /// `samples` at `bodyWeightKg` (`WorkoutEnergy.activeKilocalories(of:)`).
        let activeKilocalories: Double?
        let samples: [WorkoutSample]
        let splits: [Split]
        /// The workout's load on the TSS scale (`preferredTrainingLoad`), the
        /// figure its LOAD tile shows.
        let load: Double?
        let decouplingPercent: Double?
    }

    /// Everything the single pass over `samples` accumulates. Bundled so the
    /// pass can be lifted out of `build` without turning into a fifteen-value
    /// tuple return.
    private struct SamplePass {
        var bands = Alpha1ReportCards.Alpha1Bands()
        var alphaSum = 0.0
        var alphaCount = 0
        var alphaMin = Double.infinity
        var alphaMax = -Double.infinity
        var zoneSecs = [0, 0, 0, 0, 0]
        /// Steps taken: each sample's cadence over the seconds it stands for,
        /// so stationary seconds (no cadence) add none.
        var stepCount = 0.0
        var movingSec = 0

        /// Five HR zones by percentage of max: 50-60 / 60-70 / 70-80 /
        /// 80-90 / 90+. Anything under 50 % is not counted as zone time.
        mutating func addZoneTime(_ dt: Int, heartRate hr: Int, maxHR: Int) {
            switch Double(hr) / Double(maxHR) {
            case ..<0.50: break
            case 0.50 ..< 0.60: zoneSecs[0] += dt
            case 0.60 ..< 0.70: zoneSecs[1] += dt
            case 0.70 ..< 0.80: zoneSecs[2] += dt
            case 0.80 ..< 0.90: zoneSecs[3] += dt
            default: zoneSecs[4] += dt
            }
        }
    }

    /// One pass over the sample stream for HR zones, METs, steps, moving
    /// time and the α1 mean/min/max, plus the α1 band split.
    ///
    /// Each sample stands for the seconds since the previous one, at least 1
    /// and at most 5, and 1 for the first (`Alpha1ReportCards.sampleSeconds`)
    /// — the rule the α1 bands below and the PDF's zone table use, so a
    /// sample gap (a stall, or the head of a >12 h workout dropped by the
    /// recorder's memory cap) is not credited as time in a zone or as moving
    /// time, and the stored zone seconds agree with the PDF.
    ///
    /// The α1 bands and the first sustained aerobic-threshold crossing come
    /// from `Alpha1ReportCards.alpha1BandTotals`, the calculation the on-screen
    /// α1 card uses: each α1 sample stands for the time since the previous α1
    /// sample capped at 5 s (`sampleSeconds(at:previous:)`), beat-artifact dips
    /// (`ectopicShadows(in:)`) are left out, and a crossing needs the 120 s
    /// warm-up, α1 at or above 0.75 after it, then 180 s of sustained α1 below
    /// 0.75. The mean, min and max also
    /// leave the dips out, so the stored snapshot, the card and the PDF agree.
    private static func scan(samples: [WorkoutSample], userMaxHR: Int) -> SamplePass {
        var pass = SamplePass()
        let shadows = Alpha1ReportCards.ectopicShadows(in: samples)
        var lastOffset: Int?
        let maxHR = max(userMaxHR, 1)
        for s in samples {
            let dt = Alpha1ReportCards.sampleSeconds(at: s.offsetSec, previous: lastOffset)
            lastOffset = s.offsetSec
            accumulate(s, dt: dt, maxHR: maxHR, shadows: shadows, into: &pass)
        }
        pass.bands = Alpha1ReportCards.alpha1BandTotals(samples: samples, shadows: shadows)
        return pass
    }

    private static func accumulate(
        _ s: WorkoutSample,
        dt: Int,
        maxHR: Int,
        shadows: [Alpha1ReportCards.EctopicShadow],
        into pass: inout SamplePass
    ) {
        accumulateAlpha1(s, shadows: shadows, into: &pass)
        // HR zone buckets (50-60 / 60-70 / 70-80 / 80-90 / 90+)
        if let hr = s.heartRate {
            pass.addZoneTime(dt, heartRate: hr, maxHR: maxHR)
        }
        if let c = s.cadenceStepsPerMin, c > 0 {
            pass.stepCount += c * Double(dt) / 60.0
        }
        if isMoving(s) { pass.movingSec += dt }
    }

    /// α1 mean, min and max over the samples outside beat-artifact dips.
    private static func accumulateAlpha1(
        _ s: WorkoutSample,
        shadows: [Alpha1ReportCards.EctopicShadow],
        into pass: inout SamplePass
    ) {
        guard let a = s.alpha1,
              !shadows.contains(where: { $0.contains(offsetSec: s.offsetSec) })
        else { return }
        pass.alphaSum += a
        pass.alphaCount += 1
        if a < pass.alphaMin { pass.alphaMin = a }
        if a > pass.alphaMax { pass.alphaMax = a }
    }

    /// "Moving" is the OR of three movement signals: GPS pace, step cadence
    /// at or above 50 spm, or power. `paceSecPerKm` alone is not enough: it is
    /// gated on a 2.5-m-per-1-s GPS distance delta upstream, so a slow walk
    /// returns mostly nil pace; cadence catches it. Heart rate, α1 and METs are
    /// not movement — they keep reading while the user stands still — so they
    /// don't count. 50 spm is the floor below which the user was stationary
    /// (a shuffle).
    private static func isMoving(_ s: WorkoutSample) -> Bool {
        (s.paceSecPerKm ?? 0) > 0
            || (s.cadenceStepsPerMin ?? 0) >= 50
            || (s.powerWatts ?? 0) > 0
    }

    static func build(_ inputs: Inputs) -> WorkoutAnalysisSnapshot {
        snapshot(inputs, derived: derive(inputs))
    }

    /// Everything one pass over the samples produces, before it is shaped into
    /// the snapshot the UI reads.
    ///
    /// A parameter object for `snapshot` rather than eleven arguments under a
    /// `function_parameter_count` waiver. `snapshot` is `private
    /// static` with one caller, so this is not a public-signature change — and
    /// every one of these fields is already a local in `build`, computed
    /// together and used together.
    private struct Derived {
        let pass: SamplePass
        let below: Int
        let btwn: Int
        let above: Int
        let zoneSecs: [Int]
        let zoneTotal: Int
        let dominantZone: (Int?, Int?)
        let splits: ((Split, Double)?, (Split, Double)?)
        let energy: EnergyEconomy
        let narratives: (hero: String, howYouDid: String)
    }

    private static func derive(_ inputs: Inputs) -> Derived {
        let pass = scan(samples: inputs.samples, userMaxHR: inputs.userMaxHR)
        let below = pass.bands.belowAT1
        let btwn = pass.bands.between
        let above = pass.bands.aboveAT2
        let zoneSecs = pass.zoneSecs
        let zoneTotal = zoneSecs.reduce(0, +)
        return Derived(
            pass: pass, below: below, btwn: btwn, above: above,
            zoneSecs: zoneSecs, zoneTotal: zoneTotal,
            dominantZone: dominantZone(zoneSecs: zoneSecs, zoneTotal: zoneTotal),
            splits: fastestAndSlowestSplits(inputs.splits),
            energy: energyAndEconomy(inputs, pass: pass),
            narratives: buildNarratives(
                inputs, below: below, btwn: btwn, above: above,
                alphaTotal: below + btwn + above, pass: pass
            )
        )
    }

    private static func snapshot(_: Inputs, derived: Derived) -> WorkoutAnalysisSnapshot {
        let (pass, energy, narratives) = (derived.pass, derived.energy, derived.narratives)
        let (below, btwn, above) = (derived.below, derived.btwn, derived.above)
        let (fastest, slowest) = derived.splits
        let alphaTotal = below + btwn + above
        return WorkoutAnalysisSnapshot(
            alpha1Mean: pass.alphaCount > 0 ? pass.alphaSum / Double(pass.alphaCount) : nil,
            alpha1Max: pass.alphaCount > 0 ? pass.alphaMax : nil, alpha1Min: pass.alphaCount > 0 ? pass.alphaMin : nil,
            secondsBelowAT1: alphaSeconds(below, total: alphaTotal), secondsBetweenAT1AT2: alphaSeconds(btwn, total: alphaTotal),
            secondsAboveAT2: alphaSeconds(above, total: alphaTotal),
            firstAT1CrossingOffsetSec: pass.bands.firstCrossing?.0,
            firstAT1CrossingHR: pass.bands.firstCrossing?.1,
            dominantAlpha1BandRaw: dominantAlpha1Band(below: below, btwn: btwn, above: above), hrZoneSeconds: derived.zoneTotal > 0 ? derived.zoneSecs : nil,
            dominantHRZone: derived.dominantZone.0, dominantHRZonePercent: derived.dominantZone.1,
            fastestSplitIndex: fastest?.0.index, fastestSplitPaceSecPerKm: fastest?.1, slowestSplitIndex: slowest?.0.index, slowestSplitPaceSecPerKm: slowest?.1,
            movingTimeSec: pass.movingSec, movingTimePercent: energy.movingPercent, vamMetersPerHour: energy.vam,
            calorieRatePerHour: energy.caloriePerHour, estimatedTotalCalories: energy.totalCalories, strideLengthMeters: energy.strideLen,
            powerHRRatio: nil, // wired at caller when avgPower is available
            gradeAdjustedPaceSecPerKm: energy.gapSecPerKm, relativeEffortLabel: nil,
            howYouDidNarrative: narratives.howYouDid, heroNarrative: narratives.hero
        )
    }

    /// Alpha-1 seconds are reported only when the workout produced any — a
    /// workout with no α1 stream must read "not measured", never "0 s below".
    private static func alphaSeconds(_ value: Int, total: Int) -> Int? {
        total > 0 ? value : nil
    }

    /// The two plain-English readouts the summary card and the hero line show.
    private static func buildNarratives(
        _ inputs: Inputs,
        below: Int, btwn: Int, above: Int,
        alphaTotal: Int,
        pass: SamplePass
    ) -> (hero: String, howYouDid: String) {
        let heroNarrative = buildHeroNarrative(
            durationMin: Int(inputs.durationSec / 60),
            below: below, btwn: btwn, above: above,
            firstCrossOffset: pass.bands.firstCrossing?.0, firstCrossHR: pass.bands.firstCrossing?.1
        )
        let howYouDid = buildHowYouDidNarrative(
            bands: Alpha1BandMinutes(
                total: Int(inputs.durationSec / 60),
                below: below, between: btwn, above: above, alphaTotal: alphaTotal
            ),
            decouplingPercent: WorkoutAnalyzer.decouplingMeasuresDrift(inputs.samples) ? inputs.decouplingPercent : nil,
            load: inputs.load,
            elevationGain: inputs.elevationGainMeters
        )
        return (heroNarrative, howYouDid)
    }

    /// The zone figures the snapshot stores for `samples` binned at
    /// `userMaxHR`, by the same pass as `build`: what a provider not given
    /// Apple Health is told in place of the stored ones
    /// (`HealthDataShaping.withProfileFigures`).
    static func heartRateZones(samples: [WorkoutSample], userMaxHR: Int) -> WorkoutAnalysisSnapshot.HeartRateZones {
        let zoneSecs = scan(samples: samples, userMaxHR: userMaxHR).zoneSecs
        let zoneTotal = zoneSecs.reduce(0, +)
        let dominant = dominantZone(zoneSecs: zoneSecs, zoneTotal: zoneTotal)
        return .init(seconds: zoneTotal > 0 ? zoneSecs : nil, dominantZone: dominant.0, dominantPercent: dominant.1)
    }

    /// The zone that took the most time, and its share, as (1-based index, %).
    private static func dominantZone(zoneSecs: [Int], zoneTotal: Int) -> (Int?, Int?) {
        guard zoneTotal > 0,
              let (maxIdx, _) = zoneSecs.enumerated().max(by: { $0.element < $1.element })
        else { return (nil, nil) }
        return (maxIdx + 1, Int((Double(zoneSecs[maxIdx]) / Double(zoneTotal) * 100).rounded()))
    }

    /// Splits that recorded a pace, ranked. Splits without one can't be
    /// compared and are excluded rather than treated as infinitely slow.
    private static func fastestAndSlowestSplits(_ splits: [Split]) -> ((Split, Double)?, (Split, Double)?) {
        let paced = splits.compactMap { s -> (Split, Double)? in
            guard let p = s.averagePaceSecPerKm, p > 0 else { return nil }
            return (s, p)
        }
        return (paced.min(by: { $0.1 < $1.1 }), paced.max(by: { $0.1 < $1.1 }))
    }

    // MARK: - Private helpers

    /// Calorie, movement, climb-rate and economy derivations. These six all
    /// read from the same duration and the same pass totals, so they belong
    /// together and nothing else needs them.
    private struct EnergyEconomy {
        let caloriePerHour: Double?
        let totalCalories: Double?
        let movingPercent: Int?
        let vam: Double?
        let strideLen: Double?
        let gapSecPerKm: Double?
    }

    private static func energyAndEconomy(_ inputs: Inputs, pass: SamplePass) -> EnergyEconomy {
        let durationHours = inputs.durationSec / 3_600.0
        let totalCalories = inputs.activeKilocalories
            ?? WorkoutEnergy.activeKilocalories(samples: inputs.samples, bodyWeightKg: inputs.bodyWeightKg)
        return EnergyEconomy(
            caloriePerHour: durationHours > 0 ? totalCalories.map { $0 / durationHours } : nil,
            totalCalories: totalCalories,
            movingPercent: movingPercent(inputs, pass: pass),
            vam: vam(inputs, durationHours: durationHours),
            strideLen: strideLength(
                distanceMeters: inputs.distanceMeters, durationSec: inputs.durationSec, stepCount: pass.stepCount
            ),
            gapSecPerKm: WorkoutLiveTrends.sessionGradeAdjustedPaceSecPerKm(samples: inputs.samples)
                ?? gradeAdjustedPace(
                    durationSec: inputs.durationSec, distanceMeters: inputs.distanceMeters,
                    elevGain: inputs.elevationGainMeters, elevLoss: inputs.elevationLossMeters
                )
        )
    }

    /// `movingSec` accumulates seconds (via `dt`), not sample count, so it is
    /// normalized against duration. Clamped to 100 % so a noisy sample-gap
    /// doesn't produce more.
    private static func movingPercent(_ inputs: Inputs, pass: SamplePass) -> Int? {
        guard inputs.durationSec > 10 else { return nil }
        let pct = Double(pass.movingSec) / inputs.durationSec * 100.0
        return Int(min(100, max(0, pct)).rounded())
    }

    /// Vertical ascent metres per hour. Needs a real climb over a real
    /// duration, otherwise the rate is meaningless.
    private static func vam(_ inputs: Inputs, durationHours: Double) -> Double? {
        guard let gain = inputs.elevationGainMeters, gain > 10, inputs.durationSec > 60 else { return nil }
        return gain / max(0.001, durationHours)
    }

    /// The band with the most α1 time, a tie going to the easier one. Stored
    /// as a fact about the session; what the session is called is
    /// `SessionEffort`'s to say.
    private static func dominantAlpha1Band(below: Int, btwn: Int, above: Int) -> String? {
        let most = max(below, btwn, above)
        guard most > 0 else { return nil }
        if below == most { return LiveDFAAnalyzer.Band.belowAeT.rawValue }
        return (btwn == most ? LiveDFAAnalyzer.Band.nearAeT : .aboveVT2).rawValue
    }

    /// Metres per stride (two steps). The steps are counted sample by sample
    /// (`SamplePass.stepCount`), so time spent standing — no cadence — adds
    /// none; an average cadence times the whole duration would count it as
    /// stepping and shorten the stride by the stationary fraction.
    private static func strideLength(
        distanceMeters: Double?,
        durationSec: TimeInterval,
        stepCount: Double
    ) -> Double? {
        guard let dist = distanceMeters, dist > 100,
              durationSec > 60, stepCount > 0 else { return nil }
        return dist / (stepCount / 2.0)
    }

    private static func gradeAdjustedPace(
        durationSec: TimeInterval,
        distanceMeters: Double?,
        elevGain: Double?,
        elevLoss: Double?
    ) -> Double? {
        guard durationSec > 300, let dist = distanceMeters, dist > 500 else { return nil }
        let avgPace = durationSec / (dist / 1_000)
        let netGainRatio = ((elevGain ?? 0) - (elevLoss ?? 0)) / dist
        // Fallback when the samples carry no completed kilometre: the same
        // Minetti et al. (2002) cost curve the live pace uses, applied to the
        // workout's net grade.
        return WorkoutLiveTrends.gradeAdjustedPaceSecPerKm(pace: avgPace, gradePercent: netGainRatio * 100.0)
    }

    /// The narratives are written once, when the snapshot is built, in the
    /// app language and the user's units at that moment. Very hard time is
    /// described by its α1 range (< 0.50), not as "above LT2": that second
    /// threshold pairing is weaker evidence than the 0.75 one.
    private static func buildHeroNarrative(
        durationMin: Int,
        below: Int, btwn: Int, above: Int,
        firstCrossOffset: Int?, firstCrossHR: Int?
    ) -> String {
        guard durationMin > 0 else { return "" }
        let total = LocalizedDuration.minutes(durationMin)
        guard below + btwn + above > 0 else {
            return String(localized: "\(total) of movement. α1 not captured — strap data unavailable.", bundle: LanguageManager.appBundle)
        }
        if btwn == 0, above == 0 {
            guard coversSession(alphaSeconds: below, sessionMinutes: durationMin) else {
                let measured = bandMinutes(below)
                return String(localized: "\(total) of aerobic-base work — α1 stayed above threshold for all \(measured) it was measured. Ideal Zone 2 session.", bundle: LanguageManager.appBundle)
            }
            return String(localized: "\(total) of aerobic-base work — α1 stayed above threshold the whole time. Ideal Zone 2 session.", bundle: LanguageManager.appBundle)
        }
        if below == 0, btwn == 0 {
            return String(localized: "\(total) at very hard intensity (α1 under 0.50) — a short, intense effort profile.", bundle: LanguageManager.appBundle)
        }
        if let c = firstCrossOffset {
            return crossingNarrative(at: c, hr: firstCrossHR, below: below, btwn: btwn, above: above)
        }
        let (easy, threshold, hard) = (bandMinutes(below), bandMinutes(btwn), bandMinutes(above))
        return String(localized: "\(total) · Easy \(easy) · Threshold \(threshold) · Hard \(hard)", bundle: LanguageManager.appBundle)
    }

    /// The hero line when the session crossed the aerobic threshold.
    private static func crossingNarrative(at offset: Int, hr: Int?, below: Int, btwn: Int, above: Int) -> String {
        let time = String(format: "%d:%02d", offset / 60, offset % 60)
        if above > 0 {
            let hard = bandMinutes(above)
            guard let hr else {
                return String(localized: "Crossed the aerobic threshold at \(time). \(hard) very hard (α1 under 0.50).", bundle: LanguageManager.appBundle)
            }
            return String(localized: "Crossed the aerobic threshold at \(time) (\(hr) bpm). \(hard) very hard (α1 under 0.50).", bundle: LanguageManager.appBundle)
        }
        let (threshold, easy) = (bandMinutes(btwn), bandMinutes(below))
        guard let hr else {
            return String(localized: "Crossed the aerobic threshold at \(time). \(threshold) at threshold, \(easy) easy.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Crossed the aerobic threshold at \(time) (\(hr) bpm). \(threshold) at threshold, \(easy) easy.", bundle: LanguageManager.appBundle)
    }

    /// Whether α1 was measured for at least 90% of the session. The warm-up
    /// never has α1 and strap dropouts leave gaps, so "the whole time" is only
    /// said when the readings actually span the session.
    private static func coversSession(alphaSeconds: Int, sessionMinutes: Int) -> Bool {
        Double(alphaSeconds) >= 0.9 * Double(sessionMinutes * 60)
    }

    /// Seconds in a band, as localized whole minutes ("12 min"); under a
    /// minute reads as one.
    private static func bandMinutes(_ seconds: Int) -> String {
        LocalizedDuration.minutes(seconds > 0 ? max(1, seconds / 60) : 0)
    }

    /// Minutes spent in each α1 band. `total` is the whole session; `alphaTotal`
    /// is how much of it produced an α1 reading at all.
    struct Alpha1BandMinutes {
        let total: Int
        let below: Int
        let between: Int
        let above: Int
        let alphaTotal: Int
    }

    /// The "how you did" text for a saved workout, from its stored band times,
    /// so it names the session as the chip does (`WorkoutAnalysisSnapshot.effort`)
    /// whichever build saved it. Its stored text stands when it has no α1.
    static func howYouDid(_ session: HRVSession, snapshot: WorkoutAnalysisSnapshot, load: Double?) -> String {
        guard let below = snapshot.secondsBelowAT1, let between = snapshot.secondsBetweenAT1AT2, let above = snapshot.secondsAboveAT2,
              let duration = session.activeWorkoutSeconds
        else { return snapshot.howYouDidNarrative ?? "" }
        return buildHowYouDidNarrative(
            bands: Alpha1BandMinutes(total: Int(duration / 60), below: below, between: between, above: above, alphaTotal: below + between + above),
            decouplingPercent: session.workoutMetadata?.driftDecouplingPercent, load: load,
            elevationGain: session.workoutMetadata?.elevationGainMeters
        )
    }

    private static func buildHowYouDidNarrative(
        bands: Alpha1BandMinutes,
        decouplingPercent: Double?,
        load: Double?,
        elevationGain: Double?
    ) -> String {
        var parts: [String] = []
        if bands.alphaTotal > 0 {
            parts.append(intensitySentence(
                totalMin: bands.total, below: bands.below, btwn: bands.between, above: bands.above
            ))
        }
        // `decouplingPercent` is already nil below the decoupling minimums
        // (`WorkoutAnalyzer.isLongEnoughForDecoupling`), which read moving time.
        if let decoupling = decouplingPercent {
            parts.append(decouplingSentence(decoupling))
        }
        if let load { parts.append(loadSentence(load)) }
        if let gain = elevationGain, gain >= 30 {
            let climbed = UnitsPreferenceStore.current.formatElevation(meters: gain)
            parts.append(String(localized: "Climbed \(climbed).", bundle: LanguageManager.appBundle))
        }
        return parts.joined(separator: " ")
    }

    /// The app calls this number "load" everywhere else, so the sentence does
    /// too. Graded by the daily-load bands (`TrainingLoadBands`); the hard
    /// and very hard bands both read as heavy. The grade names the load, not
    /// the session: how hard the session was is the α1 band's to say, and a
    /// long easy session carries a moderate load.
    static func loadSentence(_ value: Double) -> String {
        let load = Int(value.rounded())
        if value >= TrainingLoadBands.hardFrom { return String(localized: "Training load \(load) — heavy.", bundle: LanguageManager.appBundle) }
        if value >= TrainingLoadBands.moderateFrom { return String(localized: "Training load \(load) — moderate.", bundle: LanguageManager.appBundle) }
        return String(localized: "Training load \(load) — light.", bundle: LanguageManager.appBundle)
    }

    /// How the session's time split across the two thresholds, led by the
    /// effort the summary's chip shows (`SessionEffort`).
    private static func intensitySentence(totalMin: Int, below: Int, btwn: Int, above: Int) -> String {
        if btwn == 0, above == 0 {
            guard coversSession(alphaSeconds: below, sessionMinutes: totalMin) else {
                let measured = bandMinutes(below)
                return String(localized: "Solid aerobic-base effort — α1 stayed above threshold for all \(measured) it was measured.", bundle: LanguageManager.appBundle)
            }
            let total = LocalizedDuration.minutes(totalMin)
            return String(localized: "Solid aerobic-base effort — α1 stayed above threshold for the full \(total).", bundle: LanguageManager.appBundle)
        }
        if below == 0, btwn == 0 {
            let hard = bandMinutes(above)
            return String(localized: "Hard session — very hard intensity the whole time (\(hard) at α1 under 0.50).", bundle: LanguageManager.appBundle)
        }
        return mixedIntensitySentence(below: below, btwn: btwn, above: above)
    }

    /// A session with time in more than one band. "Mostly" is said only of an
    /// easy one, which always has most of its time under the first threshold.
    private static func mixedIntensitySentence(below: Int, btwn: Int, above: Int) -> String {
        let (easy, threshold, hard) = (bandMinutes(below), bandMinutes(btwn), bandMinutes(above))
        switch SessionEffort(.init(easy: below, threshold: btwn, veryHard: above)) {
        case .hard?:
            return String(localized: "Very hard session — \(hard) very hard (α1 under 0.50), \(threshold) at threshold, \(easy) easy.", bundle: LanguageManager.appBundle)
        case .threshold?:
            guard above > 0 else {
                return String(localized: "Threshold workout — \(threshold) between the two thresholds, the remaining \(easy) easy.", bundle: LanguageManager.appBundle)
            }
            return String(localized: "Threshold workout — \(threshold) at threshold, \(easy) easy, \(hard) very hard (α1 under 0.50).", bundle: LanguageManager.appBundle)
        case .easy?, nil:
            guard above > 0 else {
                return String(localized: "Mostly easy — \(easy) easy, \(threshold) at threshold.", bundle: LanguageManager.appBundle)
            }
            return String(localized: "Mostly easy — \(easy) easy, \(threshold) at threshold, \(hard) very hard (α1 under 0.50).", bundle: LanguageManager.appBundle)
        }
    }

    private static func decouplingSentence(_ decoupling: Double) -> String {
        let value = (decoupling / 100).formatted(
            .percent.precision(.fractionLength(1)).sign(strategy: .always()).locale(LanguageManager.appLocale)
        )
        if decoupling < 5 {
            return String(localized: "Pa:Hr decoupling stayed at \(value) — strong aerobic efficiency.", bundle: LanguageManager.appBundle)
        } else if decoupling < 8 {
            return String(localized: "Pa:Hr decoupling \(value) — mild drift; worth watching for hydration and fuel.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Pa:Hr decoupling \(value) — notable efficiency loss.", bundle: LanguageManager.appBundle)
    }
}

/// The load bands on the TSS scale (100 = one hour at threshold) that
/// docs/TRAINING_LOAD.md documents: under 50 light, 50 to 150 moderate, 150
/// to 300 hard, 300 and over very hard. The workout summary's load sentence
/// and the Deep Dive report's "Yesterday's load" row both grade by them.
enum TrainingLoadBands {
    static let moderateFrom: Double = 50
    static let hardFrom: Double = 150
    static let veryHardFrom: Double = 300

    /// A load's band. A load word, never an intensity word: a long easy run
    /// carries a moderate load. The raw value is the English name Flo's
    /// facts use.
    enum Level: String, Sendable {
        case light, moderate, heavy
        case veryHeavy = "very heavy"
    }

    static func level(of load: Double) -> Level {
        if load < moderateFrom { return .light }
        if load < hardFrom { return .moderate }
        if load < veryHardFrom { return .heavy }
        return .veryHeavy
    }
}

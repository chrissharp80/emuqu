import Foundation

/// Stateless helpers that derive mid-workout trend metrics from the
/// in-memory `WorkoutSample` buffer: reverse-split delta, HR drift,
/// aerobic decoupling, cadence drift, grade-adjusted pace.
///
/// Kept off `WorkoutRecorder` so the recorder file (already large)
/// stays focused on lifecycle and hardware coordination. All functions
/// return nil when the buffer is too small for the metric to be
/// meaningful — the AI context surfaces nil and the voice coach skips
/// the trend line rather than speaking a confident wrong number.
enum WorkoutLiveTrends {
    /// Minimum active seconds before the reverse split starts emitting.
    /// Below this the "first half" is too short to be a baseline.
    /// Decoupling uses the finished workout's own minimum instead
    /// (`WorkoutAnalyzer.decouplingMinimumMovingSeconds`), so the live
    /// estimate and the saved figure appear from the same point.
    static let halfMetricsMinSeconds: Int = 600 // 10 minutes

    /// Minimum elapsed seconds before HR drift / cadence drift become
    /// meaningful. Lower than the half metrics because a quartile is
    /// shorter and HR settles in 5-7 min.
    static let driftMetricsMinSeconds: Int = 420 // 7 minutes

    /// Average pace from the second half of the captured samples
    /// minus the average pace from the first half, in sec/km.
    /// Negative result = running FASTER in the second half (a true
    /// "negative split"). Positive = slowing down.
    static func reverseSplitDeltaSecPerKm(samples: [WorkoutSample]) -> Double? {
        guard let last = samples.last, last.offsetSec >= halfMetricsMinSeconds else { return nil }
        let mid = last.offsetSec / 2
        let firstPaces = samples.filter { $0.offsetSec < mid }.compactMap { $0.paceSecPerKm }
        let secondPaces = samples.filter { $0.offsetSec >= mid }.compactMap { $0.paceSecPerKm }
        guard firstPaces.count >= 30, secondPaces.count >= 30 else { return nil }
        let firstAvg = firstPaces.reduce(0, +) / Double(firstPaces.count)
        let secondAvg = secondPaces.reduce(0, +) / Double(secondPaces.count)
        return secondAvg - firstAvg
    }

    /// HR drift: average HR in the most recent quarter compared to the
    /// average HR in the first quarter, expressed as a percentage of
    /// the first-quarter baseline. Positive = drift up (fatigue),
    /// negative = recovery / cooler effort.
    ///
    /// Pace-matching is intentionally simple here: we don't try to
    /// match same-pace samples. The AI gets enough context (current
    /// pace + first-quarter pace) to caveat the drift number itself
    /// when pace has changed. Trying to pace-match in a 10 µs hot
    /// loop produces noisy results in real-world sample buffers.
    static func hrDriftPercent(samples: [WorkoutSample]) -> Double? {
        guard let last = samples.last, last.offsetSec >= driftMetricsMinSeconds else { return nil }
        let q = last.offsetSec / 4
        guard q > 0 else { return nil }
        let firstQuartileHRs = samples.filter { $0.offsetSec < q }.compactMap { $0.heartRate }
        let lastQuartileHRs = samples.filter { $0.offsetSec >= 3 * q }.compactMap { $0.heartRate }
        guard firstQuartileHRs.count >= 30, lastQuartileHRs.count >= 30 else { return nil }
        let firstAvg = Double(firstQuartileHRs.reduce(0, +)) / Double(firstQuartileHRs.count)
        let lastAvg = Double(lastQuartileHRs.reduce(0, +)) / Double(lastQuartileHRs.count)
        guard firstAvg > 0 else { return nil }
        return ((lastAvg - firstAvg) / firstAvg) * 100.0
    }

    /// Aerobic decoupling: percentage change in pace/HR efficiency
    /// from the first half to the second half. Uses speed (1/pace)
    /// over HR so a higher second-half ratio means MORE efficient
    /// (lower HR for same speed). The reported number is the
    /// percentage drop; positive = decoupling has occurred.
    ///
    /// This is the LIVE estimate, from the per-second samples (mean sample
    /// speed and HR over the two halves of active time). The finished
    /// workout's figure is `WorkoutAnalyzer.computeDecoupling`, from the GPS
    /// track's moving distance/time and RR-derived HR, so the two can differ
    /// for the same run.
    static func aerobicDecouplingPercent(samples: [WorkoutSample]) -> Double? {
        guard let last = samples.last, last.offsetSec >= WorkoutAnalyzer.decouplingMinimumMovingSeconds else { return nil }
        let mid = last.offsetSec / 2

        func efficiency(in slice: [WorkoutSample]) -> Double? {
            let valid = slice.filter { ($0.heartRate ?? 0) > 0 && ($0.paceSecPerKm ?? 0) > 0 }
            guard valid.count >= 30 else { return nil }
            // pace sec/km → m/sec speed: 1000 / pace.
            let speeds = valid.map { 1_000.0 / ($0.paceSecPerKm ?? 1) }
            let hrs = valid.compactMap { $0.heartRate.map(Double.init) }
            let avgSpeed = speeds.reduce(0, +) / Double(speeds.count)
            let avgHR = hrs.reduce(0, +) / Double(hrs.count)
            guard avgHR > 0 else { return nil }
            return avgSpeed / avgHR
        }

        guard let firstEff = efficiency(in: samples.filter { $0.offsetSec < mid }),
              let secondEff = efficiency(in: samples.filter { $0.offsetSec >= mid }),
              firstEff > 0
        else { return nil }
        return ((firstEff - secondEff) / firstEff) * 100.0
    }

    /// bpm slope over the last ~90 seconds.
    /// Compares the most-recent 30-second HR average against the
    /// average from 60-90 seconds ago. Positive = HR currently rising;
    /// negative = HR currently falling. Used by `hr.driftHigh` to
    /// suppress alerts whose long-window drift is positive but whose
    /// instantaneous direction has reversed (e.g. user finished a
    /// climb, is now descending and HR is recovering — long-window
    /// drift still says "+6%" but the live signal says "falling").
    /// Returns nil before 90 seconds of samples or when fewer than 10
    /// HR readings land in either window.
    static func recentHRSlopeBpm(samples: [WorkoutSample]) -> Double? {
        guard let last = samples.last, last.offsetSec >= 90 else { return nil }
        let recentStart = last.offsetSec - 30
        let priorEnd = last.offsetSec - 60
        let priorStart = last.offsetSec - 90
        let recent = samples
            .filter { $0.offsetSec > recentStart }
            .compactMap { $0.heartRate.map(Double.init) }
        let prior = samples
            .filter { $0.offsetSec > priorStart && $0.offsetSec <= priorEnd }
            .compactMap { $0.heartRate.map(Double.init) }
        guard recent.count >= 10, prior.count >= 10 else { return nil }
        let recentAvg = recent.reduce(0, +) / Double(recent.count)
        let priorAvg = prior.reduce(0, +) / Double(prior.count)
        return recentAvg - priorAvg
    }

    /// Cadence drift in steps-per-minute: current quarter average
    /// minus first-quarter average. Negative = stride breaking down.
    static func cadenceDriftSpm(samples: [WorkoutSample]) -> Double? {
        guard let last = samples.last, last.offsetSec >= driftMetricsMinSeconds else { return nil }
        let q = last.offsetSec / 4
        guard q > 0 else { return nil }
        let firstCadences = samples.filter { $0.offsetSec < q }.compactMap { $0.cadenceStepsPerMin }
        let lastCadences = samples.filter { $0.offsetSec >= 3 * q }.compactMap { $0.cadenceStepsPerMin }
        guard firstCadences.count >= 30, lastCadences.count >= 30 else { return nil }
        let firstAvg = firstCadences.reduce(0, +) / Double(firstCadences.count)
        let lastAvg = lastCadences.reduce(0, +) / Double(lastCadences.count)
        return lastAvg - firstAvg
    }

    /// Grade-adjusted pace: the flat-ground pace that costs the same energy
    /// as `pace` on `gradePercent`. Returns `pace` unchanged without a grade.
    ///
    /// Uses Minetti et al. (2002)'s cost of running per metre, a quintic in
    /// the grade fraction i: C(i) = 155.4i⁵ − 30.4i⁴ − 43.3i³ + 46.3i² +
    /// 19.5i + 3.6 J/kg/m, divided by the flat cost (3.6) to give a cost
    /// multiplier. A 5 % uphill costs ~30 % more than the flat and a 5 %
    /// downhill ~24 % less; the saving peaks near −20 % (about half the flat
    /// cost) and shrinks on steeper descents, where braking costs energy;
    /// past about −40 % a descent costs more than the flat. The grade is
    /// clipped to ±45 %, the range Minetti measured and fitted the curve on.
    static func gradeAdjustedPaceSecPerKm(pace: Double?, gradePercent: Double?) -> Double? {
        guard let pace, pace > 0 else { return nil }
        guard let g = gradePercent else { return pace }
        let i = max(-45.0, min(45.0, g)) / 100.0
        let cost = 155.4 * pow(i, 5) - 30.4 * pow(i, 4) - 43.3 * pow(i, 3)
            + 46.3 * pow(i, 2) + 19.5 * i + 3.6
        let multiplier = cost / 3.6
        guard multiplier > 0 else { return pace }
        // A costlier grade means the same effort covers ground faster on
        // the flat, so the flat-equivalent pace (sec/km) is shorter.
        return pace / multiplier
    }

    /// Recent 1 km splits with EACH split's pace grade-adjusted using
    /// the average altitude delta over that split. Index 0 = most
    /// recent. Up to last 3 completed splits returned.
    ///
    /// The voice coach already gets `recentSplitPaces` (raw) — this is
    /// the elevation-aware companion so the AI can answer "your last
    /// split was actually 5:10/km flat-equivalent even though the
    /// watch said 4:30 — that downhill was free speed."
    static func recentSplitGradeAdjustedPaces(samples: [WorkoutSample]) -> [Double] {
        recentGradeAdjustedPaces(of: kilometreSplits(samples))
    }

    /// The last up-to-3 of `splits`, most recent first, each grade-adjusted.
    fileprivate static func recentGradeAdjustedPaces(of splits: [Split]) -> [Double] {
        splits.suffix(3).reversed().compactMap { entry in
            gradeAdjustedPaceSecPerKm(pace: entry.rawPace, gradePercent: entry.gradePercent)
        }
    }

    /// One completed kilometre: its raw pace, its grade, its length in km.
    fileprivate typealias Split = (rawPace: Double, gradePercent: Double?, km: Double)

    /// Completed 1 km chunks, each with its raw pace and the average grade
    /// across it (rise over run between the chunk's endpoints). A sample
    /// without an altitude carries the last known altitude forward; the grade
    /// is nil when no altitude is known at either endpoint, so that split is
    /// reported at its raw pace instead of a fabricated grade. When the
    /// chunk's start had no altitude yet, the climb is measured from the first
    /// sample that has one and divided by the distance from THAT sample
    /// (`altDist`), not by the whole chunk, so the grade is not understated.
    /// The fold, one sample at a time, is `SplitFold`.
    private static func kilometreSplits(_ samples: [WorkoutSample]) -> [Split] {
        var fold = SplitFold()
        for s in samples { fold.add(s) }
        return fold.splits
    }

    /// `kilometreSplits`, taking the samples one at a time in order.
    fileprivate struct SplitFold {
        private(set) var splits: [Split] = []
        private var start = (dist: 0.0, sec: 0, alt: Double?.none, altDist: 0.0)
        private var lastAlt: Double?

        mutating func add(_ s: WorkoutSample) {
            guard let d = s.distanceMeters else { return }
            lastAlt = s.altitudeMeters ?? lastAlt
            if start.alt == nil, lastAlt != nil {
                start.alt = lastAlt
                start.altDist = d
            }
            let run = d - start.dist
            guard run >= 1_000 else { return }
            let rawPace = Double(s.offsetSec - start.sec) / (run / 1_000)
            let grade = WorkoutLiveTrends.splitGrade(from: start.alt, to: lastAlt, run: d - start.altDist)
            splits.append((rawPace, grade, run / 1_000))
            start = (d, s.offsetSec, lastAlt, d)
        }
    }

    /// Whole-session grade-adjusted pace (sec/km): each completed kilometre
    /// adjusted for its own grade, weighted by its length. A loop or an
    /// out-and-back has a net grade of ~0, so adjusting the session's average
    /// pace by net grade returned the raw pace whatever the hills; per
    /// kilometre, the climbs and descents each count. Nil without a
    /// completed kilometre.
    static func sessionGradeAdjustedPaceSecPerKm(samples: [WorkoutSample]) -> Double? {
        let adjusted = kilometreSplits(samples).compactMap { split -> (pace: Double, km: Double)? in
            gradeAdjustedPaceSecPerKm(pace: split.rawPace, gradePercent: split.gradePercent).map { ($0, split.km) }
        }
        let km = adjusted.reduce(0.0) { $0 + $1.km }
        guard km > 0 else { return nil }
        return adjusted.reduce(0.0) { $0 + $1.pace * $1.km } / km
    }

    /// Rise over run in percent, or nil when either altitude is unknown.
    fileprivate static func splitGrade(from startAlt: Double?, to endAlt: Double?, run: Double) -> Double? {
        guard let startAlt, let endAlt, run > 0 else { return nil }
        return (endAlt - startAlt) / run * 100.0
    }

    /// Heuristic time-to-fade estimate in minutes. Given the rolling
    /// HR drift % and α1 trajectory, project how long the user can
    /// hold the current effort before HR drift hits 10 % (the
    /// generally-cited threshold past which fatigue compounds rapidly).
    ///
    /// Method: linear extrapolation of HR drift over the last quarter
    /// of the workout. If drift is negative or flat, returns nil
    /// (sustainable indefinitely at this effort). Fundamentally a
    /// rough estimate — physiology is non-linear and the real answer
    /// depends on fueling, terrain, heat. Surfaced as "rough" via the
    /// description in the AI tool catalog.
    static func projectedMinutesUntilFade(
        samples: [WorkoutSample],
        currentDriftPercent: Double?
    ) -> Double? {
        projectedMinutesUntilFade(lastOffset: samples.last?.offsetSec, currentDriftPercent: currentDriftPercent)
    }

    /// `projectedMinutesUntilFade(samples:currentDriftPercent:)` from the last
    /// sample's offset alone, which is all it reads of the buffer.
    static func projectedMinutesUntilFade(lastOffset: Int?, currentDriftPercent: Double?) -> Double? {
        guard let drift = currentDriftPercent, drift > 1.0 else { return nil }
        guard let lastOffset, lastOffset >= driftMetricsMinSeconds * 2 else { return nil }
        // Drift accumulated from quartile 1 to quartile 4 over
        // (3/4)*elapsed minutes. Extrapolate: minutes to reach 10 %
        // drift = (10 − currentDrift) / driftRate.
        let elapsedMin = Double(lastOffset) / 60.0
        let driftSpanMin = elapsedMin * 0.75
        guard driftSpanMin > 0 else { return nil }
        let driftRatePerMin = drift / driftSpanMin
        guard driftRatePerMin > 0.05 else { return nil } // floor: no real trend
        let remainingDrift = 10.0 - drift
        guard remainingDrift > 0 else { return 0 }
        let projected = remainingDrift / driftRatePerMin
        // Clamp to reasonable range — the linear model breaks down
        // past ~3 hours, and "100 hours until fade" is misleading.
        return max(1.0, min(180.0, projected))
    }
}

// MARK: - Kept as the buffer grows

extension WorkoutLiveTrends {
    /// A sum and a count of one optional value over the samples: entry `i`
    /// covers the first `i`, so any run of positions reads in constant time.
    fileprivate struct RunningSum {
        private var sums: [Double] = [0]
        private var counts: [Int] = [0]

        mutating func add(_ value: Double?) {
            sums.append(sums[sums.count - 1] + (value ?? 0))
            counts.append(counts[counts.count - 1] + (value == nil ? 0 : 1))
        }

        /// The mean of the values at `positions`; nil with fewer than
        /// `minimum` of them, or none.
        func mean(_ positions: Range<Int>, minimum: Int) -> Double? {
            let n = counts[positions.upperBound] - counts[positions.lowerBound]
            guard n >= max(minimum, 1) else { return nil }
            return (sums[positions.upperBound] - sums[positions.lowerBound]) / Double(n)
        }
    }

    /// The live trends of the sample buffer, kept as it grows, so a tick
    /// reads them without scanning the whole buffer (a long ride holds tens of
    /// thousands of samples). `catchUp(to:)` adds the samples appended since the
    /// last call, and starts over when the buffer is not the one it holds
    /// grown (a new workout, a buffer trimmed at its memory cap or replaced).
    ///
    /// Each answer is the stateless function's on the synced buffer
    /// (`WorkoutLiveTrends.hrDriftPercent(samples:)` and the rest). Their
    /// windows are bounds on `offsetSec`, found by binary search, which needs
    /// offsets in order; a buffer whose offsets go back is answered by the
    /// stateless functions themselves.
    struct Tally {
        private(set) var count = 0
        private var first: WorkoutSample?
        private var last: WorkoutSample?
        private var offsets: [Int] = []
        /// The synced buffer, held only when its offsets go back.
        private var unordered: [WorkoutSample]?
        private var pace = RunningSum()
        private var heartRate = RunningSum()
        private var cadence = RunningSum()
        /// Speed (m/s) and heart rate of the samples with both a heart rate
        /// and a pace, as aerobic decoupling counts them.
        private var pairedSpeed = RunningSum()
        private var pairedHeartRate = RunningSum()
        private var splits = SplitFold()
        private var chunks = WorkoutGeometry.ChunkFold()
        private var zones: WorkoutZoneBreakdown.Fold?

        init() {}

        /// Brings the tally up to `buffer`.
        mutating func catchUp(to buffer: [WorkoutSample]) {
            if buffer.count == count, buffer.first == first, buffer.last == last { return }
            if count == 0 || (buffer.count > count && buffer.first == first && buffer[count - 1] == last) {
                for s in buffer[count...] { add(s) }
            } else {
                self = Tally()
                for s in buffer { add(s) }
            }
            if unordered != nil { unordered = buffer }
        }

        private mutating func add(_ s: WorkoutSample) {
            if let last, s.offsetSec < last.offsetSec { unordered = [] }
            if first == nil { first = s }
            last = s
            count += 1
            offsets.append(s.offsetSec)
            pace.add(s.paceSecPerKm)
            heartRate.add(s.heartRate.map(Double.init))
            cadence.add(s.cadenceStepsPerMin)
            let paired = (s.heartRate ?? 0) > 0 && (s.paceSecPerKm ?? 0) > 0
            pairedSpeed.add(paired ? s.paceSecPerKm.map { 1_000.0 / $0 } : nil)
            pairedHeartRate.add(paired ? s.heartRate.map(Double.init) : nil)
            splits.add(s)
            chunks.add(s)
            zones?.add(s)
        }

        /// The position of the first sample at or after `offset`.
        private func position(atOrAfter offset: Int) -> Int {
            var low = 0
            var high = offsets.count
            while low < high {
                let mid = (low + high) / 2
                if offsets[mid] < offset { low = mid + 1 } else { high = mid }
            }
            return low
        }

        /// `WorkoutLiveTrends.reverseSplitDeltaSecPerKm(samples:)`.
        var reverseSplitDeltaSecPerKm: Double? {
            if let unordered { return WorkoutLiveTrends.reverseSplitDeltaSecPerKm(samples: unordered) }
            guard let last, last.offsetSec >= WorkoutLiveTrends.halfMetricsMinSeconds else { return nil }
            let mid = position(atOrAfter: last.offsetSec / 2)
            guard let firstAvg = pace.mean(0 ..< mid, minimum: 30),
                  let secondAvg = pace.mean(mid ..< count, minimum: 30) else { return nil }
            return secondAvg - firstAvg
        }

        /// `WorkoutLiveTrends.hrDriftPercent(samples:)`.
        var hrDriftPercent: Double? {
            if let unordered { return WorkoutLiveTrends.hrDriftPercent(samples: unordered) }
            guard let ends = quartiles(minimumOffset: WorkoutLiveTrends.driftMetricsMinSeconds),
                  let firstAvg = heartRate.mean(ends.first, minimum: 30),
                  let lastAvg = heartRate.mean(ends.last, minimum: 30),
                  firstAvg > 0 else { return nil }
            return ((lastAvg - firstAvg) / firstAvg) * 100.0
        }

        /// `WorkoutLiveTrends.cadenceDriftSpm(samples:)`.
        var cadenceDriftSpm: Double? {
            if let unordered { return WorkoutLiveTrends.cadenceDriftSpm(samples: unordered) }
            guard let ends = quartiles(minimumOffset: WorkoutLiveTrends.driftMetricsMinSeconds),
                  let firstAvg = cadence.mean(ends.first, minimum: 30),
                  let lastAvg = cadence.mean(ends.last, minimum: 30) else { return nil }
            return lastAvg - firstAvg
        }

        /// The first and the last quarter of the active time, as positions;
        /// nil before `minimumOffset` or with no quarter.
        private func quartiles(minimumOffset: Int) -> (first: Range<Int>, last: Range<Int>)? {
            guard let last, last.offsetSec >= minimumOffset else { return nil }
            let q = last.offsetSec / 4
            guard q > 0 else { return nil }
            return (0 ..< position(atOrAfter: q), position(atOrAfter: 3 * q) ..< count)
        }

        /// `WorkoutLiveTrends.aerobicDecouplingPercent(samples:)`.
        var aerobicDecouplingPercent: Double? {
            if let unordered { return WorkoutLiveTrends.aerobicDecouplingPercent(samples: unordered) }
            // The finished workout's minimum, as the stateless estimate reads it.
            let minimum = WorkoutAnalyzer.decouplingMinimumMovingSeconds
            guard let last, last.offsetSec >= minimum else { return nil }
            let mid = position(atOrAfter: last.offsetSec / 2)
            func efficiency(_ positions: Range<Int>) -> Double? {
                guard let speed = pairedSpeed.mean(positions, minimum: 30),
                      let hr = pairedHeartRate.mean(positions, minimum: 30), hr > 0 else { return nil }
                return speed / hr
            }
            guard let firstEff = efficiency(0 ..< mid), let secondEff = efficiency(mid ..< count), firstEff > 0 else { return nil }
            return ((firstEff - secondEff) / firstEff) * 100.0
        }

        /// `WorkoutLiveTrends.recentHRSlopeBpm(samples:)`.
        var recentHRSlopeBpm: Double? {
            if let unordered { return WorkoutLiveTrends.recentHRSlopeBpm(samples: unordered) }
            guard let last, last.offsetSec >= 90 else { return nil }
            let end = last.offsetSec
            // Offsets above `end - 30`, and above `end - 90` up to `end - 60`.
            guard let recentAvg = heartRate.mean(position(atOrAfter: end - 29) ..< count, minimum: 10),
                  let priorAvg = heartRate.mean(position(atOrAfter: end - 89) ..< position(atOrAfter: end - 59), minimum: 10)
            else { return nil }
            return recentAvg - priorAvg
        }

        /// `WorkoutLiveTrends.recentSplitGradeAdjustedPaces(samples:)`. The
        /// split fold reads the samples in buffer order, as that does.
        var recentSplitGradeAdjustedPaces: [Double] {
            WorkoutLiveTrends.recentGradeAdjustedPaces(of: splits.splits)
        }

        /// `WorkoutGeometry.kilometreChunks`, in buffer order.
        var kilometreChunks: [WorkoutGeometry.SplitChunk] {
            chunks.chunks
        }

        /// `WorkoutLiveTrends.projectedMinutesUntilFade(samples:currentDriftPercent:)`
        /// with this buffer's HR drift.
        var projectedMinutesUntilFade: Double? {
            WorkoutLiveTrends.projectedMinutesUntilFade(lastOffset: last?.offsetSec, currentDriftPercent: hrDriftPercent)
        }

        /// The mean heart rate of every sample that has one.
        var sessionAverageHR: Double? {
            heartRate.mean(0 ..< count, minimum: 1)
        }

        /// `WorkoutZoneBreakdown.compute(samples:userMaxHR:)` of `buffer`, the
        /// buffer last synced: kept for the last max HR asked, and folded again
        /// over `buffer` when it changes.
        mutating func zoneBreakdown(of buffer: [WorkoutSample], userMaxHR: Int) -> WorkoutZoneBreakdown {
            if zones?.userMaxHR != userMaxHR {
                var fold = WorkoutZoneBreakdown.Fold(userMaxHR: userMaxHR)
                for s in buffer { fold.add(s) }
                zones = fold
            }
            return zones?.breakdown ?? .empty
        }
    }
}

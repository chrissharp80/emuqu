import Foundation

/// A single RR interval point
struct RRPoint: Codable, Hashable {
    /// Start timestamp in milliseconds since session start (cumulative from RR intervals)
    let t_ms: Int64
    /// RR interval duration in milliseconds
    let rr_ms: Int
    /// Milliseconds since the stream started, read from the wall clock when
    /// this RR was received (for gap detection; unlike `t_ms` it does not
    /// drift after BLE drops). Only populated during streaming mode; nil for
    /// H10 internal recording.
    let wallClockMs: Int64?
    /// Heart rate calculated by the device (bpm)
    /// Only populated during streaming mode (from Polar H10 sensor); nil for internal recording
    let hr: Int?
    /// True when the sensor's quality gate removed one or more intervals
    /// right before this beat (`StrapPPIFilter`), so it is not adjacent to
    /// the beat before it in the series and no successive difference is
    /// taken across the pair (Task Force 1996; `TimeDomainAnalyzer.isAdjacentBeat`).
    /// Nil otherwise, and then not encoded, so a beat without it is stored
    /// and synced exactly as before and an older build ignores the key.
    let followsRemovedBeat: Bool?

    /// Whether `followsRemovedBeat` is set.
    var isAfterRemovedBeat: Bool {
        followsRemovedBeat == true
    }

    /// The same beat moved `offsetMs` later on both the session clock and the
    /// wall clock — how a child segment is re-based onto its parent's timeline
    /// when two recordings are merged.
    func shifted(by offsetMs: Int64) -> RRPoint {
        retimed(t_ms: t_ms + offsetMs, wallClockMs: wallClockMs.map { $0 + offsetMs })
    }

    /// The same beat at other times. Every copy that moves a beat goes through
    /// this, so its heart rate and `followsRemovedBeat` are never dropped.
    func retimed(t_ms newTMs: Int64, wallClockMs newWallClockMs: Int64?) -> RRPoint {
        RRPoint(t_ms: newTMs, rr_ms: rr_ms, wallClockMs: newWallClockMs, hr: hr, followsRemovedBeat: isAfterRemovedBeat)
    }

    /// Whether this RR interval falls within the physiologically valid range
    var isPhysiologicallyValid: Bool {
        HRVConstants.RRInterval.isValid(rr_ms)
    }

    /// Legacy initializer (for backwards compatibility with H10 internal recording)
    init(t_ms: Int64, rr_ms: Int) {
        self.t_ms = t_ms
        self.rr_ms = rr_ms
        wallClockMs = nil
        hr = nil
        followsRemovedBeat = nil
    }

    /// Full initializer with wall-clock timestamp (for streaming mode).
    /// `followsRemovedBeat` false is stored as nil (not encoded).
    init(t_ms: Int64, rr_ms: Int, wallClockMs: Int64?, hr: Int? = nil, followsRemovedBeat: Bool = false) {
        self.t_ms = t_ms
        self.rr_ms = rr_ms
        self.wallClockMs = wallClockMs
        self.hr = hr
        self.followsRemovedBeat = followsRemovedBeat ? true : nil
    }

    /// End timestamp (start + duration)
    var endMs: Int64 {
        t_ms + Int64(rr_ms)
    }

    /// Gap between wall-clock time and cumulative RR time (indicates dropped data)
    /// Positive value = wall clock is ahead = data was likely dropped
    /// Only meaningful for streaming data with wallClockMs populated
    var clockDriftMs: Int64? {
        guard let wallClock = wallClockMs else { return nil }
        return wallClock - t_ms
    }
}

/// A series of RR intervals
struct RRSeries: Codable {
    let points: [RRPoint]
    let sessionId: UUID
    let startDate: Date

    /// Total duration from first to last beat end (based on cumulative RR intervals)
    var durationMs: Int64 {
        guard let first = points.first, let last = points.last else { return 0 }
        return last.endMs - first.t_ms
    }

    /// Duration in minutes
    var durationMinutes: Double {
        Double(durationMs) / 60000.0
    }

    /// Whether this series has wall-clock timestamps (streaming mode)
    var hasWallClockTimestamps: Bool {
        points.first?.wallClockMs != nil
    }

    /// Actual wall-clock duration (for streaming mode with wall-clock timestamps)
    /// Returns nil if wall-clock timestamps aren't available
    var wallClockDurationMs: Int64? {
        guard let firstWall = points.first?.wallClockMs,
              let lastWall = points.last?.wallClockMs else { return nil }
        return lastWall - firstWall
    }

    /// Estimated share of the recording, in percent, that was never received:
    /// the real-clock time no beat accounts for (`BeatTimeline.unreceivedMs`)
    /// over the real-clock span. The beat clock `durationMs` leaves out a
    /// Verity Sense's rejected intervals as well as dropouts, so it is not
    /// what is set against the span: that would count every rejected
    /// interval as lost. Nil without wall-clock timestamps.
    var estimatedDataLossPercent: Double? {
        guard hasWallClockTimestamps else { return nil }
        let spanMs = BeatTimeline.spanMs(points)
        guard spanMs > 0 else { return nil }
        return Double(BeatTimeline.unreceivedMs(points)) / Double(spanMs) * 100.0
    }

    /// Find gaps in the data where wall-clock time advanced more than expected
    /// A gap is detected when wall-clock drift increases significantly between consecutive points
    /// - Parameter thresholdMs: Minimum gap size to report (default 2000ms = 2 seconds)
    /// - Returns: Array of (startIndex, endIndex, gapDurationMs) for each detected gap
    func detectGaps(thresholdMs: Int64 = 2000) -> [(startIndex: Int, endIndex: Int, gapDurationMs: Int64)] {
        guard hasWallClockTimestamps, points.count > 1 else { return [] }
        var gaps: [(startIndex: Int, endIndex: Int, gapDurationMs: Int64)] = []
        for i in 1 ..< points.count {
            guard let gap = gapMs(endingAt: i), gap >= thresholdMs else { continue }
            gaps.append((startIndex: i - 1, endIndex: i, gapDurationMs: gap))
        }
        return gaps
    }

    /// Wall-clock time between sample `i-1` and `i` minus the RR interval that
    /// should account for it. Nil when either sample lacks a wall clock.
    private func gapMs(endingAt i: Int) -> Int64? {
        guard let prevWall = points[i - 1].wallClockMs,
              let currWall = points[i].wallClockMs else { return nil }
        return (currWall - prevWall) - Int64(points[i - 1].rr_ms)
    }

    /// Get the absolute timestamp for a point at a given index
    /// Uses cumulative RR time (t_ms) - accurate for H10 internal recording
    /// For streaming mode with gaps, use absoluteTimeWallClock() instead
    /// - Parameter index: Index of the RR point
    /// - Returns: Absolute Date for when this beat occurred
    func absoluteTime(at index: Int) -> Date? {
        guard index >= 0, index < points.count else { return nil }
        let point = points[index]
        return startDate.addingTimeInterval(TimeInterval(point.t_ms) / 1000.0)
    }

    /// Get the absolute timestamp using wall-clock time (streaming mode)
    /// This is more accurate than cumulative RR time when data gaps occurred
    /// Falls back to cumulative RR time if wall-clock not available
    /// - Parameter index: Index of the RR point
    /// - Returns: Absolute Date for when this beat was received
    func absoluteTimeWallClock(at index: Int) -> Date? {
        guard index >= 0, index < points.count else { return nil }
        let point = points[index]
        if let wallClock = point.wallClockMs {
            return startDate.addingTimeInterval(TimeInterval(wallClock) / 1000.0)
        }
        return startDate.addingTimeInterval(TimeInterval(point.t_ms) / 1000.0)
    }

    /// Get absolute timestamp for a relative millisecond offset
    /// - Parameter relativeMs: Milliseconds from session start
    /// - Returns: Absolute Date
    func absoluteTime(fromRelativeMs relativeMs: Int64) -> Date {
        startDate.addingTimeInterval(TimeInterval(relativeMs) / 1000.0)
    }

    /// Convert a cumulative-RR-time offset (t_ms) to a wall-clock Date.
    /// Finds the closest RR point by t_ms and uses its wallClockMs for accuracy.
    /// Falls back to t_ms-based time when wall-clock timestamps aren't available.
    func wallClockTime(forTMs tMs: Int64) -> Date {
        guard hasWallClockTimestamps, !points.isEmpty else {
            return absoluteTime(fromRelativeMs: tMs)
        }
        let index = closestIndex(to: tMs) { $0.t_ms }
        return absoluteTimeWallClock(at: index) ?? absoluteTime(fromRelativeMs: tMs)
    }

    /// Binary search for the point whose `key` is closest to `target`.
    /// `points` must be non-empty and ordered by `key`.
    private func closestIndex(to target: Int64, key: (RRPoint) -> Int64) -> Int {
        var low = 0
        var high = points.count - 1
        while low < high {
            let mid = (low + high) / 2
            if key(points[mid]) < target {
                low = mid + 1
            } else {
                high = mid
            }
        }
        // Check if the point before is closer
        guard low > 0,
              abs(key(points[low - 1]) - target) < abs(key(points[low]) - target)
        else { return low }
        return low - 1
    }

    /// Get relative milliseconds from an absolute Date
    /// - Parameter date: Absolute Date
    /// - Returns: Milliseconds since session start
    func relativeMs(from date: Date) -> Int64 {
        MillisecondOffset.between(date, and: startDate, fallback: 0)
    }

    /// Find the RR point index closest to a given absolute time using wall-clock timestamps
    /// This is useful for aligning streaming data with Apple Sleep boundaries
    /// Falls back to cumulative RR time unless EVERY point has a wall clock:
    /// the binary search needs one ordered key, and a series with wall clocks
    /// on only some points (internal + streamed merged) mixing the two is not.
    /// - Parameter date: The target absolute Date
    /// - Returns: Index of the closest RR point, or nil if series is empty
    func indexClosestToWallClock(_ date: Date) -> Int? {
        guard !points.isEmpty else { return nil }
        let targetMs = MillisecondOffset.between(date, and: startDate, fallback: 0)
        guard points.allSatisfy({ $0.wallClockMs != nil }) else { return closestIndex(to: targetMs) { $0.t_ms } }
        return closestIndex(to: targetMs) { $0.wallClockMs ?? $0.t_ms }
    }

    /// When the series' last beat ended by its recorded clock
    /// (`[RRPoint].lastBeatEnd(after:)`, not `BeatTimeline.endMs`); the start
    /// when it has no beats.
    var actualEndDate: Date {
        points.lastBeatEnd(after: startDate) ?? startDate
    }

    /// The real clock time of a `t_ms` position: `wallClockTime(forTMs:)`
    /// inside the recording; before its first beat or after its last, the
    /// time at that end plus the distance past it. Every screen and report
    /// that shows an analysis position (a window, the nadir, a chart point)
    /// as a time of night reads it here, so a streamed night with a dropout
    /// shows when the beats were received, not the running sum of their
    /// intervals, which falls behind at every dropout.
    func clockTime(forTMs tMs: Int64) -> Date {
        guard let first = points.first, let last = points.last else { return absoluteTime(fromRelativeMs: tMs) }
        let edgeMs = min(max(tMs, first.t_ms), last.t_ms)
        return wallClockTime(forTMs: edgeMs).addingTimeInterval(Double(tMs - edgeMs) / 1000.0)
    }

    /// First beat to last on the real clock (`clockTime(forTMs:)`), in ms:
    /// how long the recording ran, a dropout included. `durationMs` sums the
    /// beats received and leaves every dropout out. Zero without beats.
    var clockSpanMs: Int64 {
        guard let first = points.first, let last = points.last else { return 0 }
        let seconds = clockTime(forTMs: last.t_ms).timeIntervalSince(clockTime(forTMs: first.t_ms))
        return max(0, Int64((seconds * 1000).rounded()))
    }
}

extension [RRPoint] {
    /// When the last beat ended, counted from `start`: its recorded clock,
    /// else its beat clock (`RRPoint.exportTimeMs`), plus its interval (for a
    /// streamed beat, its batch's arrival, not `BeatTimeline.endMs`). `t_ms`
    /// alone stops at every streaming dropout, so by it a streamed night ended that many
    /// minutes early; an internal recording's beats carry no wall clock and
    /// their `t_ms` is the real clock already. Nil without beats.
    func lastBeatEnd(after start: Date) -> Date? {
        guard let last else { return nil }
        return start.addingTimeInterval(TimeInterval(last.exportTimeMs + Int64(last.rr_ms)) / 1000.0)
    }

    /// Smoothed heart rate: the bpm of these beats' median interval, rounded
    /// to the nearest beat. Raw rr_ms swings with normal RR variation (one
    /// beat might read 48 or 92 from the same heart rate); the median of the
    /// last few reads like a real heart rate. The one rule for the live
    /// display and the post-workout recovery readings. Beats without a
    /// positive interval are left out; nil when none is left.
    var medianHeartRateBPM: Int? {
        let intervals = compactMap { $0.rr_ms > 0 ? Double($0.rr_ms) : nil }.sorted()
        guard !intervals.isEmpty else { return nil }
        let mid = intervals.count / 2
        let median = intervals.count.isMultiple(of: 2) ? (intervals[mid - 1] + intervals[mid]) / 2 : intervals[mid]
        return Int((60_000.0 / median).rounded())
    }
}

/// Artifact classification flags for each RR interval
struct ArtifactFlags: Codable, Equatable {
    /// True if this interval is considered an artifact
    let isArtifact: Bool
    /// Classification of artifact type
    let type: ArtifactType?
    /// Confidence score (0-1)
    let confidence: Double
    /// True if this artifact was corrected/interpolated
    let corrected: Bool
    /// True when the stored type is one a newer build added, which reads
    /// as a nil `type`. Not encoded: the session holding it reads as newer
    /// than this build (`HRVSession.sourceSchemaVersion`), so the archive
    /// refuses a re-save that would write nil over the newer type.
    let holdsUnknownType: Bool

    private enum CodingKeys: String, CodingKey {
        case isArtifact, type, confidence, corrected
    }

    enum ArtifactType: String, Codable {
        case none
        case ectopic // Premature beat
        case missed // Missed beat detection
        case extra // Extra detection (noise)
        case technical // Sensor artifact
    }

    static let clean = ArtifactFlags(isArtifact: false, type: ArtifactType.none, confidence: 1.0, corrected: false)

    /// Legacy initializer for backwards compatibility
    init(isArtifact: Bool, type: ArtifactType?, confidence: Double) {
        self.isArtifact = isArtifact
        self.type = type
        self.confidence = confidence
        corrected = false
        holdsUnknownType = false
    }

    /// Full initializer with corrected flag
    init(isArtifact: Bool, type: ArtifactType?, confidence: Double, corrected: Bool) {
        self.isArtifact = isArtifact
        self.type = type
        self.confidence = confidence
        self.corrected = corrected
        holdsUnknownType = false
    }

    /// A type a newer build added reads as nil, unclassified, instead of
    /// failing the session's whole flag array (and the session with it), and
    /// is marked (`holdsUnknownType`). The beat stays an artifact or not as
    /// `isArtifact` says.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isArtifact = try c.decode(Bool.self, forKey: .isArtifact)
        let rawType = try c.decodeIfPresent(String.self, forKey: .type)
        type = rawType.flatMap(ArtifactType.init(rawValue:))
        holdsUnknownType = rawType != nil && type == nil
        confidence = try c.decode(Double.self, forKey: .confidence)
        corrected = try c.decode(Bool.self, forKey: .corrected)
    }
}

/// Time-domain HRV metrics
struct TimeDomainMetrics: Codable {
    static let currentSchemaVersion = 1

    /// Mean RR interval (ms)
    let meanRR: Double
    /// Standard deviation of RR intervals (ms)
    let sdnn: Double
    /// Root mean square of successive differences (ms)
    let rmssd: Double
    /// Percentage of successive RR differences > 50ms
    let pnn50: Double
    /// Standard deviation of successive differences (ms)
    let sdsd: Double
    /// Mean heart rate (bpm)
    let meanHR: Double
    /// Standard deviation of heart rate (bpm)
    let sdHR: Double
    /// Minimum heart rate (bpm)
    let minHR: Double
    /// Maximum heart rate (bpm)
    let maxHR: Double
    /// HRV Triangular Index (N / max histogram bin)
    let triangularIndex: Double?
    /// True when `minHR`/`maxHR` are mean ± SD stand-ins rather than
    /// measured: a result saved before they were stored, or one built with
    /// the fixture initializer. Encoded only when true, so the marker
    /// survives a re-save.
    let hrRangeIsApproximate: Bool

    /// Convenience initializer for fixtures: min/max HR are approximated as
    /// mean ± SD, not measured (`hrRangeIsApproximate`). Production analysis
    /// passes measured values through the full initializer below.
    init(
        meanRR: Double,
        sdnn: Double,
        rmssd: Double,
        pnn50: Double,
        sdsd: Double,
        meanHR: Double,
        sdHR: Double,
        triangularIndex: Double?
    ) {
        self.meanRR = meanRR
        self.sdnn = sdnn
        self.rmssd = rmssd
        self.pnn50 = pnn50
        self.sdsd = sdsd
        self.meanHR = meanHR
        self.sdHR = sdHR
        minHR = meanHR - sdHR // Approximate from SD
        maxHR = meanHR + sdHR
        self.triangularIndex = triangularIndex
        hrRangeIsApproximate = true
    }

    /// Full initializer with min/max HR
    init(
        meanRR: Double,
        sdnn: Double,
        rmssd: Double,
        pnn50: Double,
        sdsd: Double,
        meanHR: Double,
        sdHR: Double,
        minHR: Double,
        maxHR: Double,
        triangularIndex: Double?
    ) {
        self.meanRR = meanRR
        self.sdnn = sdnn
        self.rmssd = rmssd
        self.pnn50 = pnn50
        self.sdsd = sdsd
        self.meanHR = meanHR
        self.sdHR = sdHR
        self.minHR = minHR
        self.maxHR = maxHR
        self.triangularIndex = triangularIndex
        hrRangeIsApproximate = false
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case meanRR, sdnn, rmssd, pnn50, sdsd, meanHR, sdHR, minHR, maxHR, triangularIndex
        case hrRangeIsApproximate
    }

    /// Codable with defaults for missing fields
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Schema version: absent in legacy data → defaults to 0
        _ = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
        meanRR = try container.decode(Double.self, forKey: .meanRR)
        sdnn = try container.decode(Double.self, forKey: .sdnn)
        rmssd = try container.decode(Double.self, forKey: .rmssd)
        pnn50 = try container.decode(Double.self, forKey: .pnn50)
        sdsd = try container.decode(Double.self, forKey: .sdsd)
        meanHR = try container.decode(Double.self, forKey: .meanHR)
        sdHR = try container.decode(Double.self, forKey: .sdHR)
        triangularIndex = try container.decodeIfPresent(Double.self, forKey: .triangularIndex)
        // Default min/max from SD if not present (backwards compatibility),
        // and say so.
        let storedMin = try container.decodeIfPresent(Double.self, forKey: .minHR)
        let storedMax = try container.decodeIfPresent(Double.self, forKey: .maxHR)
        minHR = storedMin ?? (meanHR - sdHR)
        maxHR = storedMax ?? (meanHR + sdHR)
        hrRangeIsApproximate = try container.decodeIfPresent(Bool.self, forKey: .hrRangeIsApproximate)
            ?? (storedMin == nil || storedMax == nil)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentSchemaVersion, forKey: .schemaVersion)
        try container.encode(meanRR, forKey: .meanRR)
        try container.encode(sdnn, forKey: .sdnn)
        try container.encode(rmssd, forKey: .rmssd)
        try container.encode(pnn50, forKey: .pnn50)
        try container.encode(sdsd, forKey: .sdsd)
        try container.encode(meanHR, forKey: .meanHR)
        try container.encode(sdHR, forKey: .sdHR)
        try container.encode(minHR, forKey: .minHR)
        try container.encode(maxHR, forKey: .maxHR)
        try container.encodeIfPresent(triangularIndex, forKey: .triangularIndex)
        if hrRangeIsApproximate { try container.encode(true, forKey: .hrRangeIsApproximate) }
    }
}

/// Frequency-domain HRV metrics
struct FrequencyDomainMetrics: Codable {
    /// Very low frequency power (ms²) - nil if window < 10 min
    let vlf: Double?
    /// Low frequency power (ms²) - 0.04-0.15 Hz
    let lf: Double
    /// High frequency power (ms²) - 0.15-0.4 Hz
    let hf: Double
    /// LF/HF ratio - nil if HF is 0
    let lfHfRatio: Double?
    /// Total power (VLF + LF + HF)
    let totalPower: Double

    /// LF in normalized units (LF / (LF + HF) * 100)
    var lfNu: Double? {
        let sum = lf + hf
        guard sum > 0 else { return nil }
        return lf / sum * 100
    }

    /// HF in normalized units (HF / (LF + HF) * 100)
    var hfNu: Double? {
        let sum = lf + hf
        guard sum > 0 else { return nil }
        return hf / sum * 100
    }
}

/// Nonlinear HRV metrics (Poincaré plot, entropy, DFA)
struct NonlinearMetrics: Codable {
    /// Short-term variability (perpendicular to line of identity)
    let sd1: Double
    /// Long-term variability (along line of identity)
    let sd2: Double
    /// SD1/SD2 ratio
    let sd1Sd2Ratio: Double
    /// Sample entropy (complexity measure)
    let sampleEntropy: Double?
    /// Approximate entropy
    let approxEntropy: Double?
    /// DFA α1 (short-term fractal scaling, 4-16 beats)
    let dfaAlpha1: Double?
    /// DFA α2 (long-term fractal scaling, 16-64 beats)
    let dfaAlpha2: Double?
    /// R² fit quality for α1
    let dfaAlpha1R2: Double?
}

/// ANS Indexes (Autonomic Nervous System)
struct ANSMetrics: Codable {
    /// Baevsky's Stress Index (SI)
    let stressIndex: Double?
    /// Parasympathetic Nervous System Index (-3 to +3 typical)
    let pnsIndex: Double?
    /// Sympathetic Nervous System Index (-3 to +3 typical)
    let snsIndex: Double?
    /// HRV-only readiness score (1-10 scale) from the analysis pipeline.
    /// This is the *input* to RecoveryScoreCalculator, which combines it with
    /// sleep quality and vitals (v3.oct2026 architecture) to produce the
    /// composite `HRVSession.recoveryScore`.
    let readinessScore: Double?
    /// Estimated respiration rate (breaths/min)
    let respirationRate: Double?
    /// Nocturnal HR dip percentage: (daytimeHR - sleepHR) / daytimeHR * 100
    /// Normal range: 10-20%. <10% = blunted (cardiovascular risk), >20% = exaggerated
    let nocturnalHRDip: Double?
    /// Daytime resting HR used for dip calculation (bpm)
    let daytimeRestingHR: Double?
    /// Nocturnal median HR used for dip calculation (bpm)
    let nocturnalMedianHR: Double?
}

/// Peak autonomic capacity metrics - highest sustained HRV values observed
/// These represent physiological capacity, NOT readiness for training
/// "Sustained" = ≥4 min contiguous, artifact-clean, not an isolated spike
struct PeakCapacity: Codable {
    /// Highest sustained RMSSD observed (ms)
    let peakRMSSD: Double
    /// SDNN at the peak RMSSD window (ms)
    let peakSDNN: Double
    /// Total spectral power at the peak window (ms²), if available
    let peakTotalPower: Double?
    /// Duration of the peak window in minutes
    let windowDurationMinutes: Double
    /// Relative position of peak window within sleep (0.0-1.0)
    let windowRelativePosition: Double?
    /// Mean HR during the peak window (bpm)
    let windowMeanHR: Double?
}

/// Training context snapshot - captured at time of HRV recording
/// Stores ATL/CTL/TSB so historical reports show training state from that day
///
/// The load figures are stored as recorded, on the scale they were recorded
/// on (`loadScale`), and read on the TSS scale every band, blend and display
/// uses (`atl`, `ctl`, `tsb`, `yesterdayLoad`). A snapshot frozen before
/// every load moved to the TSS scale carries no `loadScale` and is on
/// Banister's TRIMP scale; it is placed on the TSS scale when read, through
/// the hrTSS rule at the current anchors (`HeartRateAnchors.tss`), and never
/// rewritten.
struct TrainingContext: Codable, Sendable {
    /// The scale a snapshot's load figures were recorded on.
    enum LoadScale: String, Codable, Sendable {
        /// Banister TRIMP, the scale of every snapshot frozen before the
        /// TSS scale; what a snapshot without a stamp is on.
        case trimp
        /// TSS (100 = one hour at threshold).
        case tss
    }

    /// ATL as recorded, on `scale`.
    let recordedATL: Double
    /// CTL as recorded, on `scale`.
    let recordedCTL: Double
    /// TSB as recorded, on `scale`.
    let recordedTSB: Double
    /// The load of the day before this reading as recorded, on `scale`.
    let recordedYesterdayLoad: Double
    /// VO2max at time of recording (user override or HealthKit)
    var vo2Max: Double?
    /// Days since last hard workout
    let daysSinceHardWorkout: Int?
    /// The five most recent workouts of the training load's list (its last
    /// 14 days), for context
    let recentWorkouts: [WorkoutSnapshot]?
    /// The scale the figures were recorded on; nil on a snapshot frozen
    /// before the stamp existed, which is on the TRIMP scale.
    let loadScale: LoadScale?

    private enum CodingKeys: String, CodingKey {
        case recordedATL = "atl", recordedCTL = "ctl", recordedTSB = "tsb"
        case recordedYesterdayLoad = "yesterdayTrimp"
        case vo2Max, daysSinceHardWorkout, recentWorkouts, loadScale
    }

    /// The figures on `loadScale`; a context built now is on the TSS scale.
    init(
        atl: Double, ctl: Double, tsb: Double, yesterdayTrimp: Double, vo2Max: Double?,
        daysSinceHardWorkout: Int?, recentWorkouts: [WorkoutSnapshot]?, loadScale: LoadScale? = .tss
    ) {
        recordedATL = atl
        recordedCTL = ctl
        recordedTSB = tsb
        recordedYesterdayLoad = yesterdayTrimp
        self.vo2Max = vo2Max
        self.daysSinceHardWorkout = daysSinceHardWorkout
        self.recentWorkouts = recentWorkouts
        self.loadScale = loadScale
    }

    /// Acute:Chronic Ratio (injury risk indicator)
    var acuteChronicRatio: Double? {
        guard ctl > 0 else { return nil }
        return atl / ctl
    }

    /// Create a TrainingContext snapshot from a TrainingLoad
    /// - Parameters:
    ///   - load: The training load data from HealthKit
    ///   - referenceDate: Anchor date for "yesterday" TRIMP lookup.
    ///     For live sessions this is now; for historical sessions pass the session's end date.
    init?(from load: HealthKitManager.TrainingLoad, relativeTo referenceDate: Date = Date()) {
        guard let metrics = load.metrics else { return nil }

        let calendar = Calendar.current
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: referenceDate))
        let yesterdayTrimp = yesterday.flatMap { metrics.dailyTrimp[$0] } ?? 0

        let snapshots = Self.snapshots(of: load)
        let safe = Self.sanitized(metrics)
        recordedATL = safe.atl
        recordedCTL = safe.ctl
        recordedTSB = safe.tsb
        recordedYesterdayLoad = yesterdayTrimp
        vo2Max = load.vo2Max
        daysSinceHardWorkout = load.daysSinceHardWorkout
        recentWorkouts = snapshots.isEmpty ? nil : snapshots
        loadScale = .tss
    }

    /// Sanitize against NaN/Inf at the source. This is the ONE
    /// place a training snapshot is built from computed PMC metrics, and a
    /// non-finite atl/ctl here would be frozen straight into a session's
    /// trainingSnapshot. Downstream
    /// scoring heals it and swallows NaN, but a persisted NaN pollutes the
    /// stored snapshot, the reanalyze diff, and any future consumer. Clamp
    /// to finite here so the corruption can never leave the initializer.
    ///
    /// TSB is definitionally ctl − atl; if the computed value is non-finite,
    /// derive it from the sanitized components rather than storing NaN.
    private static func sanitized(
        _ metrics: TrainingMetrics
    ) -> (atl: Double, ctl: Double, tsb: Double) {
        let safeAtl = metrics.atl.isFinite ? metrics.atl : 0
        let safeCtl = metrics.ctl.isFinite ? metrics.ctl : 0
        let safeTsb = metrics.tsb.isFinite ? metrics.tsb : (safeCtl - safeAtl)
        return (safeAtl, safeCtl, safeTsb)
    }

    /// The five most recent workouts, flattened to the fields a snapshot keeps.
    private static func snapshots(of load: HealthKitManager.TrainingLoad) -> [WorkoutSnapshot] {
        load.recentWorkouts.prefix(5).map { workout in
            WorkoutSnapshot(
                date: workout.date,
                type: workout.typeDescription,
                durationMinutes: workout.durationMinutes,
                trimp: workout.userScaledLoad
            )
        }
    }

}

/// Lightweight workout snapshot for storing with session
struct WorkoutSnapshot: Codable {
    let date: Date
    let type: String
    let durationMinutes: Double
    /// The workout's load on the user's scale (`userScaledLoad`), stored
    /// under its original name.
    let trimp: Double
}

/// Complete HRV analysis result for a window
struct HRVAnalysisResult: Codable, Sendable {
    let windowStart: Int
    let windowEnd: Int
    let timeDomain: TimeDomainMetrics
    let frequencyDomain: FrequencyDomainMetrics?
    let nonlinear: NonlinearMetrics
    let ansMetrics: ANSMetrics?
    let artifactPercentage: Double
    let cleanBeatCount: Int
    let analysisDate: Date

    // Window selection info (for display)
    var windowStartMs: Int64?
    var windowEndMs: Int64?
    var windowMeanHR: Double?
    var windowHRStability: Double?
    var windowSelectionReason: String?
    /// Relative position of analysis window within sleep episode (0.0-1.0)
    var windowRelativePosition: Double?
    /// Whether the window represents consolidated recovery (sustained plateau AND stable HR)
    /// This distinguishes true readiness from mere high HRV capacity
    var isConsolidated: Bool?
    /// Whether the window shows organized parasympathetic control (DFA α1 ~0.75-1.0, low LF/HF)
    /// vs high variability without organization (capacity, not recovery)
    var isOrganizedRecovery: Bool?
    /// Classification label for the selected window (Organized Recovery vs High Variability)
    var windowClassification: String?
    /// All organized-recovery zones found in the 30–70% sleep band.
    /// Used by the overnight chart to paint green highlights showing where
    /// organized parasympathetic control was detected — so the user can see
    /// at a glance where recovery lives instead of trial-and-error with
    /// manual window selection.
    var organizedRecoveryZones: [TimeRange]?

    /// A simple millisecond time range, Codable for archive persistence.
    struct TimeRange: Codable, Equatable {
        let startMs: Int64
        let endMs: Int64
    }

    /// Peak autonomic capacity - highest sustained HRV values observed during the night
    /// This represents physiological capacity, separate from readiness assessment
    var peakCapacity: PeakCapacity?
    /// Training context snapshot - ATL/CTL/TSB frozen at time of this reading
    var trainingContext: TrainingContext?
    /// Provenance: which sleep segment this analysis covers (e.g., "Segment 2 (6:30–9:00 AM)")
    var analysisSegmentLabel: String?
    /// Provenance: whether this result came from a reanalysis (vs original analysis)
    var isReanalysis: Bool?

    /// Whole-session HR summary computed across the FULL recording (not just the
    /// analysis window). The user reasons about "what was my nadir last night"
    /// over the whole night, not over a 5-minute slice. Persisted on the result
    /// so the AI assistant, history view, and exports all see the same value
    /// without needing to re-scan the RR series. `nadirTimeMs` is relative to
    /// session start; pair with `RRSeries.wallClockTime(forTMs:)` for clock time.
    var overnightNadirHR: Double?
    var overnightNadirTimeMs: Int64?
    var overnightMinHR: Double?
    var overnightMaxHR: Double?
    var overnightMeanHR: Double?

    /// Provenance: the metrics in this result that were estimated rather
    /// than measured or read from a file, as `EstimatedMetric` raw values.
    /// Nil for every result the analysis pipeline computes. Raw strings, not
    /// the enum, so a name a newer build adds does not fail the decode.
    var estimatedMetrics: [String]?
}

// MARK: - Estimated metrics

/// A metric an importer had to fill without a measurement. `TimeDomainMetrics`
/// and `NonlinearMetrics` hold these as plain numbers, so the result's
/// `estimatedMetrics` says which ones are stand-ins: display marks them as
/// estimates, and baselines, trends, cause rules, AI context and Apple Health
/// leave them out.
enum EstimatedMetric: String, CaseIterable, Sendable {
    case sdnn, pnn50, sdsd, sdHR, hrRange, sd1, sd2, sd1Sd2Ratio
    /// The beat count is unknown: `cleanBeatCount` holds 0 in its place.
    case beatCount
    /// Mean RR and mean HR worked out from the RR extremes, not stated.
    case meanRR, meanHR
    /// The session's length (its end date) worked out, not stated.
    case duration
}

extension HRVAnalysisResult {
    /// The heart rate shown as the reading's average ("Avg HR", "Mean HR"):
    /// the mean over the whole recording, artifact beats excluded, as every
    /// mainstream sleep tracker shows it. A result saved before the whole-
    /// recording mean was kept falls back to the analysis-window mean.
    /// Baseline comparisons (sleep HR, resting HR, trends) keep using
    /// `timeDomain.meanHR`, the window mean the baseline is built from.
    var recordingMeanHR: Double {
        overnightMeanHR ?? timeDomain.meanHR
    }

    /// The lowest heart rate over the whole recording (the lowest 30-second
    /// rolling mean, so one long beat cannot set it), shown beside
    /// `recordingMeanHR`; the analysis window's minimum for an older result.
    var recordingMinHR: Double {
        overnightMinHR ?? timeDomain.minHR
    }

    /// The highest heart rate over the whole recording, shown beside
    /// `recordingMeanHR`; the analysis window's maximum for an older result.
    var recordingMaxHR: Double {
        overnightMaxHR ?? timeDomain.maxHR
    }
}

extension HRVAnalysisResult {
    func isEstimated(_ metric: EstimatedMetric) -> Bool {
        estimatedMetrics?.contains(metric.rawValue) == true
    }

    /// `value`, this result's reading of `metric`, or nil when the result
    /// holds it as an estimate.
    func measured(_ value: Double, as metric: EstimatedMetric) -> Double? {
        isEstimated(metric) ? nil : value
    }

    /// SDNN, or nil when it is an estimate.
    var measuredSDNN: Double? {
        measured(timeDomain.sdnn, as: .sdnn)
    }

    /// The window's clean beat count, or nil when it is unknown.
    var measuredCleanBeatCount: Int? {
        isEstimated(.beatCount) ? nil : cleanBeatCount
    }

    /// The clean beat count for display: "—" when it is unknown.
    var cleanBeatCountText: String {
        measuredCleanBeatCount.map { "\($0)" } ?? "—"
    }

    /// pNN50, or nil when it is an estimate.
    var measuredPNN50: Double? {
        measured(timeDomain.pnn50, as: .pnn50)
    }

    /// An Elite HRV import saved before `estimatedMetrics` existed holds
    /// every metric but RMSSD as an unmarked estimate from RMSSD: that
    /// importer never read the file's own SDNN or pNN50, and filled the
    /// stress index, and sometimes readiness, the same way. Such a
    /// result, read back with its session's import `source`, is given the
    /// full estimated set and loses its ANS metrics, which the model can hold
    /// as absent. It is known by that importer's shape too: SDSD stored as
    /// exactly RMSSD, which RR analysis never yields, so a recorded session
    /// that took an Elite import's `importedMetrics` in a merge keeps its own
    /// analysis. A result that already carries the marker, and one from any
    /// other source, is returned unchanged.
    ///
    /// Two fields that importer took from the file when it could are marked
    /// only when they hold its stand-ins: the HR range when it is the 60–100
    /// bpm default or mean HR ±15% (`legacyEliteRangeWasDerived`), the beat
    /// count when it is the default of 100.
    func withLegacyImportProvenance(source: String?) -> HRVAnalysisResult {
        guard isLegacyEliteImport(source: source) else { return self }
        var result = withANSMetrics(nil)
        var marked = EstimatedMetric.allCases.filter { $0 != .hrRange && $0 != .beatCount }
        if legacyEliteRangeWasDerived { marked.append(.hrRange) }
        if windowEnd == 100 { marked.append(.beatCount) }
        result.estimatedMetrics = marked.map(\.rawValue)
        return result
    }

    /// The old Elite importer's HR-range stand-ins: 600/1000 ms (60–100 bpm)
    /// or mean RR ×0.85/×1.15, whose bpm ends stand in the ratio 1.15/0.85.
    private var legacyEliteRangeWasDerived: Bool {
        let (low, high) = (timeDomain.minHR, timeDomain.maxHR)
        let isDefault = abs(low - 60) < 1e-6 && abs(high - 100) < 1e-6
        return isDefault || (low > 0 && abs(high / low - 1.15 / 0.85) < 1e-6)
    }

    /// Whether this result, read back with its session's import `source`, is
    /// an unmarked Elite HRV import from before `estimatedMetrics` (see
    /// `withLegacyImportProvenance`).
    func isLegacyEliteImport(source: String?) -> Bool {
        estimatedMetrics == nil && source == HRVSession.ImportedMetrics.eliteHRVSource
            && timeDomain.sdsd == timeDomain.rmssd
    }

    /// `text`, a formatted value of `metric`, followed by "(estimate)" when
    /// the value is one.
    func markingEstimate(_ text: String, for metric: EstimatedMetric) -> String {
        guard isEstimated(metric) else { return text }
        return "\(text) (\(String(localized: "estimate", bundle: LanguageManager.appBundle)))"
    }
}

// MARK: - Display labels

extension HRVAnalysisResult {
    /// `windowClassification` in the app's language. The stored value is an
    /// English storage key (a `WindowClassification` raw value or "Peak
    /// Capacity"); an unrecognised one is shown as stored.
    var displayWindowClassification: String? {
        guard let stored = windowClassification else { return nil }
        let b = LanguageManager.appBundle
        return switch stored {
        case "Organized Recovery": String(localized: "Organized Recovery", bundle: b)
        case "Flexible / Unconsolidated": String(localized: "Flexible / Unconsolidated", bundle: b)
        case "High Variability": String(localized: "High Variability", bundle: b)
        case "Insufficient Data": String(localized: "Insufficient Data", bundle: b)
        case "Peak Capacity": String(localized: "Peak Capacity", bundle: b)
        default: stored
        }
    }

    /// `windowSelectionReason` in the app's language. The stored value is an
    /// English line the window selector writes in one of four fixed shapes;
    /// its numbers are read back out and set in a translated sentence. A
    /// line in none of those shapes is shown as stored.
    var displayWindowSelectionReason: String? {
        guard let stored = windowSelectionReason else { return nil }
        return WindowSelectionReasonText.localized(stored) ?? stored
    }
}

/// Reads the window selector's stored English reason lines
/// (`WindowSelector.selectionReason`, `peakSelectionReason`,
/// `manualSelectionReason`) back into their numbers.
enum WindowSelectionReasonText {
    private struct Numbers {
        let value: String
        let alpha1: String
        let cv: String
        let position: Int
    }

    static func localized(_ stored: String) -> String? {
        let b = LanguageManager.appBundle
        if stored == HRVAnalysisResult.wholeRecordingReason {
            return String(localized: "No consolidated recovery detected", bundle: b)
        }
        if stored.hasPrefix("Organized Recovery ("), let n = numbers(in: stored, valueAfter: "(RMSSD ") {
            return String(localized: "Organized recovery at \(n.position)% of the recording (RMSSD \(n.value) ms, α1 \(n.alpha1), HR CV \(n.cv)%)", bundle: b)
        }
        if stored.hasPrefix("Manual selection at "), let n = numbers(in: stored, valueAfter: "(RMSSD ") {
            return String(localized: "Manual selection at \(n.position)% of the recording (RMSSD \(n.value) ms, α1 \(n.alpha1), HR CV \(n.cv)%)", bundle: b)
        }
        if stored.hasPrefix("Peak "), let metric = peakMetric(in: stored),
           let n = numbers(in: stored, valueAfter: nil) {
            return String(localized: "Peak \(metric) at \(n.position)% of the recording (\(n.value) ms, α1 \(n.alpha1), HR CV \(n.cv)%)", bundle: b)
        }
        return nil
    }

    /// The measured value (after `valueAfter`, or the last "(" before
    /// " ms, α1=" when nil), α1, heart-rate CV and position in the recording.
    private static func numbers(in stored: String, valueAfter marker: String?) -> Numbers? {
        let rawValue = marker.flatMap { field(stored, after: $0, before: " ms") } ?? bracketedValue(in: stored)
        guard let value = rawValue.flatMap(Double.init),
              let rawAlpha = field(stored, after: "α1=", before: ","),
              let cv = field(stored, after: "CV ", before: "%").flatMap(Double.init),
              let position = positionPercent(in: stored) else { return nil }
        let alpha1 = Double(rawAlpha).map { formatted($0, digits: 2) } ?? "—"
        return Numbers(value: formatted(value, digits: 1), alpha1: alpha1, cv: formatted(cv, digits: 1), position: position)
    }

    /// "… at 52%" at the end, or "Manual selection at 52% (…".
    private static func positionPercent(in stored: String) -> Int? {
        if stored.hasPrefix("Manual selection at ") {
            return field(stored, after: "Manual selection at ", before: "%").flatMap { Int($0) }
        }
        guard let at = stored.range(of: ") at ", options: .backwards) else { return nil }
        return Int(stored[at.upperBound...].dropLast())
    }

    /// The metric named after "Peak ", up to the bracket that opens the
    /// numbers: "SDNN", "RMSSD", or "SDNN (Total Power proxy)" with its
    /// qualifier kept.
    private static func peakMetric(in stored: String) -> String? {
        guard let start = stored.range(of: "Peak "), let end = stored.range(of: " ms, α1="),
              start.upperBound <= end.lowerBound,
              let open = stored.range(of: " (", options: .backwards, range: start.upperBound ..< end.lowerBound)
        else { return nil }
        return String(stored[start.upperBound ..< open.lowerBound])
    }

    private static func bracketedValue(in stored: String) -> String? {
        guard let end = stored.range(of: " ms, α1="),
              let open = stored.range(of: "(", options: .backwards, range: stored.startIndex ..< end.lowerBound)
        else { return nil }
        return String(stored[open.upperBound ..< end.lowerBound])
    }

    private static func field(_ text: String, after start: String, before end: String) -> String? {
        guard let lower = text.range(of: start),
              let upper = text.range(of: end, range: lower.upperBound ..< text.endIndex) else { return nil }
        return String(text[lower.upperBound ..< upper.lowerBound])
    }

    private static func formatted(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(digits)).locale(LanguageManager.appLocale))
    }
}

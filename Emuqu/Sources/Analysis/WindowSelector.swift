import Foundation
import os

/// Recovery window selection - finds best ORGANIZED recovery window
/// Algorithm:
/// 1. Build all windows within 30-70% of sleep (anchored to actual sleep, not recording)
/// 2. Filter ISOLATED SPIKES only: a window much higher than BOTH neighbouring
///    surviving windows (in practice, a clean window between rejected stretches;
///    see `filterIsolatedSpikes`)
/// 3. Compute organization metrics for each window: DFA α1 and HR CV. (LF/HF
///    is NOT computed per window — `scoredBlock` passes `lfHfRatio: nil` — so
///    the LF/HF alternative in `ScoredRecoveryBlock.isOrganizedRecovery` is
///    dormant and HR CV < 8% is always required alongside α1.)
/// 4. Classify windows as "Organized Recovery" vs "High Variability"
/// 5. Among ORGANIZED windows only, select the highest Tier 1 recovery score
///    against the baseline when one exists, else the highest RMSSD
/// 6. If no organized windows, `findBestWindow` returns nil (peak capacity is
///    captured separately); `findBestWindowWithCapacity` then falls back to
///    the band's peak-RMSSD window, marked not organized
///
/// Key principles. The selection heuristics below are the app's own; only the
/// artifact and stability handling is research-backed. "Organized" here names a
/// QUIET, STABLE stretch of the night that makes a good analysis window — it is
/// not a claim about autonomic state, and `HelpScienceCatalog` is careful never
/// to present it as one:
/// - High HRV values are VALID if the window is stable (DFA α1 ~0.75-1.0, stable HR)
/// - High RMSSD in an unstable window is less reproducible, not less "real"
/// - "Abrupt" = temporal/structural discontinuity, NOT magnitude
/// - NO baseline-relative rejection (no percentile caps, no "95% of neighbor" rules)
/// - NO magnitude-based rejection ("too good to be true" has no scientific basis)
/// - Organized Recovery: DFA α1 ≈ 0.75-1.0 and HR CV < 8% (no α1: HR CV alone).
///   The rule's "LF/HF ≤ 1.5 OR stable HR" alternative needs a per-window
///   LF/HF, which the selector never supplies.
/// - High Variability: high RMSSD but α1 out of range or unstable HR
///
/// The configuration and the organized-window search are in this file; the
/// capacity fallback, method-based and manual selection and the search band
/// are in WindowSelector+CapacityFallback, +MethodSelection, +ManualWindow
/// and +SearchBand.
final class WindowSelector: Sendable {
    // MARK: - Types

    /// Selected recovery window for analysis
    struct RecoveryWindow: Codable {
        let startIndex: Int
        let endIndex: Int
        let startMs: Int64
        let endMs: Int64
        let beatCount: Int
        let nnCount: Int
        let qualityScore: Double
        let artifactRate: Double
        /// Mean HR during this window (bpm)
        let meanHR: Double
        /// HR stability score (lower = more stable, coefficient of variation)
        let hrStability: Double
        /// Reason this window was selected
        let selectionReason: String
        /// The same, typed: the method and the numbers `selectionReason` names
        let selection: WindowSelection
        /// Relative position of window midpoint within sleep episode (0.0 = sleep start, 1.0 = wake)
        /// Used for temporal representativeness - ideally between 0.30 and 0.70
        let relativePosition: Double?
        /// Consolidated recovery score (RMSSD weighted by stability)
        let recoveryScore: Double?
        /// Whether this window represents consolidated recovery (sustained plateau AND stable HR)
        /// vs just high HRV capacity. Consolidated windows are the more stable of the two.
        /// A window is consolidated if: (1) it passed persistence/plateau check, AND (2) CV < 8%
        let isConsolidated: Bool

        // MARK: - Organization Metrics (NEW)

        /// DFA α1 for this window (app reference range: 0.75-1.0)
        let dfaAlpha1: Double?
        /// LF/HF ratio for this window. Always nil from the production
        /// selector (`scoredBlock` does not compute it), so the ≤ 1.5
        /// `maxOrganizedLfHf` alternative never takes part in selection; see
        /// `maxOrganizedLfHf` for why it would not be an autonomic claim anyway.
        let lfHfRatio: Double?
        /// Whether this window met the stability heuristics used to pick it.
        /// Organized = DFA α1 ~0.75-1.0 and stable HR (LF/HF is not computed
        /// per window, so its alternative never applies). This is a
        /// window-selection label, not a statement about the nervous system.
        let isOrganizedRecovery: Bool
        /// Classification label for reporting
        let windowClassification: WindowClassification

        /// Window classification for reporting. Bands on DFA α1:
        /// - Organized Recovery (α1 ≈ 0.75-1.0): the app's resting reference range
        /// - Flexible Unconsolidated (α1 ≈ 0.60-0.75): below it
        /// - High Variability (α1 > 1.0 or < 0.6): outside both
        ///
        /// The band NAMES are historical and describe how a window was chosen.
        /// The resting-α1-as-recovery-organization reading they imply is not
        /// validated — see `HelpScienceCatalog.dfaExplainedSections`.
        enum WindowClassification: String, Codable {
            case organizedRecovery = "Organized Recovery"
            case flexibleUnconsolidated = "Flexible / Unconsolidated"
            case highVariability = "High Variability"
            case insufficient = "Insufficient Data"

            /// Short label for compact display, in the app language.
            ///
            /// Lives on this enum, the one production code actually produces,
            /// so `MorningResultsView` decodes the raw string with the same type
            /// that wrote it rather than a parallel enum whose raw values
            /// merely happen to match.
            var shortLabel: String {
                switch self {
                case .organizedRecovery: String(localized: "Organized", bundle: LanguageManager.appBundle)
                case .flexibleUnconsolidated: String(localized: "Flexible", bundle: LanguageManager.appBundle)
                case .highVariability: String(localized: "Variable", bundle: LanguageManager.appBundle)
                case .insufficient: String(localized: "N/A", bundle: LanguageManager.appBundle)
                }
            }
        }

        /// Threshold for "unstable" HR coefficient of variation (8% = 0.08)
        /// Windows with CV above this are considered unstable and represent capacity, not readiness
        static let unstableCVThreshold: Double = 0.08

        /// The app's resting reference range for DFA α1 — a selection
        /// heuristic, not a validated readiness scale.
        /// Research: healthy NREM sleep α1 values (PMC4100066):
        /// N1: 0.89 ± 0.23, N2: 0.85 ± 0.16, N3 (deep): 0.78 ± 0.21
        /// Range 0.75-1.0 captures core healthy NREM values
        static let optimalAlpha1Range: ClosedRange<Double> = 0.75 ... 1.0
        /// Below the reference range. Common, and not a deficit.
        static let flexibleAlpha1Range: ClosedRange<Double> = 0.60 ... 0.75
        /// Maximum LF/HF a window may have to count as "organized".
        ///
        /// Dormant in production: the selector builds every candidate with
        /// `lfHfRatio: nil`, so this threshold is only reached by unit tests
        /// that construct a `ScoredRecoveryBlock` with an LF/HF value.
        ///
        /// NOT "(parasympathetic dominance)",
        /// which is the interpretation `lfhfRatioSection` cites Billman 2013 to
        /// reject. The threshold is a WINDOW-SELECTION heuristic —
        /// a low LF/HF stretch of the night is empirically a quiet, settled one
        /// and makes a stable analysis window — but it is not evidence of an
        /// autonomic state and nothing user-facing may call it that.
        static let maxOrganizedLfHf: Double = 1.5
    }

    /// Complete result including both recovery window and peak capacity.
    /// Peak capacity is computed whenever any sustained window exists.
    struct WindowSelectionResult {
        /// The window the analysis runs on: the best organized window, or —
        /// when the night had none — the band's peak-RMSSD window with
        /// `isOrganizedRecovery == false`. Nil only when neither exists.
        /// Whether recovery was organized is that flag, not this being non-nil.
        let recoveryWindow: RecoveryWindow?
        /// Peak capacity - highest sustained HRV regardless of organization
        let peakCapacity: PeakCapacity?
    }

    /// What organized windows are ranked against: the baseline the night's
    /// score is computed against, and the date that score measures the
    /// baseline's staleness to (`RecoveryScoreCalculator.baselineStalenessPenalty`),
    /// the night's own end. Ranking an old night against today's date would
    /// score its windows with a staleness the night's score never had.
    struct Tier1Ranking {
        let baselineStats: BaselineTracker.RecoveryBaselineStats
        let referenceDate: Date

        /// The ranking for `night`, dated as its score is (its end, else its
        /// start); nil without a baseline, when windows rank by RMSSD.
        init?(baselineStats: BaselineTracker.RecoveryBaselineStats?, night: HRVSession) {
            guard let baselineStats else { return nil }
            self.baselineStats = baselineStats
            self.referenceDate = night.endDate ?? night.startDate
        }
    }

    init(config: Config = .default) {
        self.config = config
    }

    let config: Config
    /// All organized-recovery zones found during the last call to
    /// `findBestWindow`. Populated as a side effect so the pipeline can
    /// forward them to `HRVAnalysisResult.organizedRecoveryZones` without
    /// re-scanning. Empty when no organized windows exist.
    var lastOrganizedZones: [HRVAnalysisResult.TimeRange] {
        get { organizedZonesBox.withLock { $0 } }
        set { organizedZonesBox.withLock { $0 = newValue } }
    }

    /// The zones live behind a lock so a selector can be shared across tasks;
    /// it is otherwise immutable, which is what makes it `Sendable`.
    private let organizedZonesBox = OSAllocatedUnfairLock<[HRVAnalysisResult.TimeRange]>(initialState: [])
}

extension WindowSelector {
    // MARK: - Configuration

    struct Config {
        /// Fewest beats in a full analysis window (400 beats ≈ 6.7 min at
        /// 60 bpm). A window also spans at least `minWindowSpanMs`, so above
        /// about 80 bpm it holds more beats than this.
        var beatsPerWindow: Int = 400
        /// Shortest full analysis window, first beat's start to last beat's
        /// end: the 5-minute short-term recording of the Task Force standard
        /// (Circulation 1996;93:1043-1065), and the span the acceptance rule
        /// trusts (`HRVConstants.MinimumDuration.forReliableWindowMs`), so a
        /// full window is never judged too short for its heart rate.
        var minWindowSpanMs: Int64 = HRVConstants.MinimumDuration.forReliableWindowMs
        /// Sliding window step in beats
        var slideStepBeats: Int = 40
        /// **Preferred** maximum artifact rate for a valid block.
        ///
        /// The literature converges on 10% as the upper bound for
        /// reliable HRV analysis with modern artifact correction:
        ///   - Plews et al. 2013 (NJSAM) — ultra-short-term HRV
        ///     reliability collapses past ~5% uncorrected, ~10% with
        ///     correction.
        ///   - Lipponen & Tarvainen 2019 (Front Physiol) — Kubios's
        ///     adaptive correction stays accurate to ~8-10% beat-loss.
        ///   - Citi et al. 2012 (Front Physiol) — point-process methods
        ///     hold up to ~10%.
        ///   - Berntson et al. 1997 (Psychophysiology) — degradation
        ///     begins at ~5% even with correction.
        ///
        /// We prefer windows below this strict bound.
        /// Most overnight sessions have plenty of <10% windows, so the
        /// stricter cutoff just routes around the noisier slices.
        var maxArtifactRateStrict: Double = 0.10
        /// **Fallback** maximum artifact rate. When the strict pass
        /// yields no organized-recovery window (genuinely noisy
        /// strap night — strap shifted, lots of motion, electrode
        /// dried out), we relax to 15% so the user gets *some* result
        /// rather than nil. The HRVDetailV2View artifact banner
        /// surfaces the actual rate so the user knows the reading is
        /// degraded, but only when the strict pass failed AND we used
        /// a fallback window above 10%.
        var maxArtifactRate: Double = 0.15
        /// Minimum clean beats required for analysis (300 = 75% of 400).
        /// The ectopic gate that decides which beats are clean is
        /// `TimeDomainAnalyzer.ectopicKeepMask` (20% from a 10-beat local
        /// median, `HRVThresholds.ectopicThresholdPercent`), shared with the
        /// reported RMSSD so the two cannot drift apart.
        var minCleanBeats: Int = 300

        // MARK: - Temporal Representativeness Constraints

        /// Minimum relative position within sleep episode (0.0 = sleep start, 1.0 = wake)
        /// Windows before this threshold are excluded to avoid early-night NREM spikes
        var minRelativePosition: Double = 0.30
        /// Maximum relative position within sleep episode
        /// Windows after this threshold are excluded to avoid late-night REM/arousal periods
        var maxRelativePosition: Double = 0.70
        /// Whether to enforce temporal position constraints
        /// When true, windows outside the allowed band are excluded even if physiologically valid
        var enforceTemporalConstraints: Bool = true

        // MARK: - Stability Weighting

        /// Weight given to HR stability when scoring windows (0 = ignore stability, higher = more weight)
        /// At 10.0: a window with 10% CV has ~50% penalty vs a perfectly stable window
        /// This ensures we select sustained recovery, not transient peaks
        var stabilityWeight: Double = 10.0

        // MARK: - Spike Filtering

        /// Ratio at which a window's RMSSD must exceed BOTH neighbors to
        /// be classified as an isolated spike and rejected by
        /// `filterIsolatedSpikes`. 1.50 = ≥150% of neighbour RMSSD.
        /// A named constant rather than an inline literal so the
        /// scoring decision is visible to tests and tunable per call.
        var isolatedSpikeRatio: Double = 1.50

        static let `default` = Config()
    }

    // MARK: - Main Window Selection

    func findBestWindow(
        in series: RRSeries,
        flags: [ArtifactFlags],
        sleepStartMs: Int64? = nil,
        wakeTimeMs: Int64? = nil,
        ranking: Tier1Ranking? = nil
    ) -> RecoveryWindow? {
        // Clear any zones from a previous call — avoids stale data bleeding
        // into this result if we bail out early or find no organized windows.
        lastOrganizedZones = []
        guard let (boundaries, band) = searchBand(
            points: series.points, sleepStartMs: sleepStartMs, wakeTimeMs: wakeTimeMs, verbose: true
        ) else { return nil }
        let allWindows = scanBandWithArtifactFallback(
            series: series, flags: flags, band: band, boundaries: boundaries, requireOrganized: true
        )
        guard !allWindows.isEmpty else { return nil }
        return selectOrganizedWindow(from: allWindows, ranking: ranking)
    }

    /// Below this the night is too short for a 30-70% band to mean anything.
    private static let minRequiredBeats = 120

    /// Resolves the night's boundaries and the slice of it worth searching.
    /// Nil means there is nothing to search. `verbose` also logs the resolved
    /// boundaries and the band (the organized-window search); the peak-metric
    /// search logs its own band summary instead.
    func searchBand(
        points: [RRPoint],
        sleepStartMs: Int64?,
        wakeTimeMs: Int64?,
        verbose: Bool
    ) -> (SleepBoundaries, SearchBand)? {
        guard points.count >= Self.minRequiredBeats else {
            debugLog("[WindowSelector] Insufficient beats: \(points.count) < \(Self.minRequiredBeats)")
            return nil
        }
        guard let boundaries = resolveSleepBoundaries(
            points: points, sleepStartMs: sleepStartMs, wakeTimeMs: wakeTimeMs
        ) else {
            debugLog("[WindowSelector] No points in series")
            return nil
        }
        if verbose { logBoundaryResolution(sleepStartMs: sleepStartMs, wakeTimeMs: wakeTimeMs, boundaries: boundaries) }
        guard let band = findSearchBand(points: points, boundaries: boundaries) else {
            debugLog("[WindowSelector] Could not find valid indices in temporal band")
            return nil
        }
        if verbose { logSearchBandDetails(band: band, boundaries: boundaries, points: points) }
        return (boundaries, band)
    }

    /// STEP 1: build all windows within the 30-70% band.
    ///
    /// **Two-pass artifact filter.** The literature
    /// converges on 10% as the upper bound for reliable HRV under adaptive
    /// correction (Plews 2013, Lipponen & Tarvainen 2019, Citi 2012). Most
    /// overnight sessions have plenty of <10% windows even when noisier slices
    /// exist — we'd rather route around the noise than choose a 14% window and
    /// warn the user to "redo the reading."
    ///
    /// Pass 1 (strict, <=10%) is preferred. Pass 2 (permissive, <=15%) is a
    /// fallback for genuinely noisy nights (strap shifted, loose electrode)
    /// where the relaxed-then-flagged result still beats no result at all. It
    /// runs when the strict pass yields no organized window
    /// (`requireOrganized`, the recovery search) or no window at all (the
    /// peak-metric search, which does not filter on organization). The
    /// permissive grid accepts every window the strict one did, so falling
    /// back only adds the 10-15% windows.
    func scanBandWithArtifactFallback(
        series: RRSeries,
        flags: [ArtifactFlags],
        band: SearchBand,
        boundaries: SleepBoundaries,
        requireOrganized: Bool
    ) -> [ScoredRecoveryBlock] {
        let strict = scanWindowsInBand(
            series: series, flags: flags, band: band, boundaries: boundaries,
            artifactRateLimit: config.maxArtifactRateStrict
        )
        let strictSuffices = requireOrganized ? strict.contains(where: \.isOrganizedRecovery) : !strict.isEmpty
        guard !strictSuffices else { return strict }
        let permissive = scanWindowsInBand(
            series: series, flags: flags, band: band, boundaries: boundaries,
            artifactRateLimit: config.maxArtifactRate
        )
        let wanted = requireOrganized ? "organized windows" : "windows"
        debugLog(permissive.isEmpty
            ? "[WindowSelector] No valid windows found in 30-70% band even at 15% permissive cutoff"
            : "[WindowSelector] Strict 10% pass yielded no \(wanted) — fell back to 15% permissive pass (this night is genuinely noisy)")
        return permissive
    }

    /// STEP 2: an organized-looking window no neighbour supports is noise.
    private func withoutIsolatedSpikes(_ allWindows: [ScoredRecoveryBlock]) -> [ScoredRecoveryBlock] {
        // STEP 2: Filter isolated spikes (single pass)
        debugLog("[WindowSelector] STEP 2: Filtering isolated spikes (temporal discontinuity)...")
        let (filteredWindows, rejectedCount) = filterIsolatedSpikes(allWindows)
        debugLog("[WindowSelector] \(filteredWindows.count) valid windows (\(rejectedCount) isolated spikes filtered)")
        if rejectedCount > 0 {
            debugLog("[WindowSelector] Rejected \(rejectedCount) isolated spikes (temporal discontinuity)")
        }
        return filteredWindows
    }

    /// STEPS 3-4: keep the organized windows and build a recovery window from
    /// what survives. The spike filter never rejects the first or last window,
    /// so a non-empty input leaves a non-empty candidate list.
    private func selectOrganizedWindow(
        from allWindows: [ScoredRecoveryBlock],
        ranking: Tier1Ranking?
    ) -> RecoveryWindow? {
        let filteredWindows = withoutIsolatedSpikes(allWindows)
        // STEP 3: Classify and select best organized window
        let organizedWindows = filteredWindows.filter(\.isOrganizedRecovery)
        let highVariabilityCount = filteredWindows.count - organizedWindows.count
        debugLog("[WindowSelector] Found \(organizedWindows.count) organized windows, \(highVariabilityCount) high-variability windows")

        captureOrganizedZones(organizedWindows)

        guard !organizedWindows.isEmpty else {
            debugLog("[WindowSelector] STEP 4: NO ORGANIZED WINDOWS - No consolidated recovery detected")
            debugLog("[WindowSelector] High-variability windows exist but none classified as organized")
            debugLog("[WindowSelector] Returning nil - peak capacity will be captured separately")
            return nil
        }
        return buildRecoveryWindow(from: organizedWindows, ranking: ranking)
    }

    /// Merge adjacent/overlapping organized windows into contiguous ranges for
    /// the chart overlay.
    private func captureOrganizedZones(_ organizedWindows: [ScoredRecoveryBlock]) {
        lastOrganizedZones = Self.mergeAdjacentZones(
            organizedWindows.map { HRVAnalysisResult.TimeRange(startMs: $0.startMs, endMs: $0.endMs) }
        )
    }

    /// Logs the boundaries as `resolveSleepBoundaries` resolved them — after
    /// the wall-clock translation — so the logged decision is the one used.
    func logBoundaryResolution(sleepStartMs: Int64?, wakeTimeMs: Int64?, boundaries: SleepBoundaries) {
        let startMin = boundaries.minutesIntoRecording(boundaries.actualSleepStartMs)
        if sleepStartMs != nil {
            debugLog("[WindowSelector] Sleep started \(startMin) min into the recording (pre-sleep excluded)")
        } else {
            debugLog("[WindowSelector] No HealthKit sleep start, using recording start")
        }
        if wakeTimeMs == nil {
            debugLog("[WindowSelector] No HealthKit wake time, using recording end")
        } else if boundaries.actualSleepEndMs < boundaries.recordingEndMs {
            debugLog("[WindowSelector] Using HealthKit wake time: \(boundaries.minutesIntoRecording(boundaries.actualSleepEndMs)) min into the recording")
        } else {
            debugLog("[WindowSelector] Wake time is past the recording or not after sleep start, using recording end")
        }
        debugLog("[WindowSelector] ========== WINDOW SELECTION DEBUG ==========")
        debugLog("[WindowSelector] Recording: 0 to \(formatTime(boundaries.recordingDurationMs)) (\(boundaries.recordingDurationMs / 60000) min)")
        debugLog("[WindowSelector] Actual sleep: \(startMin) min to \(boundaries.minutesIntoRecording(boundaries.actualSleepEndMs)) min (duration: \(boundaries.actualSleepDurationMs / 60000) min)")
    }

    func logSearchBandDetails(band: SearchBand, boundaries: SleepBoundaries, points: [RRPoint]) {
        let limitEarlyMs = boundaries.actualSleepStartMs + Int64(Double(boundaries.actualSleepDurationMs) * config.minRelativePosition)
        let limitLateMs = boundaries.actualSleepStartMs + Int64(Double(boundaries.actualSleepDurationMs) * config.maxRelativePosition)
        debugLog("[WindowSelector] 30-70% band of sleep: \(boundaries.minutesIntoRecording(limitEarlyMs)) min to \(boundaries.minutesIntoRecording(limitLateMs)) min (recording-relative)")
        debugLog("[WindowSelector] Effective search range: \(boundaries.minutesIntoRecording(band.effectiveLimitEarlyMs)) min to \(boundaries.minutesIntoRecording(band.effectiveLimitLateMs)) min (clamped to recording)")

        let (adaptiveWindowSize, _) = computeAdaptiveWindowSize(beatsAvailable: band.beatsInBand)
        let bandDurationMs = band.effectiveLimitLateMs - band.effectiveLimitEarlyMs
        let bandDurationMinutes = Double(bandDurationMs) / 60000.0
        let averageBPM = bandDurationMinutes > 0 ? Double(band.beatsInBand) / bandDurationMinutes : 60.0
        debugLog("[WindowSelector] STEP 1: Building all windows in 30-70% band...")
        debugLog("[WindowSelector] Band indices: \(band.startIdx) to \(band.endExclusive - 1) (of \(points.count) total points)")
        debugLog("[WindowSelector] Band timestamps: \(points[band.startIdx].t_ms / 60000) min to \(points[band.endExclusive - 1].t_ms / 60000) min")
        debugLog("[WindowSelector] Band: \(String(format: "%.1f", bandDurationMinutes)) min, \(band.beatsInBand) beats")
        debugLog("[WindowSelector] Window size: \(adaptiveWindowSize) beats (~\(String(format: "%.1f", Double(adaptiveWindowSize) / averageBPM)) min)")
    }

    func scanWindowsInBand(
        series: RRSeries, flags: [ArtifactFlags],
        band: SearchBand, boundaries: SleepBoundaries,
        artifactRateLimit: Double? = nil
    ) -> [ScoredRecoveryBlock] {
        let (adaptiveWindowSize, stepSize) = computeAdaptiveWindowSize(beatsAvailable: band.beatsInBand)
        return scanWindows(
            series: series, flags: flags,
            grid: ScanGrid(
                bandStart: band.startIdx, bandEnd: band.endExclusive,
                windowSize: adaptiveWindowSize, stepSize: stepSize
            ),
            sessionStartMs: boundaries.actualSleepStartMs,
            sessionEndMs: boundaries.actualSleepEndMs,
            artifactRateLimit: artifactRateLimit
        )
    }

    /// Select best organized window and build the final RecoveryWindow result.
    ///
    /// When `ranking` is provided, each organized window is scored with
    /// `RecoveryScoreCalculator.calculateTier1`, against the night's baseline
    /// and dated to the night as its score is, and the highest-scoring window
    /// is selected. A "highest RMSSD wins" heuristic picks windows that the
    /// scorer then plateaus (e.g., RMSSD 53 scoring 80 vs. RMSSD 45 scoring
    /// 85 on the same session — the plateau mapping at z > +0.5 makes
    /// above-baseline RMSSD non-monotonic).
    ///
    /// When `ranking` is nil (e.g., first session, baseline not yet built), we
    /// fall back to RMSSD ranking.
    func buildRecoveryWindow(
        from organizedWindows: [ScoredRecoveryBlock],
        ranking: Tier1Ranking? = nil
    ) -> RecoveryWindow? {
        let sortedOrganized = ranking.map { rankByTier1Score(organizedWindows, ranking: $0) }
            ?? rankByRMSSD(organizedWindows)
        guard let finalBlock = sortedOrganized.first else { return nil }
        debugLog("[WindowSelector] STEP 4: Selected from \(organizedWindows.count) ORGANIZED windows")
        return recoveryWindow(from: finalBlock)
    }

    /// Ranks by Tier 1 recovery score, then RMSSD, then position — so two
    /// windows that score identically resolve deterministically.
    private func rankByTier1Score(
        _ organizedWindows: [ScoredRecoveryBlock],
        ranking: Tier1Ranking
    ) -> [ScoredRecoveryBlock] {
        let scored: [(block: ScoredRecoveryBlock, score: Double)] = organizedWindows.map { block in
            let score = RecoveryScoreCalculator.calculateTier1(
                rmssd: block.rmssd, meanHR: block.meanHR, dfaAlpha1: block.dfaAlpha1,
                baselineStats: ranking.baselineStats, readiness: nil, referenceDate: ranking.referenceDate
            )
            return (block, score)
        }
        logWindowRanking(scored, count: organizedWindows.count)
        return scored.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.block.rmssd != b.block.rmssd { return a.block.rmssd > b.block.rmssd }
            return a.block.relativePosition > b.block.relativePosition
        }.map(\.block)
    }

    /// One multi-line entry so the whole ranking lands in the log atomically —
    /// a previous per-iteration debugLog with String(format:) and %@ for
    /// optional Swift strings was dropping lines silently on some builds.
    ///
    /// When users report "auto picked the wrong window", this trace shows
    /// which window ranked where, by its place in the night. The scores and
    /// metrics are health values, so they are redacted here as
    /// `logSelectedWindow` redacts them: the log is user-exportable.
    private func logWindowRanking(_ scored: [(block: ScoredRecoveryBlock, score: Double)], count: Int) {
        let sortedScored = scored.sorted { $0.score > $1.score }
        var lines: [String] = []
        lines.append("[WindowRank] Ranking \(count) organized windows by Tier 1 score (values redacted):")
        for (idx, entry) in sortedScored.enumerated() {
            let pos = String(format: "%.0f", entry.block.relativePosition * 100)
            let minute = Int(entry.block.startMs / 60000)
            lines.append("[WindowRank] #\(idx + 1) pos=\(pos)% @\(minute)min")
        }
        lines.append("[WindowRank] NOTE: Tier 1 above excludes ANS balance (pns-sns); composite may shift ±3 to ±6.")
        debugLog(lines.joined(separator: "\n"))
    }

    private func rankByRMSSD(_ organizedWindows: [ScoredRecoveryBlock]) -> [ScoredRecoveryBlock] {
        let sortedOrganized = organizedWindows.sorted { w1, w2 in
            if w1.rmssd != w2.rmssd { return w1.rmssd > w2.rmssd }
            return w1.relativePosition > w2.relativePosition
        }
        debugLog("[WindowSelector] No baseline — falling back to RMSSD ranking")
        return sortedOrganized
    }

    /// Consolidated = `ScoredRecoveryBlock.isConsolidatedRecovery` (organized
    /// AND HR CV under the unstable threshold). Every candidate already
    /// survived the spike filter; without a per-window LF/HF (production) an
    /// organized block is always HR-stable too.
    private func recoveryWindow(from finalBlock: ScoredRecoveryBlock) -> RecoveryWindow {
        let isConsolidated = finalBlock.isConsolidatedRecovery
        logSelectedWindow(
            finalBlock: finalBlock,
            positionPercent: Int(finalBlock.relativePosition * 100),
            isConsolidated: isConsolidated
        )
        return RecoveryWindow(
            startIndex: finalBlock.startIndex, endIndex: finalBlock.endIndex,
            startMs: finalBlock.startMs, endMs: finalBlock.endMs,
            beatCount: finalBlock.endIndex - finalBlock.startIndex,
            nnCount: finalBlock.cleanBeatCount,
            qualityScore: finalBlock.rmssd / 100.0, artifactRate: finalBlock.artifactRate,
            meanHR: finalBlock.meanHR, hrStability: finalBlock.hrCV,
            selectionReason: selectionReason(for: finalBlock),
            selection: Self.selection(.organizedRecovery, of: finalBlock, valueMs: finalBlock.rmssd),
            relativePosition: finalBlock.relativePosition,
            recoveryScore: finalBlock.recoveryScore(stabilityWeight: config.stabilityWeight), isConsolidated: isConsolidated,
            dfaAlpha1: finalBlock.dfaAlpha1, lfHfRatio: finalBlock.lfHfRatio,
            isOrganizedRecovery: true, windowClassification: finalBlock.classification
        )
    }

    /// The human-readable "why this window" line stored on the result.
    private func selectionReason(for finalBlock: ScoredRecoveryBlock) -> String {
        let alpha1Str = finalBlock.dfaAlpha1.map { String(format: "%.2f", $0) } ?? "N/A"
        let cvPercent = finalBlock.hrCV * 100
        let positionPercent = Int(finalBlock.relativePosition * 100)
        let reason = "Organized Recovery (RMSSD \(String(format: "%.1f", finalBlock.rmssd)) ms, α1=\(alpha1Str), CV \(String(format: "%.1f", cvPercent))%) at \(positionPercent)%"
        return reason
    }

    func logSelectedWindow(finalBlock: ScoredRecoveryBlock, positionPercent: Int, isConsolidated: Bool) {
        let minPos = Int(config.minRelativePosition * 100)
        let maxPos = Int(config.maxRelativePosition * 100)
        if positionPercent < minPos || positionPercent > maxPos {
            debugLog("[WindowSelector] WARNING: Selected window at \(positionPercent)% is outside \(minPos)-\(maxPos)% band!", level: .warning)
            debugLog("[WindowSelector] Window timestamps: \(finalBlock.startMs / 60000) min to \(finalBlock.endMs / 60000) min")
        }
        debugLog("[WindowSelector] ========== CONSOLIDATED RECOVERY DETECTED ==========")
        debugLog("[WindowSelector] Classification: Organized Recovery")
        debugLog("[WindowSelector] Position: \(positionPercent)%")
        debugLog("[WindowSelector] RMSSD: [redacted]")
        debugLog("[WindowSelector] DFA α1: [redacted]")
        debugLog("[WindowSelector] HR CV: [redacted]")
        debugLog("[WindowSelector] Recovery score: [redacted]")
        debugLog("[WindowSelector] Mean HR: [redacted]")
        debugLog("[WindowSelector] Consolidated: \(isConsolidated)")
        debugLog("[WindowSelector] ====================================================")
    }

    /// Find best recovery window AND compute peak capacity (highest sustained HRV)
    /// These are INDEPENDENT assessments:
    /// - Recovery window: only exists if organized parasympathetic plateau occurred (readiness)
    /// - Peak capacity: highest sustained HRV regardless of organization (physiological ceiling)
    ///
    /// Merge overlapping or adjacent time ranges into contiguous zones.
    /// Adjacent = endMs of one ≥ startMs of the next (windows that touch or overlap).
    static func mergeAdjacentZones(_ zones: [HRVAnalysisResult.TimeRange]) -> [HRVAnalysisResult.TimeRange] {
        guard !zones.isEmpty else { return [] }
        let sorted = zones.sorted { $0.startMs < $1.startMs }
        var merged: [HRVAnalysisResult.TimeRange] = [sorted[0]]
        // `if let last = …` rather than `merged.last!`: merged is never empty
        // (init with sorted[0]), so the binding always succeeds.
        for zone in sorted.dropFirst() {
            if let last = merged.last, zone.startMs <= last.endMs {
                // Overlapping or touching — extend current zone
                _ = merged.removeLast()
                merged.append(HRVAnalysisResult.TimeRange(
                    startMs: last.startMs,
                    endMs: max(last.endMs, zone.endMs)
                ))
            } else {
                merged.append(zone)
            }
        }
        return merged
    }
}

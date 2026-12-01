import Charts
import SwiftUI

/// HRV detail. Kubios-grade depth organised so the
/// first-time tapper sees a clean hero + interpretation, while the power
/// user can drill into Time/Frequency/Nonlinear/ANS/Quality grids inside
/// the EngineRoomDisclosure.
///
/// Layout (top to bottom):
///   1. Title "HRV"
///   2. Hero — RMSSD value, verdict pill, one-sentence interpretation
///   3. Min/Avg/Max/SDNN strip (4-up)
///   4. Autonomic Capacity card — peak RMSSD/SDNN/window HR
///   5. Trend Analysis — RMSSD vs the recovery baseline the hero uses, the
///      other rows vs the 30-day average of reliable overnight readings
///   6. HRV waveform chart (RR intervals)
///   7. Poincaré plot
///   8. EngineRoomDisclosure with five tabbed metric grids
///
/// Edge cases:
///   - Reading too short for Frequency Domain (under ~60 clean beats) → the
///     tab stays enabled and explains why it is empty
///   - High artifact rate (> 10%) → caution banner
struct HRVDetailV2View: View {
    @Environment(\.dependencies) var dependencies
    // MARK: - Dynamic Type
    //
    // These replace hard-coded `.font(.system(size: N))`
    // literals, which do not respond to the user's text-size setting at all.
    // The app's semantic styles (`.body`, `.caption`, …) DO scale, so at AX5 the
    // surrounding text grows while literals stay put — breaking layout and
    // leaving the largest figures on screen at their smallest size for exactly
    // the users who enlarged their text.
    //
    // `@ScaledMetric(relativeTo:)` is the mechanism SwiftUI provides: there is no
    // `Font.system(size:relativeTo:)` overload. Each literal is bound to the text
    // style whose default size is nearest, so the default-setting appearance is
    // unchanged. Same pattern as DashboardV2View.
    @ScaledMetric(relativeTo: .caption2) var dt11: CGFloat = 11
    @ScaledMetric(relativeTo: .caption) var dt12: CGFloat = 12
    @ScaledMetric(relativeTo: .footnote) var dt13: CGFloat = 13
    @ScaledMetric(relativeTo: .footnote) var dt14: CGFloat = 14
    @ScaledMetric(relativeTo: .callout) var dt16: CGFloat = 16
    @ScaledMetric(relativeTo: .body) var dt18: CGFloat = 18
    @ScaledMetric(relativeTo: .title3) var dt20: CGFloat = 20
    @ScaledMetric(relativeTo: .largeTitle) var dt36: CGFloat = 36
    @ScaledMetric(relativeTo: .largeTitle) var dt56: CGFloat = 56

    let session: HRVSession
    let result: HRVAnalysisResult
    let recentSessions: [HRVSession]
    let baselineStats: BaselineTracker.RecoveryBaselineStats?

    @Environment(RRCollector.self) private var collector
    @State var engineRoomTab: EngineTab = .timeDomain
    /// Info sheet keyed on the metric label that
    /// was tapped (RMSSD, SDNN, pNN50, etc.). Looks up the matching
    /// glossary entry and renders the explanation.
    @State var infoSheetMetric: String?
    /// Compare to history sheet, fired on long-press
    /// of any metric tile. Renders a 30-day series of that metric
    /// with the user's recent baseline overlaid.
    @State var compareSheetMetric: String?
    /// Full RR series re-loaded from disk on appear. Dashboard pushes a
    /// lightweight session whose `rrSeries` is stripped (the
    /// `retrieveLightweightOrLog` skip flag) — without this re-load the
    /// HRV waveform + Poincaré charts can never render.
    /// Same approach as RecoveryScoreDetailView.
    @State private var fullRRSeries: RRSeries?
    /// Explicit "load is complete" flag so
    /// the Poincaré / HRV-waveform empty-state copy can distinguish
    /// "still loading" from "loaded, but the session has no rrSeries".
    /// Using `fullRRSeries == nil && session.rrSeries == nil`
    /// as the loading proxy spins forever on legacy sessions where
    /// the load completed but found nothing on disk.
    @State var rrLoadCompleted: Bool = false
    /// The waveform chart's sampled beats, built once per series load.
    @State var rrPlotPoints: [RRPlotPoint] = []

    /// The Beat Consistency priors are loaded ONCE, off the main thread, in
    /// `.task` (after the rrSeries load) and scored into
    /// `beatConsistencyComputed`; this flag says that load has finished.
    @State var baselineLoadCompleted: Bool = false

    /// The 30-day reliable-overnight averages the trend rows compare
    /// against, loaded from the whole archive index in `.task`. Nil while
    /// loading.
    @State var trendAverages: TrendAverages?

    /// The scored Beat Consistency result, computed once
    /// per session-view-open in the `.task(id: session.id)` block (right
    /// after the priors resolve) and stored here. A computed property
    /// would re-run `BeatConsistency.score`
    /// over the FULL night of RR data on every body evaluation — every
    /// scrub tick, sheet present/dismiss, and tab switch repeating the
    /// whole windowed feature pass. Stored, body evals are a plain state
    /// read. Same inputs (effectiveRRSeries / artifactFlags / sleep
    /// bounds / priors baseline) → identical NightlyResult.
    @State var beatConsistencyComputed: BeatConsistency.NightlyResult?

    var effectiveRRSeries: RRSeries? {
        fullRRSeries ?? session.rrSeries
    }

    enum EngineTab: String, CaseIterable {
        case timeDomain = "Time"
        case frequency = "Frequency"
        case nonlinear = "Nonlinear"
        case ans = "ANS"
        case quality = "Quality"

        var localizedName: String {
            let bundle = LanguageManager.appBundle
            return switch self {
            case .timeDomain: String(localized: "Time", bundle: bundle)
            case .frequency: String(localized: "Frequency", bundle: bundle)
            case .nonlinear: String(localized: "Nonlinear", bundle: bundle)
            case .ans: String(localized: "ANS", bundle: bundle)
            case .quality: String(localized: "Quality", bundle: bundle)
            }
        }
    }

    private var rmssd: Double { result.timeDomain.rmssd }
    private var verdict: HRVVerdict { HRVVerdict.from(rmssd: rmssd, mean: baselineStats?.lnRmssdMean, sd: baselineStats?.lnRmssdSD) }

    enum HRVVerdict {
        case excellent, good, fair, low

        var word: String {
            switch self {
            case .excellent: String(localized: "Excellent", bundle: LanguageManager.appBundle)
            case .good: String(localized: "Good", bundle: LanguageManager.appBundle)
            case .fair: String(localized: "Fair", bundle: LanguageManager.appBundle)
            case .low: String(localized: "Low", bundle: LanguageManager.appBundle)
            }
        }

        @MainActor var color: Color {
            switch self {
            case .excellent: AppTheme.wongOptimal
            case .good: AppTheme.wongGood
            case .fair: AppTheme.wongCaution
            case .low: AppTheme.wongAttention
            }
        }

        /// For the pill's word; `color` stays on its fill.
        @MainActor var textColor: Color {
            switch self {
            case .excellent: AppTheme.wongOptimalText
            case .good: AppTheme.wongGoodText
            case .fair: AppTheme.wongCautionText
            case .low: AppTheme.wongAttentionText
            }
        }

        /// The score's own band (`RecoveryScoreCalculator.hrvBaselineBand`)
        /// on ln(RMSSD) against the personal baseline mean+SD: above reads
        /// "excellent", within (the Smallest-Worthwhile-Change deadband, so a
        /// night at baseline) "good", below "fair", and below
        /// `hrvWellBelowBaselineZ` "low". Not a percentage of a LOGARITHM,
        /// which shrinks real deviations, worse for higher-HRV users.
        static func from(rmssd: Double, mean: Double?, sd: Double?) -> HRVVerdict {
            if let mean, let sd,
               let z = RecoveryScoreCalculator.hrvBaselineZ(rmssd: max(1, rmssd), lnMean: mean, lnSD: sd),
               let band = RecoveryScoreCalculator.hrvBaselineBand(z: z) {
                return verdict(band: band, z: z)
            }
            // No baseline SD yet: the absolute-RMSSD fallback.
            if rmssd >= 60 { return .excellent }
            if rmssd >= 45 { return .good }
            if rmssd >= 30 { return .fair }
            return .low
        }

        private static func verdict(band: HRVBaselineBand, z: Double) -> HRVVerdict {
            switch band {
            case .above: .excellent
            case .within: .good
            case .below: z >= RecoveryScoreCalculator.hrvWellBelowBaselineZ ? .fair : .low
            }
        }
    }

    var body: some View {
        ScrollView {
            detailStack
                .padding(.horizontal, 18)
                .padding(.vertical, 18)
        }
        .background(AppTheme.background.ignoresSafeArea())
        .navigationTitle(Text(String(localized: "HRV", bundle: LanguageManager.appBundle)))
        .navigationBarTitleDisplayMode(.inline)
        // Metric ⓘ → Metric Guide article sheet.
        .sheet(isPresented: infoSheetBinding) { metricInfoSheet }
        // Long-press metric → Compare to history sheet.
        .sheet(isPresented: compareSheetBinding) { metricCompareSheet }
        .task(id: session.id) { await loadDetail() }
    }

    private var detailStack: some View {
        VStack(alignment: .leading, spacing: 22) {
            artifactBannerIfNeeded
            heroSection
            minAvgMaxStrip
            autonomicCapacityCard
            trendAnalysisSection
            hrvWaveformChart
            poincareChart
            beatConsistencySectionIfEnabled
            engineRoomSection
        }
    }

    /// The banner only fires when the analyzer had to fall
    /// back past the strict 10% literature-backed cutoff (Plews 2013, Lipponen
    /// 2019, Citi 2012). Below 10% the result is reliable and shouldn't be
    /// flagged; between 10–15% it's the fallback path — analysis still ran, but
    /// the user should know quality was limited.
    @ViewBuilder
    private var artifactBannerIfNeeded: some View {
        if result.artifactPercentage > 10 { artifactBanner }
    }

    /// App Store 1.4.1 posture: a rhythm-adjacent surface behind a
    /// kill switch (default ON); see FeatureFlags.Key.
    @ViewBuilder
    private var beatConsistencySectionIfEnabled: some View {
        if dependencies.app.featureFlags.value(for: .beatConsistencyCardEnabled) {
            beatConsistencySection
        }
    }

    private var infoSheetBinding: Binding<Bool> {
        Binding(
            get: { infoSheetMetric != nil },
            set: { if !$0 { infoSheetMetric = nil } }
        )
    }

    @ViewBuilder
    private var metricInfoSheet: some View {
        if let label = infoSheetMetric {
            MetricInfoSheet(metricLabel: label)
        }
    }

    private var compareSheetBinding: Binding<Bool> {
        Binding(
            get: { compareSheetMetric != nil },
            set: { if !$0 { compareSheetMetric = nil } }
        )
    }

    @ViewBuilder
    private var metricCompareSheet: some View {
        if let label = compareSheetMetric {
            MetricCompareToHistorySheet(
                metricLabel: label,
                archive: collector.archive
            )
        }
    }

    /// Reset on session change — switching sessions in-place would otherwise
    /// keep the old session's "completed" flag.
    private func loadDetail() async {
        rrLoadCompleted = false
        baselineLoadCompleted = false
        beatConsistencyComputed = nil
        fullRRSeries = nil
        rrPlotPoints = []
        trendAverages = nil
        await loadRRSeries()
        // Honor cancellation — if the user backed out, don't spend seconds
        // walking 17 priors for a dead view.
        if Task.isCancelled { return }
        await loadTrendAverages()
        if Task.isCancelled { return }
        await loadBeatConsistencyBaseline()
    }

    /// Serial, not parallel, on purpose.
    /// An `async let rrSeriesLoad` + concurrent Task.detached
    /// priors would both contend for the SessionArchive lock
    /// simultaneously: 18 full retrieves (1 for current session
    /// + 17 priors) × SHA256 + decrypt + JSON decode each. When
    /// the user backs out and re-enters mid-load, a SECOND
    /// `.task` fires and adds ANOTHER 18 retrieves to the
    /// contention pile, and the detached task can stick so BOTH
    /// spinners hang forever ("Loading overnight beats..." /
    /// "Loading raw RR samples...").
    ///
    /// The rrSeries chart loads first (one
    /// archive read), THEN priors walk in a regular Task (not
    /// detached) so SwiftUI's `.task` cancellation actually
    /// tears it down when the user backs out. `Task.isCancelled`
    /// checks inside the priors loop bail early instead of
    /// running all 17 retrieves for a view that's gone.
    ///
    /// Trade-off: total latency is the sum (rrSeries + priors) instead of
    /// max. A few hundred ms slower in the best case, but it actually FINISHES.
    ///
    /// A load superseded by a newer session (`.task(id:)` cancels it) writes
    /// nothing, so a late read of the previous night never lands under the
    /// new night's header.
    private func loadRRSeries() async {
        let full = await collector.retrieveFullSessionAsync(session.id)
        guard !Task.isCancelled else { return }
        if let series = full?.rrSeries, !series.points.isEmpty {
            fullRRSeries = series
        }
        rrPlotPoints = Self.sampledRRPoints(effectiveRRSeries)
        // Set BEFORE the priors walk so the rrSeries chart's empty-state copy can
        // flip even if the priors work is still running (chart and Beat
        // Consistency are independent surfaces).
        rrLoadCompleted = true
    }

    /// The walk lives in the cache singleton, not here. Owning it
    /// there makes it (a) deduped — only ONE walk runs, so re-entrant opens can't
    /// deadlock concurrent archive reads, (b) persisted incrementally — each
    /// night is written to disk the moment it is computed, and (c)
    /// lifecycle-independent — it finishes even if THIS view is torn down
    /// mid-CloudKit-sync. An in-view `withTaskCancellationHandler` would kill
    /// the walk on every teardown before it could store, so it would never
    /// finish.
    private func loadBeatConsistencyBaseline() async {
        let archive = collector.archive
        let priorIds = overnightPriorIds(archive: archive)
        var cache: BeatConsistencyPriorsCache { dependencies.analysis.beatConsistencyPriorsCache }
        cache.startWarm(priorIds, archive: archive)
        let resolved = await waitForPriors(priorIds, cache: cache)
        guard !Task.isCancelled else { return }
        beatConsistencyComputed = await scoreNight(priors: resolved)
        baselineLoadCompleted = true
    }

    /// Pull priors from the FULL archive index (overnight only), NOT
    /// the dashboard's mixed 35-recent slice. A workout-heavy user's recent list
    /// can hold < 14 overnight nights, which pegs the baseline at "Calibrating"
    /// forever. The in-memory index carries sessionType + date for every session.
    ///
    /// `entries` (a lock-safe snapshot, already sorted newest-first),
    /// not the raw `index` array. Reading `index` unlocked from this background
    /// task races the deferred migrations that rewrite it under the lock (launch
    /// +4 s and after every CloudKit pull) — a concurrent read during mutation of
    /// a CoW array is undefined behaviour.
    private func overnightPriorIds(archive: SessionArchive) -> [UUID] {
        Array(
            archive.store.entries
                .filter { $0.sessionType == .overnight && $0.sessionId != session.id }
                .prefix(28)
                .map(\.sessionId)
        )
    }

    /// Poll until enough nights are cached to score (14), or the walk finishes,
    /// or ~20 s elapse — then render whatever we have. We never block
    /// indefinitely: the card ALWAYS resolves (to a score if ≥14 nights are
    /// ready, else the honest "Calibrating — N of 14"). The walk keeps filling
    /// the rest in the background and persists it, so the next open reads
    /// straight from disk and is instant.
    private func waitForPriors(
        _ priorIds: [UUID],
        cache: BeatConsistencyPriorsCache
    ) async -> [BeatConsistency.Features] {
        let needed = min(BeatConsistency.Config.default.minNightsForLowConfidence, priorIds.count)
        var cachedCount = priorIds.reduce(0) { $0 + (cache.features(for: $1) != nil ? 1 : 0) }
        var waitedTicks = 0
        while cachedCount < needed, cache.isWarming, waitedTicks < 40 {
            await sleepQuietly(500_000_000, context: "waitedTicks")
            if Task.isCancelled { break }
            cachedCount = priorIds.reduce(0) { $0 + (cache.features(for: $1) != nil ? 1 : 0) }
            waitedTicks += 1
        }
        let resolved: [BeatConsistency.Features] = priorIds.compactMap { cache.features(for: $0) }
        debugLog("[BeatConsistency.priors] candidate=\(priorIds.count) cached=\(resolved.count) needed=\(needed) waitedTicks=\(waitedTicks) stillWarming=\(cache.isWarming)")
        return resolved
    }

    /// Scores the night against the priors' baseline off the main actor,
    /// here rather than in the `beatConsistencyResult` computed property
    /// (which would re-run the full-night pass per body eval). The caller
    /// stores the result BEFORE `baselineLoadCompleted` flips, so the card
    /// goes spinner → result with no empty-state flash in between.
    private func scoreNight(priors: [BeatConsistency.Features]) async -> BeatConsistency.NightlyResult? {
        guard let series = effectiveRRSeries, !series.points.isEmpty else { return nil }
        let rr = series.points
        let bcFlags = session.artifactFlags ?? []
        let sleep = BeatConsistency.sleepWindowOnBeatClock(
            sleepStartMs: session.sleepStartMs, sleepEndMs: session.sleepEndMs, series: series, sessionStart: session.startDate
        )
        let (sleepStart, sleepEnd) = (sleep.startMs, sleep.endMs)
        return await Task.detached(priority: .userInitiated) {
            let baseline = BeatConsistency.buildBaseline(priorNights: priors)
            return BeatConsistency.score(
                rr: rr,
                flags: bcFlags,
                sleepStartMs: sleepStart,
                sleepEndMs: sleepEnd,
                baseline: baseline
            )
        }.value
    }

    // MARK: - Hero

    private var heroSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            heroHeadlineRow
            Text(verbatim: heroSubtitle)
                .font(.system(size: dt14))
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(AppTheme.cardBackground)
        )
    }

    private var heroHeadlineRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: "\(Int(rmssd.rounded()))")
                .font(.system(size: dt56, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(AppTheme.textPrimary)
            Text(verbatim: "ms")
                .font(.system(size: dt18, weight: .medium))
                .foregroundStyle(AppTheme.textSecondary)
            Spacer()
            verdictPill
        }
    }

    private var verdictPill: some View {
        Text(verbatim: verdict.word)
            .font(.system(size: dt12, weight: .semibold))
            .foregroundStyle(verdict.textColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(verdict.color.opacity(0.15)))
    }

    /// Compares with the baseline only when the verdict does too (a baseline
    /// SD above zero); otherwise the verdict came from absolute thresholds and
    /// a "% above your baseline" line could contradict it.
    private var heroSubtitle: String {
        guard let mean = baselineStats?.lnRmssdMean, mean > 0,
              (baselineStats?.lnRmssdSD ?? 0) > 0 else {
            return String(localized: "Today's RMSSD. Higher values reflect parasympathetic dominance.", bundle: LanguageManager.appBundle)
        }
        // True fractional deviation from the geometric baseline exp(lnMean).
        // (Was `((lnRmssd - lnMean)/lnMean)*100` — a % of a logarithm, which
        // is dimensionless nonsense and understated the real gap.)
        let baselineRmssd = exp(mean)
        let pct = ((rmssd - baselineRmssd) / baselineRmssd) * 100
        let absPct = Int(abs(pct).rounded())
        switch verdict {
        case .excellent:
            return String(localized: "\(absPct)% above your baseline — strong parasympathetic tone.", bundle: LanguageManager.appBundle)
        case .good:
            return String(localized: "Within your usual range — stable nervous-system state.", bundle: LanguageManager.appBundle)
        case .fair:
            return String(localized: "\(absPct)% below your baseline — recovery is reduced today.", bundle: LanguageManager.appBundle)
        case .low:
            return String(localized: "Well below your baseline — body is asking for rest.", bundle: LanguageManager.appBundle)
        }
    }

    // MARK: - 4-up strip

    private var minAvgMaxStrip: some View {
        HStack(spacing: 8) {
            stripCell(label: result.markingEstimate(String(localized: "Min HR", bundle: LanguageManager.appBundle), for: .hrRange), value: String(Int(result.recordingMinHR.rounded())), unit: "bpm")
            stripCell(label: String(localized: "Avg HR", bundle: LanguageManager.appBundle), value: String(Int(result.recordingMeanHR.rounded())), unit: "bpm")
            stripCell(label: result.markingEstimate(String(localized: "Max HR", bundle: LanguageManager.appBundle), for: .hrRange), value: String(Int(result.recordingMaxHR.rounded())), unit: "bpm")
            stripCell(label: result.markingEstimate("SDNN", for: .sdnn), value: String(Int(result.timeDomain.sdnn.rounded())), unit: "ms")
        }
    }

    private func stripCell(label: String, value: String, unit: String) -> some View {
        VStack(spacing: 4) {
            Text(verbatim: label)
                .font(.system(size: dt11, weight: .medium))
                .foregroundStyle(AppTheme.textTertiary)
                .textCase(.uppercase)
                .tracking(0.5)
            stripValue(value: value, unit: unit)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(AppTheme.cardBackground)
        )
    }

    private func stripValue(value: String, unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(verbatim: value)
                .font(.system(size: dt20, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(AppTheme.textPrimary)
            Text(verbatim: unit)
                .font(.system(size: dt11))
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    // MARK: - Autonomic Capacity

    @ViewBuilder
    private var autonomicCapacityCard: some View {
        if let peak = result.peakCapacity {
            autonomicCapacityBody(peak)
        }
    }

    private func autonomicCapacityBody(_ peak: PeakCapacity) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading(String(localized: "Autonomic capacity", bundle: LanguageManager.appBundle))
            capacityStatRow(peak)
            windowHRRow(peak)
            Text(String(
                localized: "Highest sustained HRV during sleep — your physiological ceiling, separate from readiness. Peak total power is the full ANS bandwidth; it tends to fall with accumulated load, short sleep, alcohol or stress, and sometimes illness.",
                bundle: LanguageManager.appBundle
            ))
                .font(.system(size: dt12))
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    private func capacityStatRow(_ peak: PeakCapacity) -> some View {
        HStack(spacing: 10) {
            capacityStat(label: String(localized: "Peak RMSSD", bundle: LanguageManager.appBundle), value: String(Int(peak.peakRMSSD.rounded())), unit: "ms")
            capacityStat(label: String(localized: "Peak SDNN", bundle: LanguageManager.appBundle), value: String(Int(peak.peakSDNN.rounded())), unit: "ms")
            thirdCapacityStat(peak)
        }
    }

    /// Peak total spectral power is computed by
    /// the analyzer and stored on `PeakCapacity`, and must be displayed:
    /// total power tracks the full ANS bandwidth (LF + HF + VLF) and falls early
    /// when the user is heading toward overtraining or illness — a useful
    /// early-warning signal. Surfaced alongside
    /// RMSSD / SDNN as the third capacity number, with window HR as the fallback
    /// when the spectral figure isn't available.
    @ViewBuilder
    private func thirdCapacityStat(_ peak: PeakCapacity) -> some View {
        if let totalPower = peak.peakTotalPower {
            capacityStat(
                label: String(localized: "Peak total power", bundle: LanguageManager.appBundle),
                value: String(Int(totalPower.rounded())),
                unit: "ms²"
            )
        } else if let hr = peak.windowMeanHR {
            capacityStat(label: String(localized: "Window HR", bundle: LanguageManager.appBundle), value: String(Int(hr.rounded())), unit: "bpm")
        }
    }

    /// A second row only when total power took the third slot above, so window
    /// HR still gets shown.
    @ViewBuilder
    private func windowHRRow(_ peak: PeakCapacity) -> some View {
        if peak.peakTotalPower != nil, let hr = peak.windowMeanHR {
            HStack(spacing: 10) {
                capacityStat(label: String(localized: "Window HR", bundle: LanguageManager.appBundle), value: String(Int(hr.rounded())), unit: "bpm")
                Spacer().frame(maxWidth: .infinity)
                Spacer().frame(maxWidth: .infinity)
            }
        }
    }

    private func capacityStat(label: String, value: String, unit: String) -> some View {
        VStack(spacing: 2) {
            Text(verbatim: label)
                .font(.system(size: dt11))
                .foregroundStyle(AppTheme.textTertiary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(verbatim: value)
                    .font(.system(size: dt18, weight: .semibold, design: .rounded))
                    .foregroundStyle(AppTheme.textPrimary)
                Text(verbatim: unit)
                    .font(.system(size: dt11))
                    .foregroundStyle(AppTheme.textTertiary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(AppTheme.cardBackground)
        )
    }
}

extension HRVDetailV2View {
    // MARK: - Trend Analysis

    private var trendAnalysisSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading(String(localized: "Trend analysis", bundle: LanguageManager.appBundle))
            trendAnalysisRows
        }
    }

    private var trendAnalysisRows: some View {
        VStack(spacing: 8) {
            coreTrendRows
            stressTrendRow
        }
    }

    @ViewBuilder
    private var coreTrendRows: some View {
        variabilityTrendRows
        trendRow(
            metric: String(localized: "Mean HR", bundle: LanguageManager.appBundle),
            today: result.timeDomain.meanHR,
            avg: trendAverages?.meanHR,
            unit: String(localized: "bpm", bundle: LanguageManager.appBundle),
            higherIsBetter: false
        )
    }

    @ViewBuilder
    private var variabilityTrendRows: some View {
        trendRow(
            metric: "RMSSD",
            today: result.timeDomain.rmssd,
            avg: rmssdComparison.avg,
            unit: String(localized: "ms", bundle: LanguageManager.appBundle),
            higherIsBetter: true,
            againstBaseline: rmssdComparison.againstBaseline,
            band: RecoveryScoreCalculator.hrvBaselineBand(rmssd: result.timeDomain.rmssd, stats: baselineStats)
        )
        // An estimated SDNN is not compared with measured nights.
        if let sdnn = result.measuredSDNN {
            trendRow(
                metric: "SDNN",
                today: sdnn,
                avg: trendAverages?.sdnn,
                unit: String(localized: "ms", bundle: LanguageManager.appBundle),
                higherIsBetter: true
            )
        }
    }

    @ViewBuilder
    private var stressTrendRow: some View {
        if let stress = result.ansMetrics?.stressIndex {
            trendRow(
                metric: String(localized: "Stress index", bundle: LanguageManager.appBundle),
                today: stress,
                avg: trendAverages?.stress,
                unit: "",
                higherIsBetter: false
            )
        }
    }

    /// Today's RMSSD against the recovery baseline the hero subtitle uses
    /// (the tracker's geometric mean, exp(lnRmssdMean)), so the screen gives
    /// one "vs your usual" figure for RMSSD; the 30-day overnight average
    /// only when there is no baseline yet.
    private var rmssdComparison: (avg: Double?, againstBaseline: Bool) {
        if let mean = baselineStats?.lnRmssdMean, mean > 0 { return (exp(mean), true) }
        return (trendAverages?.rmssd, false)
    }

    /// Loads the 30-day averages off the main actor. A load superseded by a
    /// newer session writes nothing.
    private func loadTrendAverages() async {
        let archive = collector.archive
        let id = session.id
        let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
        let averages = await Task.detached(priority: .userInitiated) {
            Self.averagesForTrend(archive: archive, excluding: id, since: cutoff)
        }.value
        guard !Task.isCancelled else { return }
        trendAverages = averages
    }

    /// Means over the last 30 days of RELIABLE OVERNIGHT readings in the whole
    /// archive index, this session excluded — not the dashboard's mixed
    /// 35-recent slice, which for a user with workouts or quick readings
    /// covers far fewer nights (the same truncation the Beat Consistency
    /// priors avoid). Workouts and daytime readings would wreck the deltas
    /// (they crush RMSSD and spike HR/stress), and high-artifact nights are
    /// left out as the Compare-to-history sheet leaves them out. RMSSD, HR
    /// and stress come from the index entry; SDNN needs a lightweight read.
    nonisolated static func averagesForTrend(archive: SessionArchive, excluding id: UUID, since cutoff: Date) -> TrendAverages {
        let nights = archive.store.entries.filter {
            $0.sessionType == .overnight && $0.isReliableForHRVAggregates && $0.sessionId != id && $0.date >= cutoff
        }
        let sdnns = nights.compactMap {
            archive.retrieveLightweightOrLog($0.sessionId, caller: "HRVDetail.trend")?.analysisResult?.measuredSDNN
        }
        return TrendAverages(
            rmssd: trendMean(nights.compactMap(\.meanRMSSD)),
            sdnn: trendMean(sdnns),
            meanHR: trendMean(nights.compactMap(\.meanHR)),
            stress: trendMean(nights.compactMap(\.stressIndex))
        )
    }

    /// The trend rows' 30-day averages; nil where no night carried the metric.
    struct TrendAverages: Sendable {
        let rmssd: Double?
        let sdnn: Double?
        let meanHR: Double?
        let stress: Double?
    }

    /// `band` is given for RMSSD only: the score's own band against the
    /// baseline, which then colours the delta instead of the ±5 % cut-off.
    private func trendRow(
        metric: String, today: Double, avg: Double?, unit: String, higherIsBetter: Bool,
        againstBaseline: Bool = false, band: HRVBaselineBand? = nil
    ) -> some View {
        HStack {
            Text(verbatim: metric)
                .font(.system(size: dt14, weight: .medium))
                .foregroundStyle(AppTheme.textPrimary)
            Spacer()
            trendRowValues(
                today: today, avg: avg, unit: unit, higherIsBetter: higherIsBetter,
                delta: TrendDeltaStyle(againstBaseline: againstBaseline, band: band)
            )
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(AppTheme.cardBackground))
    }

    @ViewBuilder
    private func trendRowValues(today: Double, avg: Double?, unit: String, higherIsBetter: Bool, delta: TrendDeltaStyle) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(verbatim: "\(formatValue(today)) \(unit)")
                .font(.system(size: dt14, weight: .semibold).monospacedDigit())
                .foregroundStyle(AppTheme.textPrimary)
            if let avg {
                trendDeltaText(today: today, avg: avg, higherIsBetter: higherIsBetter, delta: delta)
            }
        }
    }

    /// What a trend row's delta is measured against, and the score's band
    /// when the row is RMSSD against the baseline.
    struct TrendDeltaStyle {
        let againstBaseline: Bool
        let band: HRVBaselineBand?

        /// Neutral inside the score's band when one is given, else within
        /// ±5 %; otherwise better or worse by direction.
        @MainActor func color(pct: Double, higherIsBetter: Bool) -> Color {
            let stable = band.map { $0 == .within } ?? (abs(pct) < 5)
            if stable { return AppTheme.textTertiary }
            return (pct >= 0) == higherIsBetter ? AppTheme.wongOptimal : AppTheme.wongCaution
        }
    }

    /// Render the "+12% vs 30-day avg" (or "vs baseline") delta line. Pulled
    /// out of the `trendRow` ViewBuilder so the colour decision can use
    /// regular Swift control flow without tripping the result builder.
    private func trendDeltaText(today: Double, avg: Double, higherIsBetter: Bool, delta: TrendDeltaStyle) -> some View {
        let pct = avg > 0 ? ((today - avg) / avg) * 100 : 0
        let sign = pct >= 0 ? "+" : ""
        let percent = Int(pct.rounded())
        let label = delta.againstBaseline
            ? String(localized: "\(sign)\(percent)% vs baseline", bundle: LanguageManager.appBundle)
            : String(localized: "\(sign)\(percent)% vs 30-day avg", bundle: LanguageManager.appBundle)
        return Text(label)
            .font(.system(size: dt11))
            .foregroundStyle(delta.color(pct: pct, higherIsBetter: higherIsBetter))
    }

    private func formatValue(_ v: Double) -> String {
        v < 10 ? String(format: "%.1f", locale: LanguageManager.appLocale, v) : String(Int(v.rounded()))
    }
}

/// Arithmetic mean, nil for no values.
private func trendMean(_ values: [Double]) -> Double? {
    values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
}

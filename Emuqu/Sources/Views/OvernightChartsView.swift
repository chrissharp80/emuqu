import SwiftUI

/// Shared formatters for OvernightChartsView — avoids static stored property
/// limitation in generic types.
enum OvernightChartFormatters {
    /// Clock time in the selected language: 24-hour where the locale reads it.
    static var clockTimeFormatter: DateFormatter { LocalizedDateFormat.formatter(template: "jmm") }
}

/// The viewport members the shared drawing helpers need. The HR and HRV
/// canvases each keep their own geometry struct; both expose these.
protocol OvernightChartViewport {
    var size: CGSize { get }
    var totalDurationMs: Int64 { get }
    func x(forMs ms: Int64) -> CGFloat
}

/// Where the overnight chart's note calls a night's sleep short or good.
private enum SleepDurationNoteBands {
    /// Under five hours.
    static let shortBelowMinutes = 300
    /// Seven hours or more.
    static let goodFromMinutes = 420
}

/// Drawing the HR and HRV overnight canvases share: axis labels, tooltip
/// clamping, sleep-segment shading, and the horizontal grid.
@MainActor
enum OvernightChartDrawing {
    /// An analysis window spanning more than this share of the viewport is
    /// treated as the whole recording, and its highlight is skipped.
    nonisolated static let fullRecordingWindowFraction: CGFloat = 0.8

    /// X-axis labels showing clock times across the chart viewport.
    /// When HealthKit sleep extends beyond the recording, labels span the full
    /// viewport.
    ///
    /// The first label starts at the left edge and the last ends at the right
    /// edge; centred on their ticks, both hung half outside the card.
    static func xAxisLabels(session: HRVSession, stats: OvernightStats, width: CGFloat) -> some View {
        let labels = clockTimeLabels(session: session, stats: stats, width: width)
        return ZStack(alignment: .leading) {
            ForEach(0 ..< labels.count, id: \.self) { i in
                axisLabel(labels[i], anchor: labelAnchor(index: i, count: labels.count))
            }
        }
        .frame(width: width, alignment: .leading)
    }

    private static func axisLabel(_ label: (text: String, x: CGFloat), anchor: CGFloat) -> some View {
        Text(label.text)
            .font(.caption2)
            .foregroundColor(AppTheme.textTertiary)
            .fixedSize()
            .alignmentGuide(.leading) { d in anchor * d.width - label.x }
    }

    /// Where on a label its tick sits: 0 is the label's left edge, 1 its right.
    private static func labelAnchor(index: Int, count: Int) -> CGFloat {
        if index == 0 { return 0 }
        return index == count - 1 ? 1 : 0.5
    }

    /// A rounded pill sized to its text, centred on `centerX` but kept inside
    /// the canvas so a window near either end doesn't cut its clock range off.
    /// Returns the centre it was drawn at, for any caption placed with it.
    @discardableResult
    static func drawPill(
        _ context: inout GraphicsContext, text: Text, centerX: CGFloat, top: CGFloat, canvasWidth: CGFloat, color: Color
    ) -> CGFloat {
        let resolved = context.resolve(text)
        let textSize = resolved.measure(in: CGSize(width: canvasWidth, height: 40))
        let pillWidth = min(canvasWidth, textSize.width + 16)
        let x = min(max(centerX, pillWidth / 2), canvasWidth - pillWidth / 2)
        let pillRect = CGRect(x: x - pillWidth / 2, y: top, width: pillWidth, height: 18)
        context.fill(RoundedRectangle(cornerRadius: 9).path(in: pillRect), with: .color(color))
        context.draw(resolved, at: CGPoint(x: x, y: top + 9), anchor: .center)
        return x
    }

    /// Five evenly-spaced clock times across the viewport, each the wall
    /// clock of its `t_ms` position (`RRSeries.clockTime(forTMs:)`), as the nadir, peak and
    /// window labels are converted, so a marker's time and the axis under it
    /// agree on a streamed night whose `t_ms` drifted.
    ///
    /// Reuses the cached formatter — these run per scrub frame,
    /// and allocating a DateFormatter each time causes tooltip jank.
    static func clockTimeLabels(session: HRVSession, stats: OvernightStats, width: CGFloat) -> [(text: String, x: CGFloat)] {
        guard let series = session.rrSeries, !series.points.isEmpty else { return [] }
        let chartDurationMs = stats.chartEndMs - stats.chartStartMs
        guard chartDurationMs > 0 else { return [] }
        let formatter = OvernightChartFormatters.clockTimeFormatter
        let labelCount = 5
        return (0 ..< labelCount).map { i in
            let fraction = CGFloat(i) / CGFloat(labelCount - 1)
            let tMs = stats.chartStartMs + Int64(Double(chartDurationMs) * Double(fraction))
            return (formatter.string(from: series.clockTime(forTMs: tMs)), fraction * width)
        }
    }

    /// Keeps the tooltip inside the canvas: 50 pt of padding either side.
    static func tooltipX(_ x: CGFloat, size: CGSize) -> CGFloat {
        let padding: CGFloat = 50
        if x < padding {
            return padding
        } else if x > size.width - padding {
            return size.width - padding
        }
        return x
    }

    /// Subtle background shading marking the individual sleep periods. Only
    /// meaningful when the night was split into more than one.
    static func drawSleepSegments(_ context: inout GraphicsContext, _ geo: some OvernightChartViewport, stats: OvernightStats) {
        guard stats.sleepSegmentRanges.count > 1, geo.totalDurationMs > 0 else { return }
        for segRange in stats.sleepSegmentRanges {
            let segX = max(0, geo.x(forMs: segRange.startMs))
            let segW = min(geo.size.width, geo.x(forMs: segRange.endMs)) - segX
            guard segW > 0 else { continue }
            let segRect = CGRect(x: segX, y: 0, width: segW, height: geo.size.height)
            context.fill(Path(segRect), with: .color(AppTheme.mist.opacity(0.08)))
        }
    }

    static func drawGrid(_ context: inout GraphicsContext, _ geo: some OvernightChartViewport) {
        let gridColor = Color.gray.opacity(0.2)
        for i in 0 ... 4 {
            let y = geo.size.height * CGFloat(i) / 4
            var gridPath = Path()
            gridPath.move(to: CGPoint(x: 0, y: y))
            gridPath.addLine(to: CGPoint(x: geo.size.width, y: y))
            context.stroke(gridPath, with: .color(gridColor), lineWidth: 0.5)
        }
    }
}

/// The recording's span on the session clock (ms after the session start,
/// the clock HealthKit dates are on) and the drift (`t_ms` minus session
/// clock) of its first and last beat, for placing HealthKit gap-fill on the
/// beats' axis. A beat without a wall-clock stamp has no drift: its `t_ms`
/// already is the session clock. No beats: an empty span at 0 with no drift.
/// Outside the generic chart view so it can be named without its content type.
struct OvernightRecordingClock: Equatable {
    let startMs: Int64
    let endMs: Int64
    let startDriftMs: Int64
    let endDriftMs: Int64

    init(series: RRSeries?, sessionStart: Date) {
        guard let series, let first = series.points.first, let last = series.points.last else {
            self.init(startMs: 0, endMs: 0, startDriftMs: 0, endDriftMs: 0)
            return
        }
        let shiftMs = MillisecondOffset.between(series.startDate, and: sessionStart, fallback: 0)
        let startDrift = first.wallClockMs.map { first.t_ms - ($0 + shiftMs) } ?? 0
        let endDrift = last.wallClockMs.map { last.t_ms - ($0 + shiftMs) } ?? 0
        self.init(startMs: first.t_ms - startDrift, endMs: last.endMs - endDrift, startDriftMs: startDrift, endDriftMs: endDrift)
    }

    init(startMs: Int64, endMs: Int64, startDriftMs: Int64, endDriftMs: Int64) {
        self.startMs = startMs
        self.endMs = endMs
        self.startDriftMs = startDriftMs
        self.endDriftMs = endDriftMs
    }

    /// A session-clock offset outside the recording, on the beats' axis:
    /// before it takes the first beat's drift, after it the last's — the
    /// rule `OvernightPeakHRV.tMs(forSessionOffset:series:sessionStart:)`
    /// applies past either end.
    func onBeatClock(_ sessionMs: Int64) -> Int64 {
        sessionMs + (sessionMs < startMs ? startDriftMs : endDriftMs)
    }
}

/// Overnight visualization showing full-night HR and HRV with nadir marked
/// Welltory-style overnight graphs
struct OvernightChartsView<InterChartContent: View>: View {
    @Environment(\.dependencies) var dependencies
    let session: HRVSession
    let result: HRVAnalysisResult
    var healthKitSleep: SleepData?
    /// Optional callback for manual window reanalysis (timestamp in ms from session start)
    var onReanalyzeAt: ((Int64) -> Void)?
    /// Whether the user is in manual window selection mode
    var isManualWindowMode: Bool = false
    /// The manual analysis result (if any) to show its window on the chart
    var manualResult: HRVAnalysisResult?
    /// When true, suppresses the sleep metrics row (caller shows its own sleep card)
    var hideSleepRow: Bool = false
    /// Optional content inserted between overnight summary and charts (e.g., window selector controls)
    var interChartContent: InterChartContent

    @ViewBuilder
    var body: some View {
        VStack(spacing: 20) {
            if cachedOvernightStats == nil {
                chartsPlaceholder
            } else {
                chartSections
            }
        }
        .task(id: statsTaskKey) {
            await loadOvernightStats()
        }
    }

    /// Task identity: everything the stats read. The session, the analysis
    /// window (beat indices and its ms bounds, so any reanalysis restarts the
    /// task), whether the result carries organized zones, the number of beats,
    /// the stored sleep period, and the HealthKit sleep bounds and segment
    /// count quantised to the minute, and the number of stage intervals, so
    /// an awake stretch carved into the night re-runs the asleep average.
    /// HealthKit can nudge sleep boundaries by a few seconds after the fact;
    /// the quantisation keeps those nudges from re-running the stats
    /// pipeline, while sleep arriving for the first time or a changed split
    /// still does.
    private var statsTaskKey: String {
        let sleepStart = healthKitSleep?.sleepStart.map { Int($0.timeIntervalSince1970 / 60) } ?? -1
        let sleepEnd = healthKitSleep?.sleepEnd.map { Int($0.timeIntervalSince1970 / 60) } ?? -1
        let segments = "\(healthKitSleep?.effectiveSegments.count ?? -1)-\(healthKitSleep?.stageIntervals.count ?? -1)"
        let beats = session.rrSeries?.points.count ?? 0
        let window = "\(result.windowStart)-\(result.windowEnd)-\(result.windowStartMs ?? -1)-\(result.windowEndMs ?? -1)"
        let stored = "\(session.sleepStartMs ?? -1)-\(session.sleepEndMs ?? -1)-\(result.organizedRecoveryZones?.count ?? -1)"
        return "\(session.id)-\(window)-\(beats)-\(stored)-\(sleepStart)-\(sleepEnd)-\(segments)"
    }

    private var chartsPlaceholder: some View {
        // Show placeholder while computing stats on background thread
        VStack(spacing: 12) {
            ProgressView()
                .tint(AppTheme.primary)
            Text(String(localized: "Preparing charts...", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.textTertiary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 200)
    }

    @ViewBuilder
    private var chartSections: some View {
        // Overnight stats summary
        overnightStatsSection

        // Optional content between summary and charts (e.g., window selector controls)
        interChartContent

        // Full night HRV (rolling RMSSD) graph - with reanalysis support (primary interaction chart)
        overnightHRVSection

        // Full night HR graph
        overnightHRSection
    }

    /// Runs the expensive stats computation off the main thread so scrolling
    /// stays responsive; the view shows a spinner until it completes.
    ///
    /// The zone-cache state is snapshotted BEFORE the compute so
    /// the disk backfill keeps the exact trigger condition:
    /// persisted zones absent AND memory-cache miss for this sleep window,
    /// i.e. the on-demand WindowSelector scan is about to actually run. The
    /// archive WRITE lives at this task boundary, not in
    /// `computeOrganizedZonesOnDemand` (stats math), so the side effect fires
    /// once per task id.
    ///
    /// A changed task id cancels this task, but not the detached compute or
    /// the HealthKit fetch it awaits, so each await is followed by a
    /// cancellation check: a superseded run never assigns its stale stats
    /// over the newer run's.
    private func loadOvernightStats() async {
        let computer = OvernightStatsComputer(
            session: session, result: result, healthKitSleep: healthKitSleep, zonesCache: dependencies.app.organizedZonesCache
        )
        let zonesNeedDiskBackfill = computer.willScanOrganizedZones()
        var stats = await Task.detached(priority: .userInitiated) {
            computer.computeOvernightStats()
        }.value
        guard !Task.isCancelled else { return }
        if zonesNeedDiskBackfill {
            OvernightStatsComputer.backfillZonesToArchive(
                sessionId: session.id, zones: stats.organizedRecoveryZones, archive: dependencies.storage.sessionArchive
            )
        }
        stats = await withHealthKitGapFill(stats)
        guard !Task.isCancelled else { return }
        cachedOvernightStats = stats
    }

    /// HealthKit HR fills the gaps when the recording does not cover the whole
    /// sleep: split nights with segments that have no Polar data, short
    /// recordings where the strap disconnected, and crash-truncated recordings
    /// where the frozen sleep snapshot is truncated too. That last case is
    /// caught by comparing recording duration to the typical sleep target
    /// rather than to the snapshot ("HR chart still empty after
    /// crash", where the crash truncated BOTH recording and sleep).
    ///
    /// HealthKit dates are on the session clock, the beats on their `t_ms`
    /// axis, which a streamed night's Bluetooth drops pull behind it. The
    /// uncovered windows are found on the session clock and each sample is
    /// then moved onto the beats' axis (`OvernightRecordingClock`).
    private func withHealthKitGapFill(_ input: OvernightStats) async -> OvernightStats {
        var stats = input
        guard needsGapFill(stats) else { return stats }
        guard let hkSleep = healthKitSleep else { return stats }
        debugLog("[ChartGate] gate PASSED — fetching HK HR for \(hkSleep.effectiveSegments.count) segments")
        let clock = OvernightRecordingClock(series: session.rrSeries, sessionStart: session.startDate)
        let hkHR = await fetchHealthKitHRForUncoveredSegments(
            segments: hkSleep.effectiveSegments,
            recordingStartMs: clock.startMs,
            recordingEndMs: clock.endMs
        ).map { (timeMs: clock.onBeatClock($0.timeMs), hr: $0.hr) }
        debugLog("[ChartGate] fetch returned \(hkHR.count) HK HR samples")
        stats = Self.extendedStats(stats, hkHR: hkHR, hkSleep: hkSleep, session: session)
        return stats
    }

    /// True when the recording does not cover the whole sleep, so HealthKit HR
    /// has to fill the gaps:
    /// - Split nights: segments without Polar data.
    /// - Short recordings: strap disconnected, sleep extends well beyond it.
    /// - Crash-truncated recordings: even when the frozen sleep snapshot is
    ///   truncated too (e.g. 81 min recording = 81 min sleep), the user
    ///   actually slept longer. Detect this by comparing recording duration to
    ///   the user's typical sleep target — if recording < half of target,
    ///   gap-fill regardless of what the snapshot says. (Fixes
    ///   "HR chart still empty after crash", where the crash truncated BOTH
    ///   the recording AND the sleep.)
    private func needsGapFill(_ stats: OvernightStats) -> Bool {
        // Real-clock span: the sleep duration it is compared with is wall time.
        let recordingDurationMs = BeatTimeline.spanMs(session.rrSeries?.points ?? [])
        let sleepDurationMs: Int64 = {
            guard let hk = healthKitSleep, let s = hk.sleepStart, let e = hk.sleepEnd else { return 0 }
            return MillisecondOffset.between(e, and: s, fallback: 0)
        }()
        let recordingCoversLessThanHalfOfSleep = sleepDurationMs > 0 && recordingDurationMs < sleepDurationMs / 2
        let typicalSleepMs: Int64 = Int64(dependencies.app.settingsManager.settings.typicalSleepHours * 3600 * 1000)
        let recordingCoversLessThanHalfOfTarget = recordingDurationMs < typicalSleepMs / 2

        debugLog("[ChartGate] recDuration=\(recordingDurationMs / 60000)min sleepDuration=\(sleepDurationMs / 60000)min typicalSleep=\(typicalSleepMs / 60000)min hkSleep=\(healthKitSleep != nil ? "yes" : "nil") segments=\(stats.sleepSegmentRanges.count) coversLessThanHalfOfSleep=\(recordingCoversLessThanHalfOfSleep) coversLessThanHalfOfTarget=\(recordingCoversLessThanHalfOfTarget)")

        return stats.sleepSegmentRanges.count > 1
            || recordingCoversLessThanHalfOfSleep
            || recordingCoversLessThanHalfOfTarget
    }

    /// Widen the chart viewport to whatever the HealthKit samples cover —
    /// split-night segment bounds and the full HealthKit sleep window — then
    /// fold in the samples that land inside it.
    private static func extendedStats(
        _ stats: OvernightStats,
        hkHR: [(timeMs: Int64, hr: Double)],
        hkSleep: SleepData,
        session: HRVSession
    ) -> OvernightStats {
        var stats = stats
        let dataStartMs = session.rrSeries?.points.first?.t_ms ?? stats.chartStartMs
        debugLog("[ChartExtension] BEFORE: chartStart=\(stats.chartStartMs) chartEnd=\(stats.chartEndMs) dataStartMs=\(dataStartMs) hkHR.count=\(hkHR.count)")
        let bounds = viewportBounds(stats, hkSleep: hkSleep, session: session, dataStartMs: dataStartMs)
        let extendedStart = bounds.start
        let extendedEnd = bounds.end
        debugLog("[ChartExtension] AFTER: chartStart=\(extendedStart) chartEnd=\(extendedEnd)")

        let viewportHR = hkHR.filter {
            $0.timeMs >= extendedStart && $0.timeMs <= extendedEnd
        }
        if !viewportHR.isEmpty {
            stats = stats.withHealthKitHR(
                viewportHR,
                sessionStart: session.startDate,
                chartStartMs: extendedStart,
                chartEndMs: extendedEnd
            )
        }
        return stats
    }

    /// Split-night segment boundaries, as the viewport would have to widen for
    /// them. A segment starting before the recording's data is kept: the
    /// stats viewport (`OvernightStatsComputer.chartStart`) already widens to
    /// it on a split night, because the segment ranges are deliberately not
    /// clamped to the recording.
    private static func segmentBounds(_ stats: OvernightStats) -> (start: Int64, end: Int64) {
        (stats.sleepSegmentRanges.map(\.startMs).min() ?? .max, stats.sleepSegmentRanges.map(\.endMs).max() ?? .min)
    }

    /// Only the overall HealthKit sleep start is held to the recording's data
    /// start; split-night segment starts are not (see `segmentBounds`).
    private static func viewportBounds(
        _ stats: OvernightStats,
        hkSleep: SleepData,
        session: HRVSession,
        dataStartMs: Int64
    ) -> (start: Int64, end: Int64) {
        let (segStartMs, segEndMs) = segmentBounds(stats)
        var extendedStart = min(stats.chartStartMs, segStartMs)
        var extendedEnd = max(stats.chartEndMs, segEndMs)
        // Full HealthKit sleep window (short recording + long sleep)
        if let hkStart = hkSleep.sleepStart, let hkEnd = hkSleep.sleepEnd {
            let hkStartMs = MillisecondOffset.between(hkStart, and: session.startDate, fallback: 0)
            let hkEndMs = MillisecondOffset.between(hkEnd, and: session.startDate, fallback: 0)
            debugLog("[ChartExtension] hkSleep: startMs=\(hkStartMs) endMs=\(hkEndMs) (hkStart=\(hkStart) hkEnd=\(hkEnd) sessionStart=\(session.startDate))")
            if hkStartMs >= dataStartMs {
                extendedStart = min(extendedStart, hkStartMs)
            } else {
                debugLog("[ChartExtension] SKIPPED extending start: hkStartMs=\(hkStartMs) < dataStartMs=\(dataStartMs)")
            }
            extendedEnd = max(extendedEnd, hkEndMs)
        }
        return (extendedStart, extendedEnd)
    }

    // MARK: - Overnight Stats (cached — not recomputed on every render)

    @State private var cachedOvernightStats: OvernightStats?

    private var overnightStats: OvernightStats {
        cachedOvernightStats ?? .empty
    }

    private var overnightStatsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            overnightSummaryHeader
            coreMetricsRow
            sleepMetricsRow
        }
        .zenCard()
    }

    private var overnightSummaryHeader: some View {
        HStack {
            Image(systemName: "moon.stars.fill")
                .foregroundColor(AppTheme.primary)
            Text(healthKitSleep != nil ? String(localized: "Overnight Summary", bundle: LanguageManager.appBundle) : String(localized: "Session Summary", bundle: LanguageManager.appBundle))
                .font(.headline)
                .foregroundColor(AppTheme.textPrimary)
        }
    }

    /// Row 1: core metrics.
    private var coreMetricsRow: some View {
        HStack(spacing: overnightStats.asleepMeanHR == nil ? 12 : 8) {
            hrNadirCard

            peakHRVCard

            avgHRCard

            if let asleep = overnightStats.asleepMeanHR {
                asleepHRCard(asleep)
            }
        }
    }

    /// The average over the asleep stages only (`AsleepHeartRate`), beside
    /// the whole-recording average, which also counts time awake.
    private func asleepHRCard(_ asleepHR: Double) -> some View {
        OvernightStatCard(
            title: String(localized: "Asleep RHR", bundle: LanguageManager.appBundle),
            value: String(format: "%.0f", locale: LanguageManager.appLocale, asleepHR),
            unit: String(localized: "bpm", bundle: LanguageManager.appBundle),
            subtitle: String(localized: "awake excluded", bundle: LanguageManager.appBundle),
            color: AppTheme.terracotta
        )
    }

    /// The night's average, the same whole-recording mean the report's
    /// "Avg HR" shows, so the two never disagree; the chart's own mean over
    /// its plotted samples for a result saved before that mean was kept.
    private var nightAverageHR: Double {
        result.overnightMeanHR ?? overnightStats.avgHR
    }

    private var avgHRCard: some View {
        OvernightStatCard(
            title: String(localized: "Avg HR", bundle: LanguageManager.appBundle),
            value: String(format: "%.0f", locale: LanguageManager.appLocale, nightAverageHR),
            unit: String(localized: "bpm", bundle: LanguageManager.appBundle),
            subtitle: String(localized: "overnight", bundle: LanguageManager.appBundle),
            color: AppTheme.terracotta
        )
    }

    private var peakHRVCard: some View {
        OvernightStatCard(
            title: String(localized: "Peak HRV", bundle: LanguageManager.appBundle),
            value: OvernightStats.wholeNumberOrDash(overnightStats.peak?.rmssd),
            unit: String(localized: "ms", bundle: LanguageManager.appBundle),
            subtitle: overnightStats.peak?.timeFormatted ?? "",
            color: AppTheme.sage
        )
    }

    private var hrNadirCard: some View {
        OvernightStatCard(
            // Row 1: Core metrics
            title: String(localized: "HR Nadir", bundle: LanguageManager.appBundle),
            value: OvernightStats.wholeNumberOrDash(overnightStats.nadir?.hr),
            unit: String(localized: "bpm", bundle: LanguageManager.appBundle),
            subtitle: overnightStats.nadir?.timeFormatted ?? "",
            color: AppTheme.mist
        )
    }

    /// Row 2: sleep metrics from HealthKit, or only a rough duration
    /// estimated from the recording length when HealthKit has none. Hidden
    /// when the parent view already shows a dedicated sleep card.
    @ViewBuilder
    private var sleepMetricsRow: some View {
        if !hideSleepRow, overnightStats.estimatedSleepDurationMinutes > 0 {
            sleepStatCards

            Text(sleepQualityNote)
                .font(.caption)
                .foregroundColor(AppTheme.textSecondary)
                .padding(.top, 4)
        }
    }

    /// Deep sleep and awakenings appear only when HealthKit supplied them.
    private var sleepStatCards: some View {
        HStack(spacing: 12) {
            timeAsleepCard
            if let deep = overnightStats.deepSleepMinutes {
                deepSleepCard(deep)
            }
            if let awakenings = overnightStats.awakeningsCount {
                awakeningsCard(awakenings)
            }
        }
    }

    private func awakeningsCard(_ count: Int) -> some View {
        OvernightStatCard(
            title: String(localized: "Awakenings", bundle: LanguageManager.appBundle),
            value: "\(count)",
            unit: "",
            subtitle: String(localized: "from sleep data", bundle: LanguageManager.appBundle),
            // Bad colour on the same "fragmented" threshold the note uses.
            color: count > 5 ? AppTheme.terracotta : AppTheme.sage
        )
    }

    private func deepSleepCard(_ minutes: Int) -> some View {
        OvernightStatCard(
            title: String(localized: "Deep Sleep", bundle: LanguageManager.appBundle),
            // Locale-aware h/m abbreviations.
            value: LocalizedDuration.hoursMinutes(minutes: minutes),
            unit: "",
            // Deep minutes come from Apple Watch stages or the HRV-based
            // classifier, so the subtitle names neither.
            subtitle: String(localized: "from sleep data", bundle: LanguageManager.appBundle),
            color: AppTheme.mist
        )
    }

    private var timeAsleepCard: some View {
        OvernightStatCard(
            title: overnightStats.isHealthKitData ? String(localized: "Time Asleep", bundle: LanguageManager.appBundle) : String(localized: "Est. Sleep", bundle: LanguageManager.appBundle),
            value: overnightStats.estimatedSleepDurationFormatted,
            unit: "",
            subtitle: overnightStats.isHealthKitData
                ? String(localized: "from Apple Health", bundle: LanguageManager.appBundle)
                : String(localized: "from recording length", bundle: LanguageManager.appBundle),
            color: AppTheme.primary
        )
    }

    /// Judges only HealthKit values; an estimate from the recording length
    /// gets no verdict.
    private var sleepQualityNote: String {
        let stats = overnightStats
        guard stats.isHealthKitData else {
            return String(localized: "Rough estimate from the recording length. Apple Health sleep data gives the full picture.", bundle: LanguageManager.appBundle)
        }
        let joined = (durationNotes(stats) + deepSleepNotes(stats) + awakeningNotes(stats)).joined(separator: " • ")
        // Capitalize only the first letter; `.capitalized` would title-case every word.
        return joined.prefix(1).uppercased(with: LanguageManager.appLocale) + joined.dropFirst()
    }

    private func durationNotes(_ stats: OvernightStats) -> [String] {
        if stats.estimatedSleepDurationMinutes < SleepDurationNoteBands.shortBelowMinutes {
            return [String(localized: "Short sleep detected", bundle: LanguageManager.appBundle)]
        }
        if stats.estimatedSleepDurationMinutes >= SleepDurationNoteBands.goodFromMinutes {
            return [String(localized: "Good sleep duration", bundle: LanguageManager.appBundle)]
        }
        return []
    }

    private func deepSleepNotes(_ stats: OvernightStats) -> [String] {
        guard let deep = stats.deepSleepMinutes, stats.estimatedSleepDurationMinutes > 0 else { return [] }
        let deepSleepPercent = Double(deep) / Double(stats.estimatedSleepDurationMinutes) * 100
        if deepSleepPercent < 15 {
            return [String(localized: "low deep sleep", bundle: LanguageManager.appBundle)]
        }
        if deepSleepPercent > 25 {
            return [String(localized: "excellent deep sleep", bundle: LanguageManager.appBundle)]
        }
        return []
    }

    private func awakeningNotes(_ stats: OvernightStats) -> [String] {
        guard let count = stats.awakeningsCount else { return [] }
        if count > 5 { return [String(localized: "fragmented sleep", bundle: LanguageManager.appBundle)] }
        if count <= 1 { return [String(localized: "uninterrupted sleep", bundle: LanguageManager.appBundle)] }
        return []
    }

    // MARK: - Overnight HR Graph

    private var overnightHRSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            hrSectionHeader

            OvernightHRChartCanvas(
                session: session,
                result: result,
                stats: overnightStats,
                healthKitSleep: healthKitSleep
            )
            .frame(height: 180)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(hrChartAccessibilityLabel)

            // Legend
            hrChartLegend
        }
        .zenCard()
    }

    private var hrChartLegend: some View {
        HStack(spacing: 16) {
            HStack(spacing: 4) {
                Circle().fill(AppTheme.terracotta).frame(width: 8, height: 8)
                Text(String(localized: "HR", bundle: LanguageManager.appBundle)).font(.caption2).foregroundColor(AppTheme.textTertiary)
            }
            appleWatchLegendItem
            HStack(spacing: 4) {
                Circle().fill(AppTheme.mist).frame(width: 8, height: 8)
                Text(String(localized: "Nadir", bundle: LanguageManager.appBundle)).font(.caption2).foregroundColor(AppTheme.textTertiary)
            }
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(AppTheme.primary.opacity(0.3))
                    .frame(width: 12, height: 8)
                Text(String(localized: "Analysis Window", bundle: LanguageManager.appBundle)).font(.caption2).foregroundColor(AppTheme.textTertiary)
            }
        }
    }

    @ViewBuilder
    private var appleWatchLegendItem: some View {
        if !overnightStats.healthKitHR.isEmpty {
            HStack(spacing: 4) {
                Circle().fill(AppTheme.terracotta.opacity(0.4)).frame(width: 8, height: 8)
                Text(String(localized: "Apple Watch", bundle: LanguageManager.appBundle)).font(.caption2).foregroundColor(AppTheme.textTertiary)
            }
        }
    }

    private var hrChartAccessibilityLabel: String {
        guard let nadir = overnightStats.nadir, let maxHR = overnightStats.maxHR else {
            return String(localized: "Heart rate chart. No heart rate for this night.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Heart rate chart. Range \(Int(nadir.hr)) to \(Int(maxHR)) bpm. Nadir \(Int(nadir.hr)) bpm at \(nadir.timeFormatted). Average \(Int(nightAverageHR.rounded())) bpm.", bundle: LanguageManager.appBundle)
    }

    private var hrSectionHeader: some View {
        HStack {
            Text(healthKitSleep != nil ? String(localized: "Heart Rate Overnight", bundle: LanguageManager.appBundle) : String(localized: "Heart Rate", bundle: LanguageManager.appBundle))
                .font(.headline)
                .foregroundColor(AppTheme.textPrimary)
            Spacer()
            hrRangeText
                .font(.caption.bold())
                .foregroundColor(AppTheme.terracottaText)
        }
    }

    private var hrRangeText: Text {
        guard let minHR = overnightStats.minHR, let maxHR = overnightStats.maxHR else { return Text(verbatim: "—") }
        return Text(String(localized: "\(Int(minHR.rounded()))-\(Int(maxHR.rounded())) bpm", bundle: LanguageManager.appBundle))
    }

    // MARK: - Overnight HRV Graph

    @ViewBuilder
    private var analyzeAtPeakAction: some View {
        if let onReanalyzeAt, let peak = overnightStats.peak, peak.rmssd > 0 {
            Button(String(localized: "Analyze at peak HRV", bundle: LanguageManager.appBundle)) {
                onReanalyzeAt(peak.timeMs)
            }
        }
    }

    private var overnightHRVSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            hrvSectionHeader

            hrvChartCanvas

            // Legend
            hrvChartLegend
        }
        .zenCard()
    }

    private var hrvChartCanvas: some View {
        OvernightHRVChartCanvas(
            session: session,
            result: result,
            stats: overnightStats,
            healthKitSleep: healthKitSleep,
            onReanalyzeAt: onReanalyzeAt,
            isManualWindowMode: isManualWindowMode,
            manualResult: manualResult
        )
        .frame(height: 180)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hrvChartAccessibilityLabel)
        // The pin-and-Analyze-Here controls are drag-only and hidden by
        // `.ignore`; VoiceOver users get the same reanalysis as an action.
        .accessibilityActions { analyzeAtPeakAction }
    }

    private var hrvChartAccessibilityLabel: String {
        let (start, end) = (overnightStats.windowStartTimeFormatted, overnightStats.windowEndTimeFormatted)
        guard let peak = overnightStats.peak else {
            return String(localized: "HRV chart. No peak HRV for this night. Analysis window \(start) to \(end).", bundle: LanguageManager.appBundle)
        }
        return String(localized: "HRV chart. Peak RMSSD \(Int(peak.rmssd.rounded())) milliseconds at \(peak.timeFormatted). Analysis window \(start) to \(end).", bundle: LanguageManager.appBundle)
    }

    private var hrvChartLegend: some View {
        HStack(spacing: 16) {
            HStack(spacing: 4) {
                Circle().fill(AppTheme.sage).frame(width: 8, height: 8)
                Text(String(localized: "RMSSD", bundle: LanguageManager.appBundle)).font(.caption2).foregroundColor(AppTheme.textTertiary)
            }
            HStack(spacing: 4) {
                Circle().fill(AppTheme.primary).frame(width: 8, height: 8)
                Text(String(localized: "Peak HRV", bundle: LanguageManager.appBundle)).font(.caption2).foregroundColor(AppTheme.textTertiary)
            }
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(AppTheme.primary.opacity(0.3))
                    .frame(width: 12, height: 8)
                Text(String(localized: "Analysis Window", bundle: LanguageManager.appBundle)).font(.caption2).foregroundColor(AppTheme.textTertiary)
            }
        }
    }

    private var hrvSectionHeader: some View {
        HStack {
            Text(healthKitSleep != nil ? String(localized: "HRV Overnight (Rolling RMSSD)", bundle: LanguageManager.appBundle) : String(localized: "HRV (Rolling RMSSD)", bundle: LanguageManager.appBundle))
                .font(.headline)
                .foregroundColor(AppTheme.textPrimary)
            Spacer()
            peakHeaderText
                .font(.caption.bold())
                .foregroundColor(AppTheme.sageText)
        }
    }

    private var peakHeaderText: Text {
        guard let peak = overnightStats.peak else { return Text(verbatim: "—") }
        return Text(String(localized: "Peak: \(Int(peak.rmssd.rounded())) ms", bundle: LanguageManager.appBundle))
    }

    // MARK: - Compute Stats
}

// MARK: - Initialisers

// In this file because the initial value of a private @State is visible only here.

extension OvernightChartsView {
    init(
        session: HRVSession,
        result: HRVAnalysisResult,
        healthKitSleep: SleepData? = nil,
        onReanalyzeAt: ((Int64) -> Void)? = nil,
        isManualWindowMode: Bool = false,
        manualResult: HRVAnalysisResult? = nil,
        hideSleepRow: Bool = false,
        @ViewBuilder interChartContent: () -> InterChartContent
    ) {
        self.session = session
        self.result = result
        self.healthKitSleep = healthKitSleep
        self.onReanalyzeAt = onReanalyzeAt
        self.isManualWindowMode = isManualWindowMode
        self.manualResult = manualResult
        self.hideSleepRow = hideSleepRow
        self.interChartContent = interChartContent()
    }
}

extension OvernightChartsView where InterChartContent == EmptyView {
    init(
        session: HRVSession,
        result: HRVAnalysisResult,
        healthKitSleep: SleepData? = nil,
        onReanalyzeAt: ((Int64) -> Void)? = nil,
        isManualWindowMode: Bool = false,
        manualResult: HRVAnalysisResult? = nil,
        hideSleepRow: Bool = false
    ) {
        self.session = session
        self.result = result
        self.healthKitSleep = healthKitSleep
        self.onReanalyzeAt = onReanalyzeAt
        self.isManualWindowMode = isManualWindowMode
        self.manualResult = manualResult
        self.hideSleepRow = hideSleepRow
        interChartContent = EmptyView()
    }
}

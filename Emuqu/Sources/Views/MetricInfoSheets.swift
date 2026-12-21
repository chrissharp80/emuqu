import Charts
import SwiftUI

/// Every metric in Engine Room has a tappable ⓘ that opens the Metric Guide
/// article for that metric in a sheet.
///
/// Self-contained glossary sheet keyed on the Engine Room metric.
/// `MetricGuideView` (Help Center → Metric Guide) is an everything-at-once
/// index; this sheet is the per-metric drill-in, opened from the Engine Room
/// grid taps.
struct MetricInfoSheet: View {
    let metric: EngineRoomMetric
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                metricInfoStack
            }
            .background(AppTheme.background)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { doneToolbarItem }
        }
    }

    @ToolbarContentBuilder
    private var doneToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(String(localized: "Done", bundle: LanguageManager.appBundle)) { dismiss() }
        }
    }

    private var metricInfoStack: some View {
        VStack(alignment: .leading, spacing: 14) {
            metricHeadline
            whatItMeansSection
            typicalRangeCallout
        }
        .padding(20)
    }

    private var metricHeadline: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: metric.localizedName)
                .scaledFont(size: 28, weight: .semibold)
                .foregroundStyle(AppTheme.textPrimary)
            Text(verbatim: Self.entry(for: metric).short)
                .scaledFont(size: 17)
                .foregroundStyle(AppTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var whatItMeansSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Localizable prose, not Text(verbatim:), which opts
            // out of translation.
            Text(String(localized: "What it means", bundle: LanguageManager.appBundle))
                .scaledFont(size: 13, weight: .semibold)
                .foregroundStyle(AppTheme.textSecondary)
                .textCase(.uppercase)
                .padding(.top, 8)
            Text(verbatim: Self.entry(for: metric).body)
                .scaledFont(size: 15)
                .foregroundStyle(AppTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var typicalRangeCallout: some View {
        if let typical = Self.entry(for: metric).typicalRange {
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "Typical range", bundle: LanguageManager.appBundle))
                    .scaledFont(size: 13, weight: .semibold)
                    .foregroundStyle(AppTheme.textSecondary)
                    .textCase(.uppercase)
                Text(verbatim: typical)
                    .scaledFont(size: 15)
                    .foregroundStyle(AppTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 8)
        }
    }

    /// The per-metric copy: a one-line short, a fuller body, and an
    /// optional typical range. The copy lives next to the number it explains.
    struct Entry {
        let short: String
        let body: String
        let typicalRange: String?
    }

    /// The copy for one grid metric. A metric this sheet has no copy of its
    /// own for shows the Morning Results popover's copy for the same metric
    /// (`popoverEntry`). The entries are built at read time so the localized
    /// strings follow the active language.
    @MainActor
    static func entry(for metric: EngineRoomMetric) -> Entry {
        switch metric {
        case .timeDomain(let timeDomain): timeDomainEntry(timeDomain)
        case .frequency(let frequency): frequencyEntry(frequency)
        case .nonlinear(let nonlinear): nonlinearEntry(nonlinear)
        case .ans(let ans): ansEntry(ans)
        case .quality(let quality): qualityEntry(quality)
        }
    }

    @MainActor
    private static func timeDomainEntry(_ metric: EngineRoomMetric.TimeDomain) -> Entry {
        switch metric {
        case .rmssd: rmssdEntry()
        case .sdnn: sdnnEntry()
        case .pnn50: pnn50Entry()
        case .meanRR: meanRREntry()
        case .meanHR: meanHREntry()
        case .sdsd, .hrRange, .sdHR, .triangularIndex: popoverEntry(.timeDomain(metric))
        }
    }

    @MainActor
    private static func frequencyEntry(_ metric: EngineRoomMetric.Frequency) -> Entry {
        switch metric {
        case .lf: lfPowerEntry()
        case .hf: hfPowerEntry()
        case .lfHfRatio: lfhfRatioEntry()
        case .totalPower: totalPowerEntry()
        case .lfNu, .hfNu: popoverEntry(.frequency(metric))
        }
    }

    @MainActor
    private static func nonlinearEntry(_ metric: EngineRoomMetric.Nonlinear) -> Entry {
        switch metric {
        case .dfaAlpha1: dfaAlpha1Entry()
        case .sd1: sd1Entry()
        case .sd2: sd2Entry()
        case .sd1Sd2Ratio, .dfaAlpha2, .alpha1R2, .sampleEntropy, .approxEntropy: popoverEntry(.nonlinear(metric))
        }
    }

    @MainActor
    private static func ansEntry(_ metric: EngineRoomMetric.ANS) -> Entry {
        switch metric {
        case .stress: stressIndexEntry()
        case .readiness: readinessEntry()
        case .nocturnalHRDip: nocturnalDipEntry()
        case .pns, .sns, .respirationRate: popoverEntry(.ans(metric))
        }
    }

    @MainActor
    private static func qualityEntry(_ metric: EngineRoomMetric.Quality) -> Entry {
        switch metric {
        case .artifacts: artifactsEntry()
        case .windowClassification: windowClassificationEntry()
        case .windowBeats: popoverEntry(.quality(metric))
        }
    }

    /// The Morning Results popover's copy for `metric`, or the pointer to the
    /// full glossary when it has none.
    @MainActor
    private static func popoverEntry(_ metric: EngineRoomMetric) -> Entry {
        guard let info = MetricExplanationPopover.info(forKey: metric.englishKey) else { return unknownEntry() }
        return Entry(short: info.fullName, body: info.description, typicalRange: info.interpretation)
    }

    private static func rmssdEntry() -> Entry {
        Entry(
            short: String(localized: "Root Mean Square of Successive Differences — the headline parasympathetic indicator.", bundle: LanguageManager.appBundle),
            body: String(localized: "RMSSD is the root mean square of the differences between consecutive beat-to-beat gaps, so it measures how much each gap changes from the one before. It's the cleanest read of the vagal nerve's brake on heart rate. Higher = more recovered. Lower = more sympathetic / fatigued. Personal baselines matter way more than population norms — your trend over 7–28 days is the signal.", bundle: LanguageManager.appBundle),
            typicalRange: String(localized: "Adults: 20–80 ms (huge person-to-person variability). Athletes often 60–120 ms.", bundle: LanguageManager.appBundle)
        )
    }

    private static func sdnnEntry() -> Entry {
        Entry(
            short: String(localized: "Standard deviation of all RR intervals — total variability.", bundle: LanguageManager.appBundle),
            body: String(localized: "SDNN captures both the slow (sympathetic / breathing-driven) and the fast (vagal) variations in heart rate. Useful for total autonomic-tone snapshots, but RMSSD is cleaner for vagal tone alone.", bundle: LanguageManager.appBundle),
            typicalRange: String(localized: "Varies widely between people and with age (roughly 50–100 ms in many adults). Increases with fitness. Your own trend is the useful comparison.", bundle: LanguageManager.appBundle)
        )
    }

    private static func pnn50Entry() -> Entry {
        Entry(
            short: String(localized: "% of consecutive RR pairs that differ by > 50 ms — a coarse vagal-tone proxy.", bundle: LanguageManager.appBundle),
            body: String(localized: "Easy to compute, easy to read: high pNN50 ⇒ heart rate is jumping around beat-to-beat ⇒ strong parasympathetic input. RMSSD is more sensitive but pNN50 is sometimes more readable on short windows.", bundle: LanguageManager.appBundle),
            typicalRange: String(localized: "Resting: 5–40%. Higher in young / fit subjects.", bundle: LanguageManager.appBundle)
        )
    }

    private static func meanRREntry() -> Entry {
        Entry(
            short: String(localized: "Average time between heartbeats across the analysis window.", bundle: LanguageManager.appBundle),
            body: String(localized: "Mean RR is the average gap between consecutive beats, in milliseconds. It is the inverse of mean heart rate: 1,000 ms equals 60 bpm. Longer gaps mean a slower heart, which during sleep usually goes with good recovery.", bundle: LanguageManager.appBundle),
            typicalRange: String(localized: "Awake at rest: about 750–1,000 ms (60–80 bpm). Asleep: about 900–1,300 ms (45–65 bpm).", bundle: LanguageManager.appBundle)
        )
    }

    private static func meanHREntry() -> Entry {
        Entry(
            short: String(localized: "Average heartbeat rate across the analysis window.", bundle: LanguageManager.appBundle),
            body: String(localized: "The slowest your heart beats during deep sleep tracks fitness and recovery: a lower value (within reason) usually goes with higher aerobic fitness and good recovery. Big day-over-day jumps in sleeping heart rate are worth noticing: they most often follow hard training, short sleep, alcohol, heat or stress, and sometimes come with the start of an illness.", bundle: LanguageManager.appBundle),
            typicalRange: String(localized: "Awake at rest: about 60–80 bpm for adults. Asleep: about 45–65 bpm. Lower in endurance athletes.", bundle: LanguageManager.appBundle)
        )
    }

    private static func dfaAlpha1Entry() -> Entry {
        Entry(
            short: String(localized: "Detrended Fluctuation Analysis short-scale exponent — describes the pattern of your beat-to-beat variation, not its size.", bundle: LanguageManager.appBundle),
            body: String(localized: "α1 in 0.75–1.0 is the app's resting reference range, where most resting adult recordings sit. Above 1.0 = more correlated, seen with stress and with slow breathing. Below 0.75 → 0.5 during exercise tracks rising intensity (LT1/VT1 around 0.75). Below 0.5 = hard exercise.", bundle: LanguageManager.appBundle),
            typicalRange: String(localized: "Resting reference range: 0.75–1.0. Hard exercise: < 0.50.", bundle: LanguageManager.appBundle)
        )
    }

    private static func sd1Entry() -> Entry {
        Entry(
            short: String(localized: "Poincaré short-axis spread (perpendicular to identity line) — beat-to-beat variability.", bundle: LanguageManager.appBundle),
            body: String(localized: "Equivalent to RMSSD/√2. Visualizes the same parasympathetic signal as RMSSD on the Poincaré plot.", bundle: LanguageManager.appBundle),
            typicalRange: String(localized: "Mirrors RMSSD.", bundle: LanguageManager.appBundle)
        )
    }

    private static func sd2Entry() -> Entry {
        Entry(
            short: String(localized: "Poincaré long-axis spread — overall variability across the recording.", bundle: LanguageManager.appBundle),
            body: String(localized: "Mathematically related to both RMSSD and SDNN; mostly useful as a sanity check on the Poincaré ellipse shape (SD2/SD1 ratio).", bundle: LanguageManager.appBundle),
            typicalRange: String(localized: "Resting: 50–150 ms.", bundle: LanguageManager.appBundle)
        )
    }

    private static func lfPowerEntry() -> Entry {
        Entry(
            short: String(localized: "Low-frequency band power (0.04–0.15 Hz) — sympathetic + parasympathetic mix.", bundle: LanguageManager.appBundle),
            body: String(localized: "Mostly reflects baroreflex activity, with both sympathetic and parasympathetic input. It is not a sympathetic index on its own, and neither is LF/HF (Billman 2013). Read it alongside HF and against your own baseline.", bundle: LanguageManager.appBundle),
            typicalRange: String(localized: "Resting: 200–2,000 ms².", bundle: LanguageManager.appBundle)
        )
    }

    private static func hfPowerEntry() -> Entry {
        Entry(
            short: String(localized: "High-frequency band power (0.15–0.4 Hz) — the band most closely tied to parasympathetic activity.", bundle: LanguageManager.appBundle),
            body: String(localized: """
                Tracks respiratory sinus arrhythmia at ordinary breathing rates, about 9 to 24 breaths a minute, and tends to fall under stress. \
                Breathing slower than that, as the breathing mandala paces you, moves the power into LF, so HF drops. Pairs well with RMSSD for vagal-tone reads.
                """, bundle: LanguageManager.appBundle),
            typicalRange: String(localized: "Resting: 100–1,500 ms².", bundle: LanguageManager.appBundle)
        )
    }

    private static func lfhfRatioEntry() -> Entry {
        Entry(
            short: String(localized: "LF/HF Ratio", bundle: LanguageManager.appBundle),
            body: String(localized: "The ratio of low-frequency to high-frequency power. Long used as a sympathovagal balance index, an interpretation the evidence does not support (Billman 2013) — LF is not a sympathetic signal.", bundle: LanguageManager.appBundle),
            typicalRange: String(localized: "Usual resting range 0.5-2.0. Read it as a position in that range, not as autonomic balance. Breathing rate moves it as much as anything else — slow paced breathing pushes it up sharply.", bundle: LanguageManager.appBundle)
        )
    }

    private static func totalPowerEntry() -> Entry {
        Entry(
            short: String(localized: "Sum of VLF + LF + HF power — the full autonomic spectrum.", bundle: LanguageManager.appBundle),
            body: String(localized: "Most useful as a trend against your own baseline: a sharp drop usually tracks accumulated training load, short sleep, alcohol or stress, and sometimes illness. It describes last night; it is not a forecast. Flo reads the total power of the night's peak window.", bundle: LanguageManager.appBundle),
            typicalRange: String(localized: "Highly individual; track relative drops > 30%.", bundle: LanguageManager.appBundle)
        )
    }

    private static func stressIndexEntry() -> Entry {
        Entry(
            short: String(localized: "Baevsky's stress index — a Russian-physiology integral measure.", bundle: LanguageManager.appBundle),
            body: String(localized: "Combines mode, mode amplitude, and variation range into a single number that rises with sympathetic load and drops with parasympathetic dominance. Useful in trend, less so as an isolated value.", bundle: LanguageManager.appBundle),
            typicalRange: String(localized: "Usual resting range: 50–100. 100–150 is somewhat above it, 150–300 well above it.", bundle: LanguageManager.appBundle)
        )
    }

    private static func readinessEntry() -> Entry {
        Entry(
            short: String(localized: "Composite 1–10 readiness from the HRV pipeline.", bundle: LanguageManager.appBundle),
            body: String(localized: "Starts at a neutral 5 and rewards being near your own norm: RMSSD close to your usual level, DFA α1 in its resting band, and the PNS/SNS balance. Recent hard training lifts it, since low HRV is expected then. Because it rewards nearness rather than height, a night well above your usual HRV can still score low. Recovery answers a different question, today against your recent baseline, so the two can diverge.", bundle: LanguageManager.appBundle),
            typicalRange: String(localized: "7–10: Ready. 4.5–7: Moderate. 2–4.5: Fatigued. Below 2: Rest.", bundle: LanguageManager.appBundle)
        )
    }

    private static func artifactsEntry() -> Entry {
        Entry(
            short: String(localized: "Percentage of beats the cleaner had to interpolate or drop.", bundle: LanguageManager.appBundle),
            body: String(
                localized: "Above 10% means signal quality was limited (loose strap, motion, electrode dryness). The metrics still compute but the headline numbers carry more noise — a reading at 15% artifacts is informative but not as precise as a clean reading at 2%.",
                bundle: LanguageManager.appBundle
            ),
            typicalRange: String(localized: "< 5% great. < 10% fine. > 15% reconsider.", bundle: LanguageManager.appBundle)
        )
    }

    private static func nocturnalDipEntry() -> Entry {
        Entry(
            short: String(localized: "How far your sleeping heart rate fell below your daytime resting heart rate.", bundle: LanguageManager.appBundle),
            body: [
                String(localized: "The percentage drop from your daytime resting heart rate to the median heart rate of the night's clean beats.", bundle: LanguageManager.appBundle),
                String(localized: "A clear overnight dip is the usual pattern; a small one can follow late training, alcohol, a warm room or the start of an illness. Read it against your own nights rather than a fixed number.", bundle: LanguageManager.appBundle)
            ].joined(separator: " "),
            typicalRange: nil
        )
    }

    private static func windowClassificationEntry() -> Entry {
        Entry(
            short: String(localized: "How the analysis window was chosen.", bundle: LanguageManager.appBundle),
            body: [
                String(localized: "A label for the window selection, not a statement about your nervous system. Organized Recovery: DFA α1 sat in the app's resting reference range (about 0.75–1.0) with a steady heart rate.", bundle: LanguageManager.appBundle),
                String(localized: "Flexible / Unconsolidated: α1 a little below that range. High Variability: α1 outside both. Peak Capacity: the window was picked for its highest HRV. Insufficient Data: too few clean beats to classify.", bundle: LanguageManager.appBundle)
            ].joined(separator: " "),
            typicalRange: nil
        )
    }

    /// The copy for a metric no glossary covers.
    static func unknownEntry() -> Entry {
        Entry(
            short: String(localized: "Engine Room metric — see Settings → Metric Guide for the full glossary.", bundle: LanguageManager.appBundle),
            body: String(localized: "This metric isn't yet covered in the per-metric guide. Settings → Metric Guide has the full reference.", bundle: LanguageManager.appBundle),
            typicalRange: nil
        )
    }
}

/// Long-press any metric to open the 'Compare to history' sheet.
///
/// Plots the selected metric across the user's last 30 reliable overnight
/// readings, with mean ±1 SD shown as a baseline band so the user can
/// see today's value in context. Reads from the lightweight session
/// archive so opening the sheet is fast (no rrSeries decode).
struct MetricCompareToHistorySheet: View {
    let metric: EngineRoomMetric
    let archive: SessionArchive
    @Environment(\.dismiss) private var dismiss

    struct Point: Identifiable, Equatable {
        let id: Date
        let date: Date
        let value: Double
    }

    /// The readings the chart plots, oldest first, and how many of the
    /// nights in the window could not be read. An unreadable night still
    /// takes its place in the window, so the window stays the user's most
    /// recent nights instead of reaching further back.
    struct HistoryPoints: Equatable {
        var points: [Point]
        var unreadable: Int
    }

    /// What one archive entry adds to the window.
    enum EntryReading: Equatable {
        case point(Point)
        case unreadable
        case notInWindow
    }

    /// How many recent overnight readings the chart covers.
    nonisolated static let windowNights = 30

    // Memoized via @State + .task: the archive walk decodes up to 30
    // sessions, so it runs once per sheet, off main, not per body recompute.
    @State private var pointsLoadCompleted = false
    @State private var history = HistoryPoints(points: [], unreadable: 0)

    private var pts: [Point] { history.points }

    var body: some View {
        NavigationStack {
            ScrollView {
                historyStack
                    .padding(20)
            }
            .background(AppTheme.background)
            .navigationTitle(Text(String(localized: "Compare to history", bundle: LanguageManager.appBundle)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { historyDoneToolbarItem }
            .task(id: metric) { await loadPoints() }
        }
    }

    private var historyStack: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: metric.localizedName)
                .scaledFont(size: 22, weight: .semibold)
                .foregroundStyle(AppTheme.textPrimary)
            Text(String(localized: "Last 30 readings", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
            historyChartSection
            unreadableNotice
        }
    }

    @ViewBuilder
    private var unreadableNotice: some View {
        if pointsLoadCompleted, history.unreadable > 0 {
            Text(String(localized: "\(history.unreadable) nights couldn't be read and are left out.", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The if-let unwraps satisfy the count >= 4 branch without a force unwrap
    /// (count < 4 paths take the first branch, leaving the chart branch with at
    /// least 4 readings — first and last are always present at that point).
    @ViewBuilder
    private var historyChartSection: some View {
        if !pointsLoadCompleted {
            historyLoadingRow
        } else if pts.count < 4 || pts.first == nil || pts.last == nil {
            // Localizable prose, not Text(verbatim:).
            Text(String(localized: "Need at least 4 readings with this metric to plot a comparison. Keep recording — the chart fills in as your archive grows.", bundle: LanguageManager.appBundle))
                .scaledFont(size: 14)
                .foregroundStyle(AppTheme.textSecondary)
                .padding(20)
        } else if let firstPt = pts.first, let lastPt = pts.last {
            historyChart(firstPt: firstPt, lastPt: lastPt)
            // Localizable prose, not Text(verbatim:).
            Text(String(localized: "Shaded band = mean ±1 SD across these readings. Dots outside the band are the days worth a closer look.", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundStyle(AppTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var historyLoadingRow: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(String(localized: "Loading history…", bundle: LanguageManager.appBundle))
                .scaledFont(size: 13)
                .foregroundStyle(AppTheme.textSecondary)
        }
        .padding(20)
    }

    /// Every reading as a dot, over a mean ±1 SD band — dots outside the band
    /// are the days worth a closer look.
    private func historyChart(firstPt: Point, lastPt: Point) -> some View {
        let mean = pts.map(\.value).reduce(0, +) / Double(pts.count)
        let sd = sqrt(pts.map { pow($0.value - mean, 2) }.reduce(0, +) / Double(pts.count))
        return Chart {
            spreadBand(firstPt: firstPt, lastPt: lastPt, mean: mean, sd: sd)
            RuleMark(y: .value("Mean", mean))
                .foregroundStyle(AppTheme.textTertiary.opacity(0.5))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            readingMarks(mean: mean, sd: sd)
        }
        .modifier(DateAxisRoom())
        .frame(height: 240)
    }

    private func spreadBand(firstPt: Point, lastPt: Point, mean: Double, sd: Double) -> some ChartContent {
        RectangleMark(
            xStart: .value("Start", firstPt.date),
            xEnd: .value("End", lastPt.date),
            yStart: .value("Lower", mean - sd),
            yEnd: .value("Upper", mean + sd)
        )
        .foregroundStyle(AppTheme.primary.opacity(0.08))
    }

    private func readingMarks(mean: Double, sd: Double) -> some ChartContent {
        ForEach(pts) { p in
            PointMark(
                x: .value("Date", p.date),
                y: .value(metric.englishKey, p.value)
            )
            .symbolSize(40)
            .foregroundStyle(p.value < mean - sd || p.value > mean + sd ? AppTheme.wongCaution : AppTheme.primary)
        }
    }

    @ToolbarContentBuilder
    private var historyDoneToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(String(localized: "Done", bundle: LanguageManager.appBundle)) { dismiss() }
        }
    }

    /// Off-main load on sheet present (and on metric change). Archive walk
    /// + lightweight session decodes happen on the cooperative pool; the result
    /// is published once, on main.
    private func loadPoints() async {
        let archiveCapture = archive
        let metricCapture = metric
        let loaded = await Task.detached(priority: .userInitiated) {
            Self.computePoints(metric: metricCapture, entries: archiveCapture.store.entries) {
                archiveCapture.retrieveLightweightOrLog($0)
            }
        }.value
        if Task.isCancelled { return }
        history = loaded
        pointsLoadCompleted = true
    }

    /// Walks the archive newest first and keeps the most recent
    /// `windowNights` reliable overnight readings, counting a night whose
    /// session could not be read as one of them. Workout, Quick and Breathe
    /// readings are left out so they cannot widen the ±1 SD band.
    /// `read` is the session read (nil when it failed).
    nonisolated static func computePoints(
        metric: EngineRoomMetric, entries: [SessionArchiveEntry], read: (UUID) -> HRVSession?
    ) -> HistoryPoints {
        var history = HistoryPoints(points: [], unreadable: 0)
        for entry in entries.sorted(by: { $0.date > $1.date }) {
            guard history.points.count + history.unreadable < windowNights else { break }
            switch reading(metric: metric, entry: entry, read: read) {
            case .point(let point): history.points.append(point)
            case .unreadable: history.unreadable += 1
            case .notInWindow: continue
            }
        }
        history.points.reverse()
        return history
    }

    /// Reliable overnight entries only. Fast path first: the metrics the
    /// index entry caches (`EngineRoomMetric.indexValue`); otherwise a
    /// lightweight session read. A night that has no value for the metric
    /// is not in the window.
    nonisolated static func reading(
        metric: EngineRoomMetric, entry: SessionArchiveEntry, read: (UUID) -> HRVSession?
    ) -> EntryReading {
        guard entry.sessionType == .overnight, entry.isReliableForHRVAggregates else { return .notInWindow }
        if let value = metric.indexValue(entry) {
            return .point(Point(id: entry.date, date: entry.date, value: value))
        }
        guard let session = read(entry.sessionId) else { return .unreadable }
        guard let value = session.analysisResult.flatMap(metric.historyValue) else { return .notInWindow }
        return .point(Point(id: entry.date, date: entry.date, value: value))
    }
}

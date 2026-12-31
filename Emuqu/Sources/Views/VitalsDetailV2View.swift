import Charts
import SwiftUI

/// Vitals detail: the Vitals component of the Recovery Score (15% in the
/// full tier, none in Comeback mode), surfaced as a first-class concept.
///
/// Layout (top to bottom):
///   1. Title "Vitals"
///   2. Status banner — Normal / Watch / Elevated + one-line summary
///   3. 4 expandable rows: Resting HR, Respiratory rate, Wrist temp, SpO₂
///   4. 30-day trend chart — overnight sleep HR and respiratory rate
///   5. "Why vitals matter" card
struct VitalsDetailV2View: View {
    let vitals: RecoveryVitals?
    let recentSessions: [HRVSession]
    let temperatureUnit: TemperatureUnit

    @Environment(RRCollector.self) private var collector
    @State private var expandedRow: Row?
    /// Late-arriving HealthKit vitals (resp rate / temp / SpO₂ are
    /// written minutes-to-hours after sleep ends — so the snapshot
    /// frozen at session acceptance is often missing them). Refreshed
    /// on appear and merged with the passed-in `vitals`.
    @State private var refreshedVitals: RecoveryVitals?

    enum Row: Hashable {
        case rhr, respRate, temp, spo2
    }

    /// Per-field merge with an authoritative override for sleep HR.
    ///
    /// **Sleep-HR priority:** ALWAYS prefer the
    /// analysis-window meanHR from the most recent session. That value
    /// is the strap's nocturnal mean during the SELECTED window — same
    /// physiology `BaselineTracker.meanHRBaseline` is built from, so
    /// the user's deviation read is apples-to-apples. Sessions
    /// whose `vitalsSnapshot.restingHeartRate` was frozen with Apple's
    /// daytime RHR MUST be
    /// overridden here at view time, otherwise the row keeps reading
    /// 66 bpm even when the real nocturnal mean is ~50.
    ///
    /// Other fields just merge fresh ↔ stored; first non-nil wins. The stored
    /// vitals come from the same night as the heart rate, so the banner
    /// never judges two nights together; the passed-in `vitals` stand in
    /// only when there is no overnight reading at all.
    private var effectiveVitals: RecoveryVitals? {
        // Strap-derived nocturnal mean from the latest session's analysis
        // window. Wins over both stored and fresh (Apple) RHR samples.
        Self.mergedVitals(
            stored: latestOvernight.map(\.vitalsWithSleepHeartRate) ?? vitals,
            fresh: refreshedVitals,
            strapHR: Self.strapMeanHR(of: latestOvernight)
        )
    }

    /// The strap's nocturnal mean HR from a session's analysis window, nil
    /// when there is none, it is an estimate (an Elite HRV summary with no
    /// mean HR), or the recording is unusable for HRV: an analysis that found
    /// no heart rate stores 0, which must not win the merge or plot as 0 bpm,
    /// and an awake recording's heart rate is not a sleep HR. The rule every
    /// detail screen applies (`HRVSession.strapSleepHeartRate`).
    nonisolated static func strapMeanHR(of session: HRVSession?) -> Double? {
        session?.strapSleepHeartRate
    }

    /// The one merge rule for a night's vitals on the detail screens: the
    /// strap's nocturnal mean HR wins, then the stored snapshot's, then the
    /// fresh HealthKit one; every other field takes fresh before stored. Nil
    /// when there is nothing at all, so the empty-state copy fires.
    static func mergedVitals(stored: RecoveryVitals?, fresh: RecoveryVitals?, strapHR: Double?) -> RecoveryVitals? {
        let mergedRHR = strapHR ?? stored?.restingHeartRate ?? fresh?.restingHeartRate
        if fresh == nil && stored == nil {
            return mergedRHR.map(heartRateOnlyVitals)
        }
        return RecoveryVitals(
            respiratoryRate: fresh?.respiratoryRate ?? stored?.respiratoryRate,
            respiratoryRateBaseline: fresh?.respiratoryRateBaseline ?? stored?.respiratoryRateBaseline,
            oxygenSaturation: fresh?.oxygenSaturation ?? stored?.oxygenSaturation,
            oxygenSaturationMin: fresh?.oxygenSaturationMin ?? stored?.oxygenSaturationMin,
            wristTemperature: fresh?.wristTemperature ?? stored?.wristTemperature,
            wristTemperatureBaseline: fresh?.wristTemperatureBaseline ?? stored?.wristTemperatureBaseline,
            restingHeartRate: mergedRHR
        )
    }

    /// The strap gave us a nocturnal mean but HealthKit has nothing else —
    /// show the heart rate alone rather than an empty card.
    private static func heartRateOnlyVitals(_ restingHeartRate: Double) -> RecoveryVitals {
        RecoveryVitals(
            respiratoryRate: nil, respiratoryRateBaseline: nil,
            oxygenSaturation: nil, oxygenSaturationMin: nil,
            wristTemperature: nil, wristTemperatureBaseline: nil,
            restingHeartRate: restingHeartRate
        )
    }

    /// The newest overnight reading. `recentSessions` also holds workouts and
    /// quick readings, whose mean HR is not a sleep heart rate.
    private var latestOvernight: HRVSession? {
        DashboardSessionPolicy.latestOvernightComplete(in: recentSessions, calendar: .current)
    }

    private var status: VitalsBannerStatus {
        guard let v = effectiveVitals, !v.isEmpty else { return .noData }
        return Self.bannerStatus(v)
    }

    /// Counts what was actually judged against a range: respiratory rate and
    /// wrist temperature against their baselines, SpO₂ against 95%. One flag
    /// is Watch, two or more Elevated. Resting heart rate has no range on this
    /// screen, so a night where none of the three could be judged is
    /// `.notCompared`, not Normal.
    static func bannerStatus(_ v: RecoveryVitals) -> VitalsBannerStatus {
        let flagged = [v.isRespiratoryElevated, v.isTemperatureElevated, v.isSpO2Concerning].filter { $0 }.count
        let judged = [v.respiratoryDeviation, v.wristTemperatureDeviation, v.oxygenSaturation].compactMap { $0 }.count
        switch flagged {
        case 0: return judged == 0 ? .notCompared : .normal
        case 1: return .watch
        default: return .elevated
        }
    }

    enum VitalsBannerStatus {
        case normal, watch, elevated, notCompared, noData

        var word: String {
            switch self {
            case .normal: String(localized: "Normal", bundle: LanguageManager.appBundle)
            case .watch: String(localized: "Watch", bundle: LanguageManager.appBundle)
            case .elevated: String(localized: "Elevated", bundle: LanguageManager.appBundle)
            case .notCompared: String(localized: "No baseline yet", bundle: LanguageManager.appBundle)
            case .noData: String(localized: "No data", bundle: LanguageManager.appBundle)
            }
        }

        var glyph: String {
            switch self {
            case .normal: "checkmark.seal.fill"
            case .watch: "exclamationmark.circle.fill"
            case .elevated: "exclamationmark.triangle.fill"
            case .notCompared, .noData: "circle.dashed"
            }
        }

        @MainActor var color: Color {
            switch self {
            case .normal: AppTheme.wongOptimal
            case .watch: AppTheme.wongCaution
            case .elevated: AppTheme.wongAttention
            case .notCompared, .noData: AppTheme.textTertiary
            }
        }

        // One line per status, shown under the banner word.
        var summary: String {
            switch self {
            case .normal: String(localized: "All vitals within your usual range.", bundle: LanguageManager.appBundle)
            // "Outside", not "above": a low SpO₂ alone also lands here.
            case .watch: String(localized: "One vital is outside your usual range. Worth noting.", bundle: LanguageManager.appBundle)
            case .elevated: String(localized: "Multiple vitals are above your baseline. Common causes are a hard week, short sleep, alcohol or a warm room, and sometimes the start of an illness.", bundle: LanguageManager.appBundle)
            case .notCompared: String(localized: "None of these vitals can be compared with your usual range yet.", bundle: LanguageManager.appBundle)
            case .noData: String(localized: "No vitals data yet. Apple Watch overnight gives the most signal.", bundle: LanguageManager.appBundle)
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                statusBanner
                rowsSection
                trendChart
                whyCard
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 18)
        }
        .background(AppTheme.background.ignoresSafeArea())
        .navigationTitle(Text(String(localized: "Vitals", bundle: LanguageManager.appBundle)))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: latestOvernight?.id) {
            await refreshVitals()
        }
        .onChange(of: collector.morningCoordination.vitalsDataVersion) { _, _ in Task { await refreshVitals() } }
    }

    /// Re-pull vitals from HealthKit on appear, and again when HealthKit
    /// delivers new vitals (`MorningCoordination.vitalsDataVersion`). Apple writes overnight
    /// vitals (resp rate / SpO₂ / wrist temp) minutes-to-hours AFTER
    /// sleep ends, so the snapshot frozen at acceptance frequently
    /// misses them. Doing the fetch here lets older sessions display
    /// correctly without requiring a re-acceptance pass.
    @MainActor
    private func refreshVitals() async {
        guard let latest = latestOvernight else { return }
        let referenceDate = latest.endDate ?? latest.startDate
        let strapHR = Self.strapMeanHR(of: latest)
        let fresh = await collector.healthKit.vitals
            .fetchRecoveryVitals(relativeTo: referenceDate)
            .withStrapNocturnalRHR(strapHR)
        if !fresh.isEmpty {
            refreshedVitals = fresh
        }
    }

    // MARK: - Banner

    private var statusBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: status.glyph)
                .scaledFont(size: 22, weight: .semibold)
                .foregroundStyle(status.color)
                .frame(width: 28, height: 28)
            statusCopy
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(statusBackground)
    }

    private var statusCopy: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: status.word)
                .scaledFont(size: 18, weight: .semibold)
                .foregroundStyle(AppTheme.textPrimary)
            Text(verbatim: status.summary)
                .scaledFont(size: 14)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var statusBackground: some View {
        RoundedRectangle(cornerRadius: 16)
            .fill(AppTheme.cardBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(status.color.opacity(0.2), lineWidth: 1)
            )
    }

    // MARK: - Rows

    private var rowsSection: some View {
        VStack(spacing: 10) {
            row(.rhr, label: String(localized: "Sleep heart rate", bundle: LanguageManager.appBundle), value: rhrValue, deviation: rhrDeviation)
            row(.respRate, label: String(localized: "Respiratory rate", bundle: LanguageManager.appBundle), value: respRateValue, deviation: respRateDeviation)
            row(.temp, label: String(localized: "Wrist temperature", bundle: LanguageManager.appBundle), value: tempValue, deviation: tempDeviation)
            row(.spo2, label: "SpO₂", value: spo2Value, deviation: spo2Deviation)
        }
    }

    private func row(_ key: Row, label: String, value: String, deviation: String) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                expandedRow = expandedRow == key ? nil : key
            }
        } label: {
            rowLabel(key, label: label, value: value, deviation: deviation)
        }
        .buttonStyle(.plain)
    }

    private func rowLabel(_ key: Row, label: String, value: String, deviation: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            rowHeader(label: label, value: value)
            Text(verbatim: deviation)
                .scaledFont(size: 13)
                .foregroundStyle(AppTheme.textTertiary)
            if expandedRow == key {
                Text(verbatim: explanation(for: key))
                    .scaledFont(size: 13)
                    .foregroundStyle(AppTheme.textSecondary)
                    .padding(.top, 6)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(AppTheme.cardBackground)
        )
    }

    private func rowHeader(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: label)
                .scaledFont(size: 15, weight: .medium)
                .foregroundStyle(AppTheme.textSecondary)
            Spacer()
            Text(verbatim: value)
                .scaledFont(size: 18, weight: .semibold, design: .rounded, monospacedDigit: true)
                .foregroundStyle(AppTheme.textPrimary)
        }
    }

    // MARK: - Field formatters

    private var rhrValue: String {
        effectiveVitals?.restingHeartRate.map { String(localized: "\(Int($0.rounded())) bpm", bundle: LanguageManager.appBundle) } ?? "—"
    }

    private var rhrDeviation: String {
        guard effectiveVitals?.restingHeartRate != nil else { return String(localized: "No data", bundle: LanguageManager.appBundle) }
        // The label tells the user WHICH source produced the number.
        // Only the strap-meanHR path is apples-to-apples with the
        // baseline; the HK fallback is daytime-rest physiology, which
        // is a different signal and should be labeled honestly so the
        // user doesn't trust a stale comparison.
        if rhrIsStrapDerived {
            return String(localized: "Strap-derived nocturnal mean (analysis window)", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Apple Watch resting HR (daytime sample — not nocturnal)", bundle: LanguageManager.appBundle)
    }

    /// Whether the heart rate shown is a strap's nocturnal mean. With an
    /// overnight reading it is when that reading has one, since it wins the
    /// merge. Without one the figure is the passed-in snapshot's, which
    /// session acceptance sets to the strap mean when the session had one:
    /// it counts as strap when the snapshot's own rule
    /// (`RecoveryVitals.restingHeartRateIsStrapSleepHR`) says it is the mean
    /// HR of a session carrying that same snapshot.
    private var rhrIsStrapDerived: Bool {
        if let latest = latestOvernight {
            return (latest.analysisResult?.timeDomain.meanHR ?? 0) > 0
        }
        guard let snapshot = vitals, snapshot.restingHeartRate != nil else { return false }
        return recentSessions.contains {
            $0.vitalsSnapshot == snapshot && snapshot.restingHeartRateIsStrapSleepHR($0.analysisResult?.timeDomain.meanHR)
        }
    }

    private var respRateValue: String {
        effectiveVitals?.respiratoryRate.map { String(format: NSLocalizedString("%.1f br/min", bundle: LanguageManager.appBundle, comment: ""), locale: LanguageManager.appLocale, $0) } ?? "—"
    }

    private var respRateDeviation: String {
        guard let dev = effectiveVitals?.respiratoryDeviation else { return String(localized: "No baseline yet", bundle: LanguageManager.appBundle) }
        let sign = dev >= 0 ? "+" : ""
        if abs(dev) < 0.5 { return String(localized: "Within range", bundle: LanguageManager.appBundle) }
        return String(localized: "\(sign)\(String(format: "%.1f", locale: LanguageManager.appLocale, dev)) vs baseline", bundle: LanguageManager.appBundle)
    }

    /// Tonight against the personal baseline; "—" without one, since the raw
    /// reading is offset from a population 36.5 °C, not from the user.
    private var tempValue: String {
        guard let t = effectiveVitals?.wristTemperatureDeviation else { return "—" }
        switch temperatureUnit {
        case .celsius:    return String(format: "%+.1f°C", locale: LanguageManager.appLocale, t)
        case .fahrenheit: return String(format: "%+.1f°F", locale: LanguageManager.appLocale, t * 9 / 5)
        }
    }

    private var tempDeviation: String {
        guard let t = effectiveVitals?.wristTemperatureDeviation else { return tempUnavailableReason }
        if abs(t) < 0.3 { return String(localized: "Within range", bundle: LanguageManager.appBundle) }
        return String(localized: "Deviation from your personal baseline", bundle: LanguageManager.appBundle)
    }

    private var tempUnavailableReason: String {
        effectiveVitals?.wristTemperature == nil
            ? String(localized: "No data", bundle: LanguageManager.appBundle)
            : String(localized: "No baseline yet", bundle: LanguageManager.appBundle)
    }

    private var spo2Value: String {
        effectiveVitals?.oxygenSaturation.map { "\(Int($0.rounded()))%" } ?? "—"
    }

    private var spo2Deviation: String {
        guard let v = effectiveVitals?.oxygenSaturation else {
            // The full Apple-Watch /
            // Masimo / Sleep-Focus explainer is three lines and would
            // dominate the row. Collapsed to a compact "Not measured
            // · Why?" line; the long-form explanation lives in
            // the expanded disclosure (see `explanation(for: .spo2)`)
            // so a user who wants the why can tap to expand without
            // it competing for the row's attention.
            return String(localized: "Not measured · tap to learn why", bundle: LanguageManager.appBundle)
        }
        if spo2PenaltyInScore { return String(localized: "Below 95% — flat -10 score penalty applied", bundle: LanguageManager.appBundle) }
        if v < RecoveryVitals.concerningSpO2Below { return String(localized: "Below 95% — not in the current score, so no penalty applied", bundle: LanguageManager.appBundle) }
        return String(localized: "95% or above — no penalty", bundle: LanguageManager.appBundle)
    }

    /// Whether the latest overnight score carries the SpO₂ deduction, read
    /// from what the score stored rather than from the SpO₂ on this screen: a
    /// reading HealthKit writes after scoring never reached the score. Scores
    /// without a stored breakdown fall back to the snapshot they were
    /// computed from.
    private var spo2PenaltyInScore: Bool {
        guard let latest = latestOvernight else { return false }
        return latest.scoreBreakdown?.spo2PenaltyApplied ?? (latest.vitalsSnapshot?.isSpO2Concerning ?? false)
    }

    private func explanation(for key: Row) -> String {
        switch key {
        case .rhr: return rhrExplanation()
        case .respRate:
            return String(
                localized: "Overnight respiratory rate above your usual baseline most often follows hard training, alcohol, a warm room, altitude or stress, and sometimes comes with the start of a respiratory illness. On its own it is weak evidence either way.",
                bundle: LanguageManager.appBundle
            )
        case .temp:
            let notable = wristTemperatureThreshold(ScoringWeights.Vitals.temperatureBandMildCelsius, unit: temperatureUnit)
            return String(localized: "Wrist temperature deviation above +\(notable) is worth noting. It commonly follows alcohol, a warm room or heavy bedding, a hard late workout, or the menstrual cycle, and sometimes comes with the start of an illness. Cooler-than-baseline readings (negative deviation) aren't penalized; they typically reflect bedroom temperature, lighter bedding, or deeper slow-wave sleep where core temp drops naturally.", bundle: LanguageManager.appBundle)
        case .spo2: return spo2Explanation()
        }
    }

    /// Reflects which source produced the value — see `rhrDeviation` for the
    /// source detection.
    private func rhrExplanation() -> String {
        if rhrIsStrapDerived {
            return String(localized: "Sleep HR is the strap's mean HR within the overnight analysis window selected for HRV — the same nocturnal physiology your baseline of up to 60 nights is built from. Apple's 'sleeping HR' (median across the whole sleep period) may read differently because it covers all sleep stages, including REM where HR rises briefly.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Without a strap recording, this falls back to Apple Watch's resting HR sample — which is taken during quiet daytime windows, not overnight. It's a different signal from your strap-derived baseline, so day-to-day comparisons may run high. Wear the strap at night to get the apples-to-apples nocturnal number.", bundle: LanguageManager.appBundle)
    }

    /// Carries the long-form Apple Watch / Masimo context, kept out of the
    /// row's deviation line — a user reaches it by tapping the row when
    /// they want the "why no reading" answer.
    private func spo2Explanation() -> String {
        guard effectiveVitals?.oxygenSaturation != nil else {
            return String(localized: "Apple Watch takes overnight SpO₂ automatically when Blood Oxygen + Background Measurements + Sleep Focus are all on. The app cannot trigger a reading — that's hardware-controlled by watchOS. On US Series 9 / Ultra 2 / Series 10 sold after January 2024, Blood Oxygen is measured on the Watch and calculated on the paired iPhone after the Masimo patent ruling; if a reading never appears, update both to the latest software.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Below 95% triggers a flat -10 penalty on your composite (separate from the 15% vitals factor). At sea level, sustained <95% is unusual for a healthy person.", bundle: LanguageManager.appBundle)
    }

    // MARK: - 30-day trend chart

    private var trendChart: some View {
        ChartCard(title: String(localized: "30-day trend", bundle: LanguageManager.appBundle), aspectRatio: 16.0 / 9.0) {
            trendContent(buildTrend())
        }
    }

    @ViewBuilder
    private func trendContent(_ series: [TrendPoint]) -> some View {
        if series.isEmpty {
            EmptyState(
                glyph: "chart.xyaxis.line",
                headline: String(localized: "No trend data yet", bundle: LanguageManager.appBundle),
                message: String(localized: "Trend appears once you've logged enough overnight sessions with vitals.", bundle: LanguageManager.appBundle)
            )
        } else {
            trendPlot(series)
        }
    }

    /// Sleep HR (~45-70 bpm) and respiratory rate (~12-20 br/min) each get
    /// their own chart and Y scale; on one shared axis the breathing line is
    /// pressed flat.
    private func trendPlot(_ series: [TrendPoint]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            seriesChart(series.filter { $0.metric == Self.rhrSeries }, name: Self.rhrSeries, color: AppTheme.wongAttention)
                .accessibilityChartDescriptor(trendAudioDescriptor(series))
            seriesChart(series.filter { $0.metric == Self.respSeries }, name: Self.respSeries, color: AppTheme.wongGood)
        }
    }

    /// One metric's line, captioned with its name, on a Y scale fitted to its
    /// own values. Nothing when the metric has no points.
    @ViewBuilder
    private func seriesChart(_ points: [TrendPoint], name: String, color: Color) -> some View {
        if let low = points.map(\.value).min(), let high = points.map(\.value).max() {
            Text(verbatim: name)
                .scaledFont(size: 12, weight: .medium)
                .foregroundStyle(color)
            seriesPlot(points, name: name, color: color, yDomain: (low - 1)...(high + 1))
                .expandableChart(
                    title: name,
                    readings: points.map { ChartReading(date: $0.date, text: ChartReading.number($0.value), values: [$0.value]) },
                    legend: [ChartLegendItem(mark: .line, color: color, label: name)]
                ) {
                    seriesPlot(points, name: name, color: color, yDomain: (low - 1)...(high + 1))
                }
        }
    }

    private func seriesPlot(_ points: [TrendPoint], name: String, color: Color, yDomain: ClosedRange<Double>) -> some View {
        Chart(points) { p in
            LineMark(x: .value("Date", p.date), y: .value(name, p.value))
                .foregroundStyle(color)
        }
        .modifier(DateAxisRoom())
        .chartYScale(domain: yDomain)
        .chartYAxis { AxisMarks(position: .leading) }
    }

    private func trendAudioDescriptor(_ series: [TrendPoint]) -> some AXChartDescriptorRepresentable {
        AudioGraphDescriptor.line(
            title: String(localized: "Vitals 30-day trend (sleep heart rate)", bundle: LanguageManager.appBundle),
            xLabel: String(localized: "Date", bundle: LanguageManager.appBundle),
            yLabel: String(localized: "Sleep HR (bpm)", bundle: LanguageManager.appBundle),
            points: series
                .filter { $0.metric == Self.rhrSeries }
                .map { (date: $0.date, value: $0.value) }
        )
    }

    /// Series names double as the chart legend, so they are localized.
    private static var rhrSeries: String { String(localized: "RHR", bundle: LanguageManager.appBundle) }
    private static var respSeries: String { String(localized: "Resp", bundle: LanguageManager.appBundle) }

    /// Identified by metric and night, so a rebuilt series keeps its
    /// identities and the chart diffs rather than re-inserting every point.
    private struct TrendPoint: Identifiable {
        let date: Date
        let metric: String
        let value: Double
        var id: String { "\(metric)-\(date.timeIntervalSince1970)" }
    }

    /// One overnight reading per night for the last 30 days, picked by
    /// `DashboardSessionPolicy.sessionForDay` (reliable for HRV aggregates,
    /// the longest when a night has several). Each night's heart rate is the
    /// strap's nocturnal mean, the same number the Sleep heart rate row
    /// shows. A night without one has no point: Apple's daytime resting HR
    /// is another measure and would not belong on the same line.
    private func buildTrend() -> [TrendPoint] {
        var out: [TrendPoint] = []
        for s in trendNights() {
            let v = s.vitalsSnapshot
            if let rhr = Self.strapMeanHR(of: s) {
                out.append(TrendPoint(date: s.startDate, metric: Self.rhrSeries, value: rhr))
            }
            if let resp = v?.respiratoryRate {
                out.append(TrendPoint(date: s.startDate, metric: Self.respSeries, value: resp))
            }
        }
        return out.sorted { $0.date < $1.date }
    }

    /// The overnight reading the policy picks for each of the last 30 days.
    private func trendNights() -> [HRVSession] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return (0 ..< 30).compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: today)
                .flatMap { DashboardSessionPolicy.sessionForDay($0, in: recentSessions, calendar: calendar) }
                .flatMap { $0.sessionType == .overnight ? $0 : nil }
        }
    }

    // MARK: - Why vitals matter

    private var whyCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: String(localized: "Why vitals matter", bundle: LanguageManager.appBundle))
                .scaledFont(size: 15, weight: .semibold)
                .foregroundStyle(AppTheme.textPrimary)
            Text(verbatim: String(localized: "HRV is your core recovery signal. Sleep is the lever you can move tonight. Vitals add overnight heart rate, breathing rate and temperature, which can shift on nights when HRV does not.", bundle: LanguageManager.appBundle))
                .scaledFont(size: 13)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            fitnessAdaptationNote
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(AppTheme.sectionTint)
        )
    }

    /// A sustained DOWN trend in sleep HR over
    /// weeks is most often a fitness-adaptation signal (the heart pumps more
    /// blood per beat, so the baseline rate falls). Without this line a falling
    /// line on the chart can read as "something's wrong" when the more likely
    /// story is "you're getting fitter."
    private var fitnessAdaptationNote: some View {
        Text(verbatim: String(localized: "Falling sleep HR over weeks usually means improving aerobic fitness — the heart's stroke volume goes up so it can do the same work at a lower rate.", bundle: LanguageManager.appBundle))
            .scaledFont(size: 13)
            .foregroundStyle(AppTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 2)
    }
}

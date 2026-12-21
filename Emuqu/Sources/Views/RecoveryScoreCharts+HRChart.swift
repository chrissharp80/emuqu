// The overnight heart-rate chart: the strap (or Apple Health) HR trace with
// its hover pill.

import Charts
import SwiftUI

extension RecoveryScoreCharts {
    var heartRateOvernightChart: some View {
        ChartCard(title: String(localized: "Heart rate overnight", bundle: LanguageManager.appBundle), unitLabel: String(localized: "bpm", bundle: LanguageManager.appBundle)) {
            hrChart
        }
    }

    // Cached series, same hoist as `hrvChart` above: calling
    // `buildHRSeries()` here would re-run it on every body evaluation
    // (every `hrHoverDate` scrub tick included).
    @ViewBuilder
    var hrChart: some View {
        let series = hrChartSeries
        if series.isEmpty {
            hrChartPlaceholder
        } else {
            hrChartCanvas(series)
        }
    }

    // Same flakiness fix as the HRV chart — show a spinner
    // while the background full-RR reload + HK gap-fill is
    // still running. EmptyState only after we've actually
    // finished trying to load.
    @ViewBuilder
    private var hrChartPlaceholder: some View {
        if !didCompleteInitialLoad {
            hrChartLoading
        } else {
            hrChartEmptyState
        }
    }

    private var hrChartLoading: some View {
        VStack(spacing: 12) {
            ProgressView().tint(AppTheme.primary)
            Text(String(localized: "Loading HR trace…", bundle: LanguageManager.appBundle))
                .scaledFont(size: 12)
                .foregroundStyle(AppTheme.textTertiary)
        }
        .frame(maxWidth: .infinity, minHeight: 160)
    }

    private var hrChartEmptyState: some View {
        EmptyState(
            glyph: "heart.fill",
            headline: String(localized: "No overnight HR trace", bundle: LanguageManager.appBundle),
            message: String(localized: "The strap's beat-by-beat recording isn't in this session's stored data. (Older sessions sometimes have the analysis result without the raw stream.)", bundle: LanguageManager.appBundle)
        )
    }

    private func hrChartCanvas(_ series: [HRPoint]) -> some View {
        let minHR = series.map(\.hr).min() ?? 0
        let maxHR = series.map(\.hr).max() ?? 100
        let selected = nearestPoint(to: hrHoverDate, in: series, at: \.time)
        return Chart {
            hrLineMarks(series)
            hrSelectionMarks(selected)
        }
        .chartYScale(domain: max(0, minHR - 5)...maxHR + 5)
        .chartYAxis { AxisMarks(position: .leading) }
        .modifier(OvernightTimeAxis(domain: sessionXScaleDomain()))
        .chartXSelection(value: $hrHoverDate)
        .chartOverlay { proxy in hrHoverPill(proxy: proxy, selected: selected) }
        .accessibilityChartDescriptor(hrAudioDescriptor(series))
    }

    @ViewBuilder
    private func hrHoverPill(proxy: ChartProxy, selected: HRPoint?) -> some View {
        if let selected {
            valuePill(
                text: String(localized: "\(Int(selected.hr.rounded())) bpm", bundle: LanguageManager.appBundle),
                sub: shortTimeFormatter.string(from: selected.time),
                proxy: proxy,
                date: selected.time
            )
        }
    }
}

/// One line per run (`SeriesRuns`): none across a hole in the night.
private func hrLineMarks(_ series: [RecoveryScoreCharts.HRPoint]) -> some ChartContent {
    let runs = SeriesRuns.runs(of: series.map(\.time), maxGap: SeriesRuns.overnightMaxGapSeconds)
    return ForEach(Array(series.enumerated()), id: \.element.id) { index, p in
        LineMark(
            x: .value("Time", p.time),
            y: .value("HR", p.hr),
            series: .value("Run", runs[index])
        )
        .foregroundStyle(AppTheme.wongAttention.opacity(0.7))
    }
}

@ChartContentBuilder
@MainActor
private func hrSelectionMarks(_ selected: RecoveryScoreCharts.HRPoint?) -> some ChartContent {
    if let selected {
        RuleMark(x: .value("Time", selected.time))
            .foregroundStyle(AppTheme.textTertiary.opacity(0.4))
            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4]))
        PointMark(
            x: .value("Time", selected.time),
            y: .value("HR", selected.hr)
        )
        .foregroundStyle(AppTheme.wongAttention)
        .symbolSize(80)
    }
}

private func hrAudioDescriptor(_ series: [RecoveryScoreCharts.HRPoint]) -> some AXChartDescriptorRepresentable {
    AudioGraphDescriptor.line(
        title: String(localized: "Heart rate overnight", bundle: LanguageManager.appBundle),
        xLabel: String(localized: "Time", bundle: LanguageManager.appBundle),
        yLabel: String(localized: "Heart rate (bpm)", bundle: LanguageManager.appBundle),
        points: series.map { (date: $0.time, value: $0.hr) }
    )
}

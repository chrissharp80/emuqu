// The overnight HRV chart: the rolling-RMSSD trace over the organized-recovery
// zones, the analysis window and its headline rule, the pick preview and hover pill.

import Charts
import SwiftUI

extension RecoveryScoreCharts {
    var hrvOvernightChart: some View {
        ChartCard(title: String(localized: "HRV overnight (rolling RMSSD)", bundle: LanguageManager.appBundle), unitLabel: String(localized: "ms", bundle: LanguageManager.appBundle)) {
            hrvChart
        }
    }

    // Reads the cached series (computed once per
    // session load in `rebuildChartSeries()`) instead of calling
    // `buildRMSSDSeries()` here; a builder here runs on every
    // body evaluation — including every hover tick, because
    // `hrvHoverDate` is @State — re-walking the full beat stream
    // per scrub frame.
    @ViewBuilder
    var hrvChart: some View {
        let series = rmssdChartSeries
        if series.isEmpty {
            hrvChartPlaceholder
        } else {
            hrvChartContent(series)
        }
    }

    // Until the background full-RR
    // reload completes, lightweight sessions have no series
    // even though the data is on disk. Show a spinner —
    // an EmptyState flashing for a beat before the reload
    // lands is what "charts not populating reliably"
    // looks like to the user.
    @ViewBuilder
    private var hrvChartPlaceholder: some View {
        if !didCompleteInitialLoad {
            hrvChartLoading
        } else {
            hrvChartEmptyState
        }
    }

    private var hrvChartLoading: some View {
        VStack(spacing: 12) {
            ProgressView().tint(AppTheme.primary)
            Text(String(localized: "Loading HRV trace…", bundle: LanguageManager.appBundle))
                .scaledFont(size: 12)
                .foregroundStyle(AppTheme.textTertiary)
        }
        .frame(maxWidth: .infinity, minHeight: 180)
    }

    private var hrvChartEmptyState: some View {
        EmptyState(
            glyph: "waveform.path.ecg",
            headline: String(localized: "No overnight HRV trace", bundle: LanguageManager.appBundle),
            message: String(localized: "Raw RR data isn't available for this session — the per-window RMSSD chart needs the strap recording's beat stream.", bundle: LanguageManager.appBundle)
        )
    }

    @ViewBuilder
    private func hrvChartContent(_ series: [RMSSDPoint]) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            // Above the plot: on the rule itself the trace ran through it.
            if analysisWindowDateRange != nil { hrvHeadlineLabel }
            hrvChartCanvas(series, selected: nearestPoint(to: hrvHoverDate, in: series, at: \.time))
        }
        hrvPickWindowSlot
    }

    private func hrvChartCanvas(_ series: [RMSSDPoint], selected: RMSSDPoint?) -> some View {
        Chart {
            hrvZoneBands
            hrvWindowMarks
            hrvPreviewMarks
            hrvLineMarks(series)
            hrvSelectionMarks(selected)
        }
        .chartYAxis { AxisMarks(position: .leading) }
        // The X domain is the full session window so the user can SEE that
        // data exists past the last RMSSD point (the rolling-RMSSD trace may
        // end early when the artifact gate fails on late windows — typically
        // because the user started moving around 3-4 AM). The HR chart below
        // uses the same axis so the two stay visually aligned.
        .modifier(OvernightTimeAxis(domain: sessionXScaleDomain()))
        .chartXSelection(value: $hrvHoverDate)
        .chartOverlay { proxy in hrvHoverPill(proxy: proxy, selected: selected) }
        .accessibilityChartDescriptor(hrvAudioDescriptor(series))
    }

    // Organized-recovery zones — the green tint that lets
    // the user SEE where parasympathetic recovery happened.
    // Drawn first so the analysis-window
    // band sits on top and stays visually dominant.
    private var hrvZoneBands: some ChartContent {
        ForEach(Array(organizedZoneDateRanges.enumerated()), id: \.offset) { _, range in
            RectangleMark(
                xStart: .value("Zone start", range.start),
                xEnd: .value("Zone end", range.end)
            )
            .foregroundStyle(AppTheme.wongGood.opacity(0.18))
        }
    }

    // Selected analysis window (commits after reanalysis).
    @ChartContentBuilder
    private var hrvWindowMarks: some ChartContent {
        if let windowRange = analysisWindowDateRange {
            RectangleMark(
                xStart: .value("Window start", windowRange.start),
                xEnd: .value("Window end", windowRange.end)
            )
            .foregroundStyle(AppTheme.wongOptimal.opacity(0.32))
            hrvHeadlineRule
        }
    }

    private var hrvHeadlineRule: some ChartContent {
        RuleMark(y: .value("Headline RMSSD", result.timeDomain.rmssd))
            .foregroundStyle(AppTheme.wongOptimal.opacity(0.55))
            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
    }

    private var hrvHeadlineLabel: some View {
        Text(String(localized: "Window: \(Int(result.timeDomain.rmssd.rounded())) ms", bundle: LanguageManager.appBundle))
            .scaledFont(size: 10, weight: .semibold, monospacedDigit: true)
            .foregroundStyle(AppTheme.wongOptimalText)
    }

    // Live preview window — drawn while the user drags the
    // Pick Window slider beneath the chart. Dashed border +
    // lighter fill so it reads as "tentative" vs the
    // committed analysis window.
    @ChartContentBuilder
    private var hrvPreviewMarks: some ChartContent {
        if let previewRange = previewWindowDateRange, previewWindowMs != nil {
            RectangleMark(
                xStart: .value("Preview start", previewRange.start),
                xEnd: .value("Preview end", previewRange.end)
            )
            .foregroundStyle(AppTheme.primary.opacity(0.22))
            RuleMark(x: .value("Preview center", previewRange.center))
                .foregroundStyle(AppTheme.primary.opacity(0.7))
                .lineStyle(StrokeStyle(lineWidth: 2, dash: [4, 3]))
        }
    }

    @ViewBuilder
    private func hrvHoverPill(proxy: ChartProxy, selected: RMSSDPoint?) -> some View {
        if let selected {
            valuePill(
                text: String(localized: "\(Int(selected.rmssd.rounded())) ms", bundle: LanguageManager.appBundle),
                sub: shortTimeFormatter.string(from: selected.time),
                proxy: proxy,
                date: selected.time
            )
        }
    }

    /// Convert `result.organizedRecoveryZones` (or the on-demand fallback)
    /// to chart-friendly `(Date, Date)` pairs.
    var organizedZoneDateRanges: [(start: Date, end: Date)] {
        organizedZoneRanges.map { range in
            (start: session.clockTime(forTMs: range.startMs, series: rrSeries), end: session.clockTime(forTMs: range.endMs, series: rrSeries))
        }
    }
}

/// One line per run (`SeriesRuns`): none across a hole in the night.
private func hrvLineMarks(_ series: [RecoveryScoreCharts.RMSSDPoint]) -> some ChartContent {
    let runs = SeriesRuns.runs(of: series.map(\.time), maxGap: SeriesRuns.overnightMaxGapSeconds)
    return ForEach(Array(series.enumerated()), id: \.element.id) { index, p in
        LineMark(
            x: .value("Time", p.time),
            y: .value("RMSSD", p.rmssd),
            series: .value("Run", runs[index])
        )
        .foregroundStyle(AppTheme.wongOptimal)
    }
}

@ChartContentBuilder
@MainActor
private func hrvSelectionMarks(_ selected: RecoveryScoreCharts.RMSSDPoint?) -> some ChartContent {
    if let selected {
        RuleMark(x: .value("Time", selected.time))
            .foregroundStyle(AppTheme.textTertiary.opacity(0.4))
            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4]))
        PointMark(
            x: .value("Time", selected.time),
            y: .value("RMSSD", selected.rmssd)
        )
        .foregroundStyle(AppTheme.wongOptimal)
        .symbolSize(80)
    }
}

private func hrvAudioDescriptor(_ series: [RecoveryScoreCharts.RMSSDPoint]) -> some AXChartDescriptorRepresentable {
    AudioGraphDescriptor.line(
        title: String(localized: "HRV overnight", bundle: LanguageManager.appBundle),
        xLabel: String(localized: "Time", bundle: LanguageManager.appBundle),
        yLabel: String(localized: "RMSSD (ms)", bundle: LanguageManager.appBundle),
        points: series.map { (date: $0.time, value: $0.rmssd) }
    )
}

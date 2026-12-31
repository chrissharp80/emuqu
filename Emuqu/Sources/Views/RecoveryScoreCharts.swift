import Charts
import SwiftUI

/// The overnight HRV and heart-rate charts on the recovery-score detail screen,
/// with their hover pills and the inline window picker.
///
/// Deliberately NOT a `View`: it returns view trees into the host view's
/// body, so SwiftUI identity, animation and `@State` stay the host's. The
/// hover and window-preview state travels back through bindings rather than
/// being duplicated here.
@MainActor
struct RecoveryScoreCharts {
    /// The session, kept on the heap: held inline it is several kilobytes,
    /// copied into every Debug frame that builds one of these
    /// (`ViewSizeTests`).
    let sessionBox: HeapValue<HRVSession>
    var session: HRVSession { sessionBox.value }
    /// The session's beats (`effectiveRRSeries`), which place every `t_ms`
    /// position on the chart's clock (`HRVSession.clockTime(forTMs:series:)`);
    /// nil for a lightweight session whose beats have not loaded.
    let rrSeries: RRSeries?
    let result: HRVAnalysisResult
    let onReanalyzeAt: ((Int64) async -> Bool)?

    let hrChartSeries: [RecoveryScoreCharts.HRPoint]
    let rmssdChartSeries: [RecoveryScoreCharts.RMSSDPoint]
    let organizedZoneRanges: [HRVAnalysisResult.TimeRange]
    let recordingStartMs: Int64?
    let recordingEndMs: Int64?
    let analysisWindowDateRange: (start: Date, end: Date)?

    @Binding var hrHoverDate: Date?
    @Binding var hrvHoverDate: Date?
    @Binding var previewWindowMs: Int64?
    @Binding var selectedWindowSegment: RecoveryScoreDetailView.AnalysisWindowSegment?
    @Binding var segmentBeforePick: RecoveryScoreDetailView.AnalysisWindowSegment?
    @Binding var restoringSegment: Bool
    @Binding var windowChangedHere: Bool
    @Binding var isReanalyzing: Bool
    @Binding var reanalysisFailed: Bool
    @Binding var didCompleteInitialLoad: Bool
    @Binding var fallbackHRSamples: [(date: Date, hr: Double)]
}

// MARK: - Host accessor

// `charts` is rebuilt on each access from the view's live state, and every
// mutation travels back through a binding.

extension RecoveryScoreDetailView {
    var charts: RecoveryScoreCharts {
        RecoveryScoreCharts(
            sessionBox: HeapValue(session), rrSeries: effectiveRRSeries,
            result: result,
            onReanalyzeAt: onReanalyzeAt,
            hrChartSeries: hrChartSeries,
            rmssdChartSeries: rmssdChartSeries,
            organizedZoneRanges: organizedZoneRanges,
            recordingStartMs: recordingStartMs,
            recordingEndMs: recordingEndMs,
            analysisWindowDateRange: analysisWindowDateRange,
            hrHoverDate: $hrHoverDate,
            hrvHoverDate: $hrvHoverDate,
            previewWindowMs: $previewWindowMs,
            selectedWindowSegment: $selectedWindowSegment,
            segmentBeforePick: $segmentBeforePick, restoringSegment: $restoringSegment,
            windowChangedHere: $windowChangedHere,
            isReanalyzing: $isReanalyzing, reanalysisFailed: $reanalysisFailed,
            didCompleteInitialLoad: $didCompleteInitialLoad,
            fallbackHRSamples: $fallbackHRSamples
        )
    }

    nonisolated static func buildRMSSDSeries(
        series: RRSeries?,
        flags: [ArtifactFlags]?
    ) -> [RecoveryScoreCharts.RMSSDPoint] {
        RecoveryScoreCharts.buildRMSSDSeries(series: series, flags: flags)
    }

    nonisolated static func buildHRSeries(
        series: RRSeries?,
        flags: [ArtifactFlags]?,
        fallbackHRSamples: [(date: Date, hr: Double)]
    ) -> [RecoveryScoreCharts.HRPoint] {
        RecoveryScoreCharts.buildHRSeries(series: series, flags: flags, fallbackHRSamples: fallbackHRSamples)
    }

    var hrvOvernightChart: some View { charts.hrvOvernightChart }

    var heartRateOvernightChart: some View { charts.heartRateOvernightChart }
}

extension RecoveryScoreCharts {
    /// Find the chart point closest to a hover Date, for either chart's
    /// point type. Returns nil when hover hasn't started yet or the series
    /// is empty.
    func nearestPoint<Point>(to date: Date?, in series: [Point], at time: KeyPath<Point, Date>) -> Point? {
        guard let date, !series.isEmpty else { return nil }
        return series.min(by: { abs($0[keyPath: time].timeIntervalSince(date)) < abs($1[keyPath: time].timeIntervalSince(date)) })
    }

    // Read on every chartOverlay render, so it comes from the shared cache
    // (one formatter per app language) rather than a fresh DateFormatter.
    var shortTimeFormatter: DateFormatter { LocalizedDateFormat.formatter(template: "jmm") }

    /// Floating value pill anchored above a selected x-position. Rendered
    /// in a chartOverlay so it positions correctly on top of the chart
    /// area — the proxy maps the Date to plot-area coordinates.
    @ViewBuilder
    func valuePill(text: String, sub: String, proxy: ChartProxy, date: Date) -> some View {
        if let xPos = proxy.position(forX: date) {
            VStack(spacing: 2) {
                Text(verbatim: text)
                    .scaledFont(size: 13, weight: .semibold, monospacedDigit: true)
                    .foregroundStyle(AppTheme.textPrimary)
                Text(verbatim: sub)
                    .scaledFont(size: 10)
                    .foregroundStyle(AppTheme.textTertiary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(AppTheme.cardBackground)
                    .shadow(color: .black.opacity(0.15), radius: 3)
            )
            .position(x: max(40, min(xPos, proxy.plotSize.width - 40)), y: 14)
        }
    }

    /// Shared X-axis domain for the HRV and HR overnight
    /// charts. Returns the full session window (startDate..endDate) so
    /// both charts visually align even when one of them (HRV) has a
    /// data series that ends earlier — typically because the rolling-
    /// RMSSD artifact gate rejects late-night windows when the user
    /// starts moving around 3-4 AM. Without this, the HRV chart would
    /// auto-scale to end where its data ends, making it look like the
    /// recording stopped early.
    func sessionXScaleDomain() -> ClosedRange<Date> {
        let start = session.startDate
        let end = session.endDate ?? Date()
        guard end > start else { return start...start.addingTimeInterval(60) }
        return start...end
    }
}

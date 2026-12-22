// Selecting a window by a chosen method: the organized selection, or the window with
// the peak of one metric in the search band.

import Foundation

extension WindowSelector {
    /// Select window using a specific method
    /// - Parameters:
    ///   - method: The selection method to use
    ///   - series: RR interval series
    ///   - flags: Artifact flags for each point
    ///   - sleepStartMs: Optional sleep start time from HealthKit
    ///   - wakeTimeMs: Optional wake time from HealthKit
    /// - Returns: Recovery window selected by the specified method, or nil if unavailable
    func selectWindowByMethod(
        _ method: WindowSelectionMethod,
        in series: RRSeries,
        flags: [ArtifactFlags],
        sleepStartMs: Int64? = nil,
        wakeTimeMs: Int64? = nil
    ) -> RecoveryWindow? {
        switch method {
        case .consolidatedRecovery:
            // Best organized window ranked by RMSSD (no baseline here; Tier 1
            // ranking is `findBestWindowWithCapacity(ranking:)`)
            findBestWindow(in: series, flags: flags, sleepStartMs: sleepStartMs, wakeTimeMs: wakeTimeMs)
        case .peakRMSSD:
            // Find window with highest RMSSD (no organization filtering)
            findPeakMetricWindow(in: series, flags: flags, sleepStartMs: sleepStartMs, wakeTimeMs: wakeTimeMs, metric: .rmssd)
        case .peakSDNN:
            // Find window with highest SDNN
            findPeakMetricWindow(in: series, flags: flags, sleepStartMs: sleepStartMs, wakeTimeMs: wakeTimeMs, metric: .sdnn)
        case .peakTotalPower:
            // Highest total variability, with SDNN as the proxy for total
            // spectral power (see `selectPeakBlock`)
            findPeakMetricWindow(in: series, flags: flags, sleepStartMs: sleepStartMs, wakeTimeMs: wakeTimeMs, metric: .totalPower)
        case .custom:
            // Custom requires manual positioning - not automatic
            nil
        }
    }

    /// Metric to optimize for in peak window selection
    enum OptimizationMetric {
        case rmssd
        case sdnn
        case totalPower
    }

    /// Find window with peak value of a specific metric
    func findPeakMetricWindow(
        in series: RRSeries,
        flags: [ArtifactFlags],
        sleepStartMs: Int64?,
        wakeTimeMs: Int64?,
        metric: OptimizationMetric
    ) -> RecoveryWindow? {
        guard let (boundaries, band) = searchBand(
            points: series.points, sleepStartMs: sleepStartMs, wakeTimeMs: wakeTimeMs, verbose: false
        ) else { return nil }
        logPeakBandDetails(metric: metric, band: band)
        let allWindows = scanBandWithArtifactFallback(
            series: series, flags: flags, band: band, boundaries: boundaries, requireOrganized: false
        )
        guard !allWindows.isEmpty else { return nil }
        // Never empty for a non-empty input: edge windows are never spikes.
        let (sustained, _) = filterIsolatedSpikes(allWindows)
        guard let finalBlock = selectPeakBlock(from: sustained, metric: metric) else {
            debugLog("[WindowSelector] No valid windows found")
            return nil
        }
        return buildPeakRecoveryWindow(finalBlock: finalBlock, metric: metric)
    }

    func logPeakBandDetails(metric: OptimizationMetric, band: SearchBand) {
        let bandDurationMs = band.effectiveLimitLateMs - band.effectiveLimitEarlyMs
        let bandDurationMinutes = Double(bandDurationMs) / 60000.0
        let averageBPM = bandDurationMinutes > 0 ? Double(band.beatsInBand) / bandDurationMinutes : 60.0
        let (adaptiveWindowSize, _) = computeAdaptiveWindowSize(beatsAvailable: band.beatsInBand)
        debugLog("[WindowSelector] ========== PEAK \(metric) SELECTION ==========")
        debugLog("[WindowSelector] Band: \(String(format: "%.1f", bandDurationMinutes)) min, \(band.beatsInBand) beats")
        debugLog("[WindowSelector] Window size: \(adaptiveWindowSize) beats (~\(String(format: "%.1f", Double(adaptiveWindowSize) / averageBPM)) min)")
    }

    /// The candidate with the highest value of `metric`. Total power has no
    /// per-window spectrum here, so it ranks by SDNN: SDNN² is the window's
    /// total RR variance, which is what total spectral power measures, and
    /// the reason line names SDNN as the proxy (`peakMetricDescription`).
    func selectPeakBlock(from candidates: [ScoredRecoveryBlock], metric: OptimizationMetric) -> ScoredRecoveryBlock? {
        switch metric {
        case .rmssd:
            return candidates.max(by: { $0.rmssd < $1.rmssd })
        case .sdnn, .totalPower:
            if metric == .totalPower {
                debugLog("[WindowSelector] Total power requires frequency analysis - using SDNN as proxy")
            }
            return candidates.max(by: { $0.sdnn < $1.sdnn })
        }
    }

    func buildPeakRecoveryWindow(finalBlock: ScoredRecoveryBlock, metric: OptimizationMetric) -> RecoveryWindow {
        let isOrganized = finalBlock.isOrganizedRecovery
        return RecoveryWindow(
            startIndex: finalBlock.startIndex, endIndex: finalBlock.endIndex,
            startMs: finalBlock.startMs, endMs: finalBlock.endMs,
            beatCount: finalBlock.endIndex - finalBlock.startIndex,
            nnCount: finalBlock.cleanBeatCount,
            qualityScore: finalBlock.rmssd / 100.0, artifactRate: finalBlock.artifactRate,
            meanHR: finalBlock.meanHR, hrStability: finalBlock.hrCV,
            selectionReason: peakSelectionReason(finalBlock: finalBlock, metric: metric),
            selection: Self.peakSelection(of: finalBlock, metric: metric),
            relativePosition: finalBlock.relativePosition,
            recoveryScore: finalBlock.recoveryScore(stabilityWeight: config.stabilityWeight),
            isConsolidated: finalBlock.isConsolidatedRecovery, dfaAlpha1: finalBlock.dfaAlpha1,
            lfHfRatio: finalBlock.lfHfRatio, isOrganizedRecovery: isOrganized,
            windowClassification: finalBlock.classification
        )
    }

    private func peakSelectionReason(finalBlock: ScoredRecoveryBlock, metric: OptimizationMetric) -> String {
        let positionPercent = Int(finalBlock.relativePosition * 100)
        let cvPercent = finalBlock.hrCV * 100
        let alpha1Str = finalBlock.dfaAlpha1.map { String(format: "%.2f", $0) } ?? "N/A"

        let (metricName, metricValue) = peakMetricDescription(finalBlock: finalBlock, metric: metric)
        let reason = "Peak \(metricName) (\(metricValue) ms, α1=\(alpha1Str), CV \(String(format: "%.1f", cvPercent))%) at \(positionPercent)%"

        debugLog("[WindowSelector] Selected window: Peak \(metricName) at \(positionPercent)%")
        debugLog("[WindowSelector] ====================================================")
        return reason
    }

    func peakMetricDescription(finalBlock: ScoredRecoveryBlock, metric: OptimizationMetric) -> (name: String, value: String) {
        switch metric {
        case .rmssd: ("RMSSD", String(format: "%.1f", finalBlock.rmssd))
        case .sdnn: ("SDNN", String(format: "%.1f", finalBlock.sdnn))
        case .totalPower: ("SDNN (Total Power proxy)", String(format: "%.1f", finalBlock.sdnn))
        }
    }
}

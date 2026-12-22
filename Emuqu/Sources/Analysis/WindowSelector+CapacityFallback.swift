// The selection with peak capacity: the organized window, else the band's peak-RMSSD
// window as the fallback, and the night's highest sustained RMSSD.

import Foundation

extension WindowSelector {
    /// The recovery window is the best organized window when the night had
    /// one. Otherwise it is the peak-RMSSD window of the band
    /// (`recoveryOrPeakFallback`), marked `isOrganizedRecovery == false`, so
    /// the analysis still runs on a narrow slice; it is nil only when neither
    /// exists. Whether recovery was organized is read from the window's
    /// `isOrganizedRecovery`, never from the window being non-nil.
    ///
    /// `ranking` — when provided, organized-window ranking uses Tier 1
    /// recovery scoring instead of raw RMSSD. See `buildRecoveryWindow` for why.
    func findBestWindowWithCapacity(
        in series: RRSeries,
        flags: [ArtifactFlags],
        sleepStartMs: Int64? = nil,
        wakeTimeMs: Int64? = nil,
        ranking: Tier1Ranking? = nil
    ) -> WindowSelectionResult? {
        guard series.points.count >= config.beatsPerWindow else { return nil }
        let recoveryWindow = recoveryOrPeakFallback(
            in: series, flags: flags, sleepStartMs: sleepStartMs,
            wakeTimeMs: wakeTimeMs, ranking: ranking
        )
        guard let peakCapacity = findPeakCapacity(in: series, flags: flags) else {
            // No peak window either — with no recovery window there is nothing
            // to report at all.
            return recoveryWindow == nil ? nil : WindowSelectionResult(recoveryWindow: recoveryWindow, peakCapacity: nil)
        }
        return WindowSelectionResult(recoveryWindow: recoveryWindow, peakCapacity: peakCapacity)
    }

    /// Organized recovery if the night had any; otherwise the peak-RMSSD window,
    /// so we always analyse a narrow ~400-beat slice rather than the whole
    /// recording. The fallback is not marked organized.
    private func recoveryOrPeakFallback(
        in series: RRSeries,
        flags: [ArtifactFlags],
        sleepStartMs: Int64?,
        wakeTimeMs: Int64?,
        ranking: Tier1Ranking?
    ) -> RecoveryWindow? {
        // Organized recovery first (DFA α1 0.75-1.0 criteria).
        if let organized = findBestWindow(
            in: series, flags: flags, sleepStartMs: sleepStartMs,
            wakeTimeMs: wakeTimeMs, ranking: ranking
        ) {
            debugLog("[WindowSelector] Consolidated recovery window found")
            return organized
        }
        return peakRMSSDFallback(in: series, flags: flags, sleepStartMs: sleepStartMs, wakeTimeMs: wakeTimeMs)
    }

    private func peakRMSSDFallback(
        in series: RRSeries,
        flags: [ArtifactFlags],
        sleepStartMs: Int64?,
        wakeTimeMs: Int64?
    ) -> RecoveryWindow? {
        debugLog("[WindowSelector] No consolidated recovery - cascading to peak RMSSD fallback")
        let window = findPeakMetricWindow(
            in: series, flags: flags, sleepStartMs: sleepStartMs,
            wakeTimeMs: wakeTimeMs, metric: .rmssd
        )
        if window != nil {
            debugLog("[WindowSelector] Peak RMSSD fallback window found")
        } else {
            debugLog("[WindowSelector] No peak RMSSD window found either — will analyze full session")
        }
        return window
    }

    /// Peak capacity: the highest SUSTAINED RMSSD anywhere in the recording.
    /// Computed independently of the recovery window, with no DFA/LF-HF filter
    /// — artifact-clean and sustained is the whole bar.
    private func findPeakCapacity(in series: RRSeries, flags: [ArtifactFlags]) -> PeakCapacity? {
        let points = series.points
        guard let firstPoint = points.first, let lastPoint = points.last else { return nil }
        let (adaptiveWindowSize, stepSize) = computeAdaptiveWindowSize(beatsAvailable: points.count, compact: true)
        logPeakCapacityScan(points: points, from: firstPoint, to: lastPoint, windowSize: adaptiveWindowSize)
        let allWindows = scanWindows(
            series: series, flags: flags,
            grid: ScanGrid(
                bandStart: 0, bandEnd: points.count,
                windowSize: adaptiveWindowSize, stepSize: stepSize
            ),
            sessionStartMs: firstPoint.t_ms,
            sessionEndMs: lastPoint.t_ms
        )
        let (sustainedWindows, _) = filterIsolatedSpikes(allWindows)
        guard let peakWindow = sustainedWindows.max(by: { $0.rmssd < $1.rmssd }) else { return nil }
        debugLog("[WindowSelector] Peak Capacity: window at \(Int(peakWindow.relativePosition * 100))%")
        return peakCapacity(from: peakWindow)
    }

    private func peakCapacity(from peakWindow: ScoredRecoveryBlock) -> PeakCapacity {
        PeakCapacity(
            peakRMSSD: peakWindow.rmssd,
            peakSDNN: peakWindow.sdnn,
            peakTotalPower: nil,
            windowDurationMinutes: Double(peakWindow.endMs - peakWindow.startMs) / 60_000.0,
            windowRelativePosition: peakWindow.relativePosition,
            windowMeanHR: peakWindow.meanHR
        )
    }

    private func logPeakCapacityScan(points: [RRPoint], from firstPoint: RRPoint, to lastPoint: RRPoint, windowSize: Int) {
        let recordingDurationMinutes = Double(lastPoint.t_ms - firstPoint.t_ms) / 60_000.0
        let averageBPM = recordingDurationMinutes > 0 ? Double(points.count) / recordingDurationMinutes : 60.0
        debugLog("[WindowSelector] Peak capacity scan: \(String(format: "%.1f", recordingDurationMinutes)) min recording, \(points.count) beats, avg \(String(format: "%.0f", averageBPM)) bpm")
        debugLog("[WindowSelector] Window size: \(windowSize) beats (~\(String(format: "%.1f", Double(windowSize) / max(averageBPM, 1))) min)")
    }
}

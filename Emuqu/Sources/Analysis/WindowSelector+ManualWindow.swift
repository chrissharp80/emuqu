// A window the user placed by hand: its beats, the time floor, and its evaluation.

import Foundation

extension WindowSelector {
    /// Analyze at a specific timestamp (for user-selected windows)
    /// Returns the best window centered on the target time, ignoring temporal constraints
    func analyzeAtPosition(
        in series: RRSeries,
        flags: [ArtifactFlags],
        targetMs: Int64
    ) -> RecoveryWindow? {
        let points = series.points
        guard points.count >= config.beatsPerWindow,
              let firstPoint = points.first,
              let lastPoint = points.last
        else {
            debugLog("[WindowSelector] Insufficient beats for manual selection")
            return nil
        }
        let (windowStartIdx, windowEndIdx) = manualWindowIndices(points: points, targetMs: targetMs)
        guard let block = evaluateManualWindow(
            series: series, flags: flags,
            startIdx: windowStartIdx, endIdx: windowEndIdx,
            sessionStartMs: firstPoint.t_ms, sessionEndMs: lastPoint.t_ms,
            targetMs: targetMs
        ) else { return nil }
        return manualRecoveryWindow(from: block)
    }

    /// The `beatsPerWindow` slice centred on the beat closest to the tapped
    /// time, pulled back from the end of the recording when centring would
    /// overrun it, then widened to span `config.minWindowSpanMs` as an
    /// automatic window is (`manualTimeFloored`). A tap before the first beat
    /// or past the last one lands on that beat, so it selects the first or
    /// last window. `points` is non-empty (the caller checked
    /// `beatsPerWindow`).
    private func manualWindowIndices(points: [RRPoint], targetMs: Int64) -> (Int, Int) {
        let (start, end) = manualBeatIndices(points: points, targetMs: targetMs)
        let (windowStartIdx, windowEndIdx) = manualTimeFloored(points: points, start: start, end: end)
        debugLog("[WindowSelector] Manual selection at \(formatTime(targetMs)) -> indices \(windowStartIdx)-\(windowEndIdx)")
        return (windowStartIdx, windowEndIdx)
    }

    /// `start ..< end` widened to span `config.minWindowSpanMs`: on towards
    /// the end of the recording when it has the beats, otherwise back from
    /// its end. A recording shorter than that span keeps every beat.
    private func manualTimeFloored(points: [RRPoint], start: Int, end: Int) -> (Int, Int) {
        if let flooredEnd = timeFlooredEnd(points: points, start: start, minEnd: end, limit: points.count) {
            return (start, flooredEnd)
        }
        var flooredStart = start
        while flooredStart > 0, Self.spanMs(points, flooredStart ..< points.count) < config.minWindowSpanMs {
            flooredStart -= 1
        }
        return (flooredStart, points.count)
    }

    private func manualBeatIndices(points: [RRPoint], targetMs: Int64) -> (Int, Int) {
        let targetIdx = closestBeatIndex(points: points, targetMs: targetMs)
        let halfWindow = config.beatsPerWindow / 2
        var windowStartIdx = max(0, targetIdx - halfWindow)
        var windowEndIdx = windowStartIdx + config.beatsPerWindow

        // Adjust if we hit the end
        if windowEndIdx > points.count {
            windowEndIdx = points.count
            windowStartIdx = max(0, windowEndIdx - config.beatsPerWindow)
        }
        return (windowStartIdx, windowEndIdx)
    }

    /// Index of the beat whose `t_ms` is nearest `targetMs`: the first beat at
    /// or after it, or the one before when that is nearer. The last beat when
    /// the target is past the end.
    private func closestBeatIndex(points: [RRPoint], targetMs: Int64) -> Int {
        let after = points.firstIndex(where: { $0.t_ms >= targetMs }) ?? max(0, points.count - 1)
        guard after > 0, after < points.count else { return after }
        let beforeGap = targetMs - points[after - 1].t_ms
        return beforeGap < points[after].t_ms - targetMs ? after - 1 : after
    }

    /// HONOR the user's explicit pick. This is the "Pick
    /// Window" override, so it must NOT be silently rejected by the same
    /// artifact-rate gate the AUTOMATIC selector uses. On a restless /
    /// artifact-heavy night that gate rejects almost every spot the user
    /// taps → `analyzeAtPosition` returns nil → the UI does nothing →
    /// the "I can't choose my own window" report. Pass a wide-open
    /// artifact limit so the chosen window is accepted; the ≥50-valid-RR
    /// and clean-beat guards inside `evaluateWindow` still return nil only
    /// when the spot genuinely has too little signal to compute HRV from
    /// (rare and honest). The automatic best-recovery path is unchanged.
    private func evaluateManualWindow(
        series: RRSeries,
        flags: [ArtifactFlags],
        startIdx windowStartIdx: Int,
        endIdx windowEndIdx: Int,
        sessionStartMs: Int64,
        sessionEndMs: Int64,
        targetMs: Int64
    ) -> ScoredRecoveryBlock? {
        guard let block = evaluateWindow(
            series: series,
            flags: flags,
            startIdx: windowStartIdx,
            endIdx: windowEndIdx,
            sessionStartMs: sessionStartMs,
            sessionEndMs: sessionEndMs,
            artifactRateLimit: 1.0
        ) else {
            debugLog("[WindowSelector] Manual window has too little usable signal even with the gate relaxed at \(formatTime(targetMs))")
            return nil
        }
        return block
    }

    private func manualRecoveryWindow(from block: ScoredRecoveryBlock) -> RecoveryWindow {
        let isOrganized = block.isOrganizedRecovery
        return RecoveryWindow(
            startIndex: block.startIndex, endIndex: block.endIndex,
            startMs: block.startMs, endMs: block.endMs,
            beatCount: block.endIndex - block.startIndex,
            nnCount: block.cleanBeatCount,
            qualityScore: block.rmssd / 100.0, artifactRate: block.artifactRate,
            meanHR: block.meanHR, hrStability: block.hrCV,
            selectionReason: manualSelectionReason(for: block),
            selection: Self.selection(.manual, of: block, valueMs: block.rmssd),
            relativePosition: block.relativePosition,
            recoveryScore: block.recoveryScore(stabilityWeight: config.stabilityWeight),
            isConsolidated: block.isConsolidatedRecovery,
            dfaAlpha1: block.dfaAlpha1, lfHfRatio: block.lfHfRatio,
            isOrganizedRecovery: isOrganized, windowClassification: block.classification
        )
    }

    private func manualSelectionReason(for block: ScoredRecoveryBlock) -> String {
        let positionPercent = Int(block.relativePosition * 100)
        let cvPercent = block.hrCV * 100
        let alpha1Str = block.dfaAlpha1.map { String(format: "%.2f", $0) } ?? "N/A"
        return "Manual selection at \(positionPercent)% (RMSSD \(String(format: "%.1f", block.rmssd)) ms, α1=\(alpha1Str), CV \(String(format: "%.1f", cvPercent))%)"
    }
}

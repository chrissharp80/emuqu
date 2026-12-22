// The probable causes behind the night's reading, from tags and metrics.

import Foundation

extension AnalysisSummaryGenerator {
    /// None for a reading the score replaced with the baseline: the cause
    /// rules explain the reading's HRV, which the score did not use.
    var probableCauses: [ProbableCause] {
        guard hrvReplacedByBaseline == nil else { return [] }
        return CauseDetector().detectCauses(in: causeContext, limit: 3).map { $0.toProbableCause() }
    }

    /// A marker the reading did not measure (stress index, LF/HF, DFA α1)
    /// goes in as nil, and every rule that reads it stays quiet; pNN50 goes in
    /// as nil when it is an estimate, the same way. Good and excellent are decided
    /// from the real markers: either one returns only the positive causes,
    /// so both need every other marker measured and settled, not RMSSD alone.
    private var causeContext: CauseDetectionContext {
        let rmssd = result.timeDomain.rmssd
        let isExcellent = tonightBand.map { $0 == .above }
            ?? (stats.hasData && rmssd > stats.avgRMSSD * RecentAverageRatio.excellentReading)
        return CauseDetectionContext(
            rmssd: rmssd,
            stressIndex: result.ansMetrics?.stressIndex,
            lfHfRatio: result.frequencyDomain?.lfHfRatio,
            dfaAlpha1: result.nonlinear.dfaAlpha1,
            pnn50: result.measuredPNN50,
            isGoodReading: isGoodReading(rmssd: rmssd),
            isExcellentReading: isExcellent && otherMarkersAreSettled,
            selectedTags: selectedTags,
            trendStats: stats,
            sleepInput: sleep,
            sleepTrend: sleepTrend,
            session: session,
            recentSessions: recentSessions
        )
    }

    /// A good reading suppresses the negative causes. RMSSD is judged the way
    /// `hrvCategory` judges it: against the user's own baseline once there is
    /// one (at or above the "good" ratio), by the absolute cut before that.
    /// So a low-baseline user's normal night gets no negative causes, and a
    /// fall from 90 to 42 ms is not "good".
    private func isGoodReading(rmssd: Double) -> Bool {
        isGoodRMSSD(rmssd) && otherMarkersAreSettled
    }

    /// Stress index, LF/HF and DFA α1 were all measured and none is raised.
    /// A missing marker is not evidence the night was fine, so a reading
    /// without one never counts as good or excellent and keeps its negative
    /// causes.
    private var otherMarkersAreSettled: Bool {
        guard let stress = result.ansMetrics?.stressIndex,
              let lfhf = result.frequencyDomain?.lfHfRatio,
              let dfa = result.nonlinear.dfaAlpha1 else { return false }
        return stress < HRVThresholds.stressIndexElevated
            && lfhf < HRVThresholds.lfHfMildSympathetic && dfa < HRVThresholds.dfaAlpha1Fatigue
    }
}

// The diagnostic score: named point weights per metric, summed from RMSSD, ANS balance,
// the stress index and LF/HF.

import Foundation

extension AnalysisSummaryGenerator {
    /// Diagnostic-score point weights. The THRESHOLDS are
    /// named (`HRVThresholds.*` / `StressNormativeConstants.*`);
    /// the points awarded at each band live here rather than inline
    /// so the weighting is auditable at a glance.
    private enum DiagnosticPoints {
        static let base = 50.0
        // RMSSD category (personal once a baseline exists, else age-adjusted)
        static let rmssdExcellent = 40.0, rmssdGood = 30.0, rmssdFair = 20.0,
                   rmssdReduced = 10.0, rmssdLow = -10.0
        // Stress index bands (low → very high)
        static let stressLow = 20.0, stressNormal = 15.0, stressElevated = 10.0,
                   stressHigh = 0.0, stressVeryHigh = -15.0
        // LF/HF ratio bands
        static let lfHfOptimal = 20.0, lfHfParasympathetic = 15.0,
                   lfHfModerate = 5.0, lfHfSympathetic = -10.0
        // DFA α1 bands
        static let dfaOptimal = 20.0
        // ANS balance bands
        static let ansStrongParasympathetic = 15.0, ansBalanced = 10.0,
                   ansMildSympathetic = -5.0, ansSympathetic = -15.0
    }

    func computeDiagnosticScore() -> Double {
        var score = DiagnosticPoints.base
        score += Self.rmssdPoints(diagnosticRMSSDCategory)
        score += Self.stressIndexPoints(result.ansMetrics?.stressIndex)
        score += Self.lfHfPoints(result.frequencyDomain?.lfHfRatio)
        if let dfa = result.nonlinear.dfaAlpha1,
           dfa >= HRVThresholds.dfaAlpha1OptimalLower, dfa <= HRVThresholds.dfaAlpha1OptimalUpper {
            score += DiagnosticPoints.dfaOptimal
        }
        score += Self.ansBalancePoints(sns: result.ansMetrics?.snsIndex, pns: result.ansMetrics?.pnsIndex)
        return min(100, max(0, score))
    }

    /// Points for the RMSSD category: personal (against the user's own
    /// baseline) once one exists, age-adjusted before that.
    private static func rmssdPoints(_ category: RMSSDCategory) -> Double {
        switch category {
        case .excellent: DiagnosticPoints.rmssdExcellent
        case .good: DiagnosticPoints.rmssdGood
        case .fair: DiagnosticPoints.rmssdFair
        case .reduced: DiagnosticPoints.rmssdReduced
        case .low: DiagnosticPoints.rmssdLow
        }
    }

    /// Penalizes sympathetic dominance. Positive balance = parasympathetic.
    private static func ansBalancePoints(sns: Double?, pns: Double?) -> Double {
        guard let sns, let pns else { return 0 }
        let balance = pns - sns
        if balance >= StressNormativeConstants.ansBalanceStrongParasympathetic {
            return DiagnosticPoints.ansStrongParasympathetic
        }
        if balance >= 0 { return DiagnosticPoints.ansBalanced }
        if balance >= StressNormativeConstants.ansBalanceMildSympathetic {
            return DiagnosticPoints.ansMildSympathetic
        }
        return DiagnosticPoints.ansSympathetic
    }

    // MARK: - Diagnostic score bands
    //
    // One function per metric, each returning the points that metric
    // contributes. `computeDiagnosticScore` then reads as a sum of named
    // contributions instead of one long accumulating branch chain.

    /// Baevsky stress index bands: <100 low, <150 normal, <200 elevated,
    /// <300 high, above that very high.
    static func stressIndexPoints(_ stressIndex: Double?) -> Double {
        guard let stress = stressIndex else { return 0 }
        if stress < HRVThresholds.stressIndexLow { return DiagnosticPoints.stressLow }
        if stress < HRVThresholds.stressIndexNormal { return DiagnosticPoints.stressNormal }
        if stress < HRVThresholds.stressIndexElevated { return DiagnosticPoints.stressElevated }
        if stress < HRVThresholds.stressIndexHigh { return DiagnosticPoints.stressHigh }
        return DiagnosticPoints.stressVeryHigh
    }

    /// LF/HF ratio bands, as empirical regions of the ratio — see the note on
    /// `HRVThresholds`'s LF/HF section for why these are not autonomic-state
    /// measurements.
    static func lfHfPoints(_ lfHfRatio: Double?) -> Double {
        guard let ratio = lfHfRatio else { return 0 }
        if ratio >= HRVThresholds.lfHfParasympatheticDominance,
           ratio <= HRVThresholds.lfHfOptimalUpper {
            return DiagnosticPoints.lfHfOptimal
        }
        if ratio < HRVThresholds.lfHfParasympatheticDominance {
            return DiagnosticPoints.lfHfParasympathetic
        }
        if ratio <= HRVThresholds.lfHfModerateSympatheticUpper {
            return DiagnosticPoints.lfHfModerate
        }
        return DiagnosticPoints.lfHfSympathetic
    }
}

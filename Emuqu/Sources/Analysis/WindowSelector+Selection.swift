import Foundation

// The typed window selection (`WindowSelection`) each selector stores beside
// its English reason line.

extension WindowSelector {
    /// The typed selection: the numbers the reason line names, unrounded.
    static func selection(_ method: WindowSelection.Method, of block: ScoredRecoveryBlock, valueMs: Double) -> WindowSelection {
        WindowSelection(
            method: method, valueMs: valueMs, alpha1: block.dfaAlpha1,
            hrCVPercent: block.hrCV * 100, positionPercent: Int(block.relativePosition * 100)
        )
    }

    /// A peak's typed selection, valued by the metric `peakMetricDescription`
    /// names.
    static func peakSelection(of block: ScoredRecoveryBlock, metric: OptimizationMetric) -> WindowSelection {
        switch metric {
        case .rmssd: selection(.peakRMSSD, of: block, valueMs: block.rmssd)
        case .sdnn: selection(.peakSDNN, of: block, valueMs: block.sdnn)
        case .totalPower: selection(.peakTotalPower, of: block, valueMs: block.sdnn)
        }
    }
}

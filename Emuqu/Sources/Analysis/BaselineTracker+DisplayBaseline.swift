// The display baseline (the 7 most recent stored nights, RMSSD by geometric mean) and a
// session's percent deviation from it.

import Foundation
import UIKit

extension BaselineTracker {
    /// Calculate deviation from baseline for a session
    /// - Parameter session: Session to compare against baseline
    /// - Returns: Deviation metrics, or nil if no baseline
    func deviation(for session: HRVSession) -> BaselineDeviation? {
        lock.lock()
        defer { lock.unlock() }
        guard let baseline = currentBaseline, let result = session.analysisResult else { return nil }
        return deviation(of: result, against: baseline)
    }

    /// Deviation of `session` from the display baseline of the nights BEFORE
    /// its own (the 7 most recent of them), for a night already admitted:
    /// `deviation(for:)` reads the current baseline, which then contains the
    /// night itself and pulls every deviation toward zero.
    func deviation(for session: HRVSession, sleepSchedule: SleepSchedule) -> BaselineDeviation? {
        lock.lock()
        defer { lock.unlock() }
        let earlier = historicalData.filter { sleepSchedule.isNight(of: $0.date, beforeNightOf: session.startDate) }
        guard let baseline = Self.makeBaseline(from: Array(earlier.suffix(Self.baselineWindowDays))),
              let result = session.analysisResult else { return nil }
        return deviation(of: result, against: baseline)
    }

    /// Percent deviations of `result` from `baseline`; nil when the baseline
    /// has fewer than `Baseline.minimumSamples` nights.
    private func deviation(of result: HRVAnalysisResult, against baseline: Baseline) -> BaselineDeviation? {
        guard baseline.sampleCount >= Baseline.minimumSamples else { return nil }
        return BaselineDeviation(
            rmssdDeviation: percentDeviation(current: result.timeDomain.rmssd, baseline: baseline.rmssd),
            sdnnDeviation: result.measuredSDNN.flatMap { percentDeviation(current: $0, baseline: baseline.sdnn) },
            meanHRDeviation: percentDeviation(current: result.timeDomain.meanHR, baseline: baseline.meanHR),
            hfDeviation: optionalPercentDeviation(current: result.frequencyDomain?.hf, baseline: baseline.hf),
            lfHfDeviation: optionalPercentDeviation(current: result.frequencyDomain?.lfHfRatio, baseline: baseline.lfHfRatio),
            stressDeviation: optionalPercentDeviation(current: result.ansMetrics?.stressIndex, baseline: baseline.stressIndex),
            readinessDeviation: optionalPercentDeviation(current: result.ansMetrics?.readinessScore, baseline: baseline.readinessScore)
        )
    }

    /// Compute the mean of values, returning nil if the array is empty.
    private static func optionalMean(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.mean
    }

    /// The display baseline over the 7 most recent stored nights. The score
    /// reads a longer window (`stats(from:)`, up to 60 nights), so the two
    /// share the ln(RMSSD) scale (see `geometricMeanRMSSD`) but not their
    /// nights.
    func recalculateBaseline() {
        currentBaseline = Self.makeBaseline(from: Array(historicalData.suffix(Self.baselineWindowDays)))
    }

    /// A baseline over `recentData`; nil when it is empty.
    private static func makeBaseline(from recentData: [BaselineDataPoint]) -> Baseline? {
        guard !recentData.isEmpty else { return nil }
        return Baseline(
            date: Date(),
            rmssd: Self.geometricMeanRMSSD(of: recentData),
            sdnn: recentData.map(\.sdnn).mean, meanHR: recentData.map(\.meanHR).mean,
            hf: optionalMean(recentData.compactMap(\.hf)),
            lf: optionalMean(recentData.compactMap(\.lf)),
            lfHfRatio: optionalMean(recentData.compactMap(\.lfHfRatio)),
            dfaAlpha1: optionalMean(recentData.compactMap(\.dfaAlpha1)),
            stressIndex: optionalMean(recentData.compactMap(\.stressIndex)),
            readinessScore: optionalMean(recentData.compactMap(\.readinessScore)),
            sampleCount: recentData.count
        )
    }

    /// The RMSSD display baseline uses the GEOMETRIC mean
    /// (exp(mean(ln(rmssd)))), not the arithmetic mean. RMSSD is
    /// log-normally distributed, which is exactly why the z-score scoring path
    /// normalises on ln(RMSSD) (lnRmssdMean → exp() to recover the baseline).
    /// Showing the arithmetic mean here makes the "baseline RMSSD" the user sees
    /// systematically higher than the baseline the score is actually
    /// computed against (Jensen's inequality: arithmetic ≥ geometric for
    /// positive values), so a reading could read "below your baseline" on the
    /// card yet score as at/above baseline. Computing both from ln(RMSSD) puts
    /// the displayed number and the scored number on the same scale; they still
    /// differ by window (the display's 7 most recent nights, the score's up to
    /// 60).
    private static func geometricMeanRMSSD(of recentData: [BaselineDataPoint]) -> Double {
        let lnRmssd = recentData.map(\.rmssd).filter { $0 > 0 }.map { log($0) }
        return lnRmssd.isEmpty ? recentData.map(\.rmssd).mean : exp(lnRmssd.mean)
    }

    private func percentDeviation(current: Double, baseline: Double) -> Double? {
        guard baseline > 0 else { return nil }
        return ((current - baseline) / baseline) * 100
    }

    private func optionalPercentDeviation(current: Double?, baseline: Double?) -> Double? {
        guard let c = current, let b = baseline, b > 0 else { return nil }
        return ((c - b) / b) * 100
    }
}

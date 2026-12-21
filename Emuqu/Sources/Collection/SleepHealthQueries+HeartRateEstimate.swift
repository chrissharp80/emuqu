// Sleep estimated from Apple Watch background heart rate, for nights
// Apple Health holds no sleep record.

import Foundation
import HealthKit

extension SleepHealthQueries {
    /// Estimate sleep from Apple Watch background heart rate samples in HealthKit.
    ///
    /// Apple Watch records HR every ~10 minutes even without Sleep Mode enabled.
    /// This method queries those passive HR samples and detects sleep using the same
    /// HR-drop algorithm as `HRSleepEstimator.estimateSleepFromHR`, adapted for sparser data.
    ///
    /// Use case: user wears Apple Watch overnight but doesn't enable Sleep Focus,
    /// so Apple's native sleep tracking writes no sleep samples to HealthKit.
    ///
    /// - Parameters:
    ///   - windowStart: Start of overnight search window
    ///   - windowEnd: End of overnight search window
    /// - Returns: SleepData with estimated boundaries, or nil if insufficient HR data
    func estimateSleepFromHealthKitHR(
        windowStart: Date,
        windowEnd: Date,
        minimumSamples: Int = 12,
        minimumSleepMinutes: Int = 120
    ) async throws -> SleepData? {
        guard access.isAvailable else { return nil }
        guard let smoothed = try await smoothedOvernightHR(
            windowStart: windowStart, windowEnd: windowEnd,
            minimumSamples: minimumSamples, minimumSleepMinutes: minimumSleepMinutes
        ) else { return nil }
        guard let threshold = HRSleepEstimator.hrSleepThreshold(smoothed) else { return nil }
        guard let sleepStart = HRSleepEstimator.plausibleSleepOnset(smoothed, threshold: threshold, windowStart: windowStart),
              let sleepEnd = HRSleepEstimator.sleepWake(smoothed, threshold: threshold)
        else { return nil }
        // Default: 120 min for full-night detection.
        // Extended-sleep callers pass lower thresholds (e.g. 15 min).
        let sleepMinutes = Int(sleepEnd.timeIntervalSince(sleepStart) / 60)
        guard sleepMinutes >= minimumSleepMinutes else {
            debugLog("[HealthKitManager] HealthKit HR sleep estimation: only \(sleepMinutes) min detected, need \(minimumSleepMinutes)+")
            return nil
        }
        return HRSleepEstimator.estimatedSleepData(sleepStart: sleepStart, sleepEnd: sleepEnd, sleepMinutes: sleepMinutes)
    }

    /// Fetch the passive Watch HR samples for the window and smooth them with a
    /// 20-minute rolling average to handle sparse, noisy data.
    ///
    /// Default: 12 samples (~2 hours at 10-min intervals) for full-night
    /// detection. Extended-sleep callers pass lower thresholds (e.g. 4 samples
    /// for ~40 min), and correspondingly need fewer smoothed points.
    ///
    /// Nil when there are too few samples or Health answers with none
    /// (`TrainingHealthQueries.answersAsNone`); a read that failed or timed
    /// out throws, so the night is not taken to have no Watch heart rate.
    private func smoothedOvernightHR(
        windowStart: Date,
        windowEnd: Date,
        minimumSamples: Int,
        minimumSleepMinutes: Int
    ) async throws -> [(date: Date, hr: Double)]? {
        guard let samples = try await overnightHeartRate(from: windowStart, to: windowEnd) else { return nil }
        guard samples.count >= minimumSamples else {
            debugLog("[HealthKitManager] HealthKit HR sleep estimation: only \(samples.count) samples, need \(minimumSamples)+")
            return nil
        }
        let smoothed = HRSleepEstimator.smoothHRSamples(samples, windowMinutes: 20)
        let minSmoothed = minimumSleepMinutes < 120 ? 3 : 6
        guard smoothed.count >= minSmoothed else { return nil }
        return smoothed
    }

    /// The window's Watch heart rate; nil when Health answers with none.
    private func overnightHeartRate(from windowStart: Date, to windowEnd: Date) async throws -> [(date: Date, hr: Double)]? {
        do {
            return try await heartRate.overnightHeartRateSamples(from: windowStart, to: windowEnd)
        } catch {
            debugLog("[HealthKitManager] HealthKit HR sleep estimation could not read samples: \(error)")
            guard TrainingHealthQueries.answersAsNone(error) else { throw error }
            return nil
        }
    }
}

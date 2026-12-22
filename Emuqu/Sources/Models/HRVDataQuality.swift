// How good a reading's HRV is relative to sleep, and which qualities feed
// aggregates or are scored at the baseline.

import Foundation
import UIKit

/// Quality classification of HRV recording relative to actual sleep.
/// Used to decide whether recorded HRV should drive the score or be
/// replaced with baseline + subjective input.
enum HRVDataQuality: String, Codable, CaseIterable {
    /// Recording overlaps with HealthKit sleep — normal scoring path
    case good
    /// Recording ended before sleep started (strap disconnected pre-sleep)
    case preSleep
    /// Recording too short for reliable analysis (< 2 minutes of clean data)
    case insufficient

    /// Whether a reading of this quality may feed HRV aggregates: everything
    /// but `.insufficient` and `.preSleep`, and a legacy `nil` (unrated)
    /// reading qualifies. The one rule `HRVSession` and `SessionArchiveEntry`
    /// both apply.
    static func allowsHRVAggregates(_ quality: HRVDataQuality?) -> Bool {
        quality != .insufficient && quality != .preSleep
    }

    /// Whether the score leaves a reading of this quality out and scores the
    /// HRV part at the baseline (`calculateWithBreakdown(useBaselineHRV:)`):
    /// exactly the readings kept out of HRV aggregates. The scorer and every
    /// screen that describes the night's HRV read this one rule.
    static func scoresHRVAtBaseline(_ quality: HRVDataQuality?) -> Bool {
        !allowsHRVAggregates(quality)
    }
}

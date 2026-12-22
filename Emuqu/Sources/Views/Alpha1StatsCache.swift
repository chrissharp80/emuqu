// Single-slot cache of the post-workout summary's α1 stats.

import SwiftUI

/// Process-wide LRU(1) cache for `alpha1Stats` results.
/// SwiftUI re-renders the post-summary's alpha1 card 50+ times per
/// second on a slow scroll; the underlying compute walks every sample
/// in the workout (1975 in the user's report). With this cache the
/// second through 50th re-renders return in O(1) instead of repeating
/// the MAD outlier pass every time.
///
/// Single-slot cache is intentional — only the currently-displayed
/// summary needs caching; switching workouts swaps the slot. Larger
/// caches just keep stale entries around. Thread-safe via
/// `@MainActor` (the post-summary is main-actor only).
@MainActor
final class Alpha1StatsCache {
    static let shared = Alpha1StatsCache()

    /// The session id keeps two workouts with matching sample shapes from
    /// sharing an entry. `alphaValuesHash` covers the α1 values themselves,
    /// so a re-analysis that rewrites them in place misses the cache even
    /// when no writer clears it.
    struct Key: Equatable {
        let sessionId: UUID
        let count: Int
        let firstAlphaOffset: Int?
        let lastAlphaOffset: Int?
        let alphaSampleCount: Int
        let alphaValuesHash: Int
    }

    var cachedKey: Key?
    var cachedValue: FitnessPostSummaryView.Alpha1Stats?

    func lookup(key: Key) -> FitnessPostSummaryView.Alpha1Stats? {
        cachedKey == key ? cachedValue : nil
    }

    func store(key: Key, value: FitnessPostSummaryView.Alpha1Stats) {
        cachedKey = key
        cachedValue = value
    }
}

// The container's analysis group: the analysis caches and the VO2max coordinator.
// Part of the composition root.

import Foundation
import os
import SwiftUI

/// Analysis caches.
struct AnalysisServices: Sendable {
    let overrides: AppDependencies.Overrides

    @MainActor
    var beatConsistencyPriorsCache: BeatConsistencyPriorsCache {
        if let substitute = overrides.beatConsistencyPriorsCache { return substitute }
        return BeatConsistencyPriorsCache.shared
    }
    @MainActor
    var heatAcclimationCache: HeatAcclimationCache {
        if let substitute = overrides.heatAcclimationCache { return substitute }
        return HeatAcclimationCache.shared
    }
    @MainActor
    var vo2MaxCoordinator: VO2MaxCoordinator {
        if let substitute = overrides.vo2MaxCoordinator { return substitute }
        return VO2MaxCoordinator.shared
    }
    @MainActor
    var trainingMetricsCache: TrainingMetricsCache {
        if let substitute = overrides.trainingMetricsCache { return substitute }
        return TrainingMetricsCache.shared
    }
}

// The container's collection group: sensors, HealthKit, audio, the baseline and
// saved-session reanalysis. Part of the composition root.

import Foundation
import os
import SwiftUI

/// Sensors and recording.
struct CollectionServices: Sendable {
    let overrides: AppDependencies.Overrides

    @MainActor
    var backgroundAudioManager: BackgroundAudioManager {
        if let substitute = overrides.backgroundAudioManager { return substitute }
        return BackgroundAudioManager.shared
    }
    var startCueSpeaker: StartCueSpeaker {
        if let substitute = overrides.startCueSpeaker { return substitute }
        return StartCueSpeaker.shared
    }
    @MainActor
    var concept2Manager: Concept2Manager {
        if let substitute = overrides.concept2Manager { return substitute }
        return Concept2Manager.shared
    }
    @MainActor
    var footPodManager: FootPodManager {
        if let substitute = overrides.footPodManager { return substitute }
        return FootPodManager.shared
    }
    var healthKitManager: HealthKitManager {
        if let substitute = overrides.healthKitManager { return substitute }
        return HealthKitManager.shared
    }
    @MainActor
    var workoutStartLatencyTracker: WorkoutStartLatencyTracker {
        if let substitute = overrides.workoutStartLatencyTracker { return substitute }
        return WorkoutStartLatencyTracker.shared
    }
    @MainActor
    var zwiftPeripheralBroadcaster: ZwiftPeripheralBroadcaster {
        if let substitute = overrides.zwiftPeripheralBroadcaster { return substitute }
        return ZwiftPeripheralBroadcaster.shared
    }
    /// The stored-nights baseline the recording collector and saved-session
    /// reanalysis both score against.
    @MainActor
    var baselineTracker: BaselineTracker {
        if let substitute = overrides.baselineTracker { return substitute }
        return SessionReanalysisRoot.baselineTracker
    }
    /// The archive-change signal views observe; the collector and reanalysis bump it.
    @MainActor
    var archiveSignal: ArchiveSignal {
        if let substitute = overrides.archiveSignal { return substitute }
        return SessionReanalysisRoot.archiveSignal
    }
    /// Settings, baseline and training load the collector and reanalysis share.
    @MainActor
    var sessionScoring: SessionScoringContext {
        if let substitute = overrides.sessionScoring { return substitute }
        return SessionReanalysisRoot.scoring
    }
    /// Saved-session reanalysis: Reanalyze, the bulk passes, the session-data
    /// migrations and the rescore, CloudKit-backfill and HealthKit-sleep listeners.
    @MainActor
    var sessionReanalysis: SessionReanalysisCoordinator {
        if let substitute = overrides.sessionReanalysis { return substitute }
        return SessionReanalysisRoot.reanalysis
    }
    /// The reanalysis engine `sessionReanalysis` is built around, for manual
    /// windows, sleep-boundary edits and segment unlinks.
    @MainActor
    var reanalysisService: ReanalysisService { sessionReanalysis.service }
    /// The saved-night vitals backfill `sessionReanalysis` holds, for the
    /// Recovery detail screen's own fetch.
    @MainActor
    var vitalsBackfill: VitalsBackfillCoordinator { sessionReanalysis.vitalsBackfill }
}

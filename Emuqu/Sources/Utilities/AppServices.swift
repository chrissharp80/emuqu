// The container's app-services group: audio session, notifications, power, haptics,
// telemetry, purchases and the watch link. Part of the composition root.

import Foundation
import os
import SwiftUI

/// App services: sync, store, notifications, diagnostics.
struct AppServices: Sendable {
    let overrides: AppDependencies.Overrides

    var audioSessionCoordinator: AudioSessionCoordinator {
        if let substitute = overrides.audioSessionCoordinator { return substitute }
        return AudioSessionCoordinator.shared
    }
    var languageManager: LanguageManager {
        if let substitute = overrides.languageManager { return substitute }
        return LanguageManager.shared
    }
    @MainActor
    var morningNotificationScheduler: MorningNotificationScheduler {
        if let substitute = overrides.morningNotificationScheduler { return substitute }
        return MorningNotificationScheduler.shared
    }
    @MainActor
    var powerStatePolicy: PowerStatePolicy {
        if let substitute = overrides.powerStatePolicy { return substitute }
        return PowerStatePolicy.shared
    }
    @MainActor
    var hapticCuePlayer: HapticCuePlayer {
        if let substitute = overrides.hapticCuePlayer { return substitute }
        return HapticCuePlayer.shared
    }
    @MainActor
    var screenWake: ScreenWakeController {
        if let substitute = overrides.screenWake { return substitute }
        return ScreenWakeController.shared
    }
    @MainActor
    var preScorePromptTelemetry: PreScorePromptTelemetry {
        if let substitute = overrides.preScorePromptTelemetry { return substitute }
        return PreScorePromptTelemetry.shared
    }
    @MainActor
    var recoveryScoreFeedbackStore: RecoveryScoreFeedbackStore {
        if let substitute = overrides.recoveryScoreFeedbackStore { return substitute }
        return RecoveryScoreFeedbackStore.shared
    }
    @MainActor
    var storeKitManager: StoreKitManager {
        if let substitute = overrides.storeKitManager { return substitute }
        return StoreKitManager.shared
    }
    @MainActor
    var validationTelemetry: ValidationTelemetry {
        if let substitute = overrides.validationTelemetry { return substitute }
        return ValidationTelemetry.shared
    }
    @MainActor
    var watchConnectivityBridge: WatchConnectivityBridge {
        if let substitute = overrides.watchConnectivityBridge { return substitute }
        return WatchConnectivityBridge.shared
    }
}

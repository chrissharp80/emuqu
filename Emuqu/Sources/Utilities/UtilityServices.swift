// The container's utilities group: the clock, models, view-level caches and
// launch plumbing. Part of the composition root.

import Foundation
import os
import SwiftUI

/// Utilities, models, view-level caches and launch plumbing.
struct UtilityServices: Sendable {
    let overrides: AppDependencies.Overrides

    /// Now: the device clock, unless the container sets another clock.
    var now: Date { overrides.clock?() ?? Date() }
    @MainActor
    var alpha1StatsCache: Alpha1StatsCache {
        if let substitute = overrides.alpha1StatsCache { return substitute }
        return Alpha1StatsCache.shared
    }
    var crashLogManager: CrashLogManager {
        if let substitute = overrides.crashLogManager { return substitute }
        return CrashLogManager.shared
    }
    var debugLogger: DebugLogger {
        if let substitute = overrides.debugLogger { return substitute }
        return DebugLogger.shared
    }
    @MainActor
    var emailContactStore: EmailContactStore {
        if let substitute = overrides.emailContactStore { return substitute }
        return EmailContactStore.shared
    }
    var featureFlags: FeatureFlags {
        if let substitute = overrides.featureFlags { return substitute }
        return FeatureFlags.shared
    }
    @MainActor
    var globalKeyboardDismissal: GlobalKeyboardDismissal {
        if let substitute = overrides.globalKeyboardDismissal { return substitute }
        return GlobalKeyboardDismissal.shared
    }
    var keyboardPerfSignpost: KeyboardPerfSignpost {
        if let substitute = overrides.keyboardPerfSignpost { return substitute }
        return KeyboardPerfSignpost.shared
    }
    @MainActor
    var launchCoordinator: LaunchCoordinator {
        if let substitute = overrides.launchCoordinator { return substitute }
        return LaunchCoordinator.shared
    }
    var organizedZonesCache: OrganizedZonesCache {
        if let substitute = overrides.organizedZonesCache { return substitute }
        return OrganizedZonesCache.shared
    }
    @MainActor
    var recorderBox: RecorderBox {
        if let substitute = overrides.recorderBox { return substitute }
        return RecorderBox.shared
    }
    /// Holds the app's recording collector once `RRCollector.makeDefault` binds it.
    var collectorBox: CollectorBox {
        if let substitute = overrides.collectorBox { return substitute }
        return CollectorBox.shared
    }
    var settingsManager: SettingsManager {
        if let substitute = overrides.settingsManager { return substitute }
        return SettingsManager.shared
    }
    var systemDiagnosticsManager: SystemDiagnosticsManager {
        if let substitute = overrides.systemDiagnosticsManager { return substitute }
        return SystemDiagnosticsManager.shared
    }
}

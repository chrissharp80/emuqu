// Every UserDefaults key the app uses, named once.

import Foundation

/// Centralized registry of all UserDefaults keys used across the app.
/// Each key is defined once here; usage sites reference these constants
/// instead of raw string literals to prevent typos and make auditing easy.
enum UserDefaultsKeys {
    /// -- Recording State (PersistedRecordingState) --
    static let persistedRecordingState = "RRCollector.persistedRecordingState"

    // -- RRCollector --
    static let activeRecordingStartTime = "RRCollector.activeRecordingStartTime"
    static let activeRecordingSessionId = "RRCollector.activeRecordingSessionId"
    static let activeRecordingSessionType = "RRCollector.activeRecordingSessionType"
    static let pausedSessionId = "RRCollector.pausedSessionId"
    static let mergeDataLossRepaired = "RRCollector.mergeDataLossRepaired.v6"

    // -- PolarManager --
    static let knownDevices = "PolarManager.knownDevices"
    static let lastConnectedTime = "PolarManager.lastConnectedTime"
    /// Legacy key, migrated on first load
    static let legacyLastDeviceId = "PolarManager.lastDeviceId"

    // -- CloudKit Sync --
    static let cloudKitZoneCreated = "CloudKitZoneCreated"
    static let cloudKitMayHoldSessions = "CloudKitMayHoldSessions"
    static let cloudKitChangeToken = "CloudKitChangeToken"
    static let cloudKitLastSyncDate = "CloudKitLastSyncDate"

    // -- Debug / Logging --
    static let persistentLoggingEnabled = "PersistentLoggingEnabled"

    /// -- Settings --
    static let disclaimerAccepted = "hasAcceptedHealthDisclaimer"

    /// -- Trial --
    static let lastTrialReminderDate = "lastTrialReminderDate"

    /// -- Apple Health --
    /// Set when onboarding's "Skip for now" is tapped on the Apple Health
    /// page; cleared by any request for access. See
    /// `AppLaunchTasks.healthAccessLaunchFlow`.
    static let healthAccessSkipped = "healthAccessSkippedInOnboarding"

    // Legacy recording keys are the same as activeRecording* above —
    // PersistedRecordingState migrates from those 3 keys into a single atomic key.
}

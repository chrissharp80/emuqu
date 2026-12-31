// The UserDefaults mirror the heavy singletons read before the settings file
// has loaded, and whether the screen is kept on during a recording.

import Foundation

extension UserSettings {
    /// UserDefaults mirror keys. The heavy singletons (which can init
    /// before SettingsManager.shared has finished loading the settings
    /// JSON from the App Group container) peek these keys directly.
    /// Write-through happens on every save in `SettingsManager.save()`.
    enum PerformanceFlagKey: String {
        case enableAIAssistant = "perf.enableAIAssistant"
        case enableVoiceMode = "perf.enableVoiceMode"
        case enableWatchConnectivity = "perf.enableWatchConnectivity"
    }

    /// Read a performance flag from UserDefaults at app-launch time
    /// (before SettingsManager.shared has finished reading the JSON
    /// settings file). Defaults to true if no value is set — preserves
    /// existing-user behaviour on first run after the toggles ship.
    static func performanceFlag(_ key: PerformanceFlagKey) -> Bool {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: key.rawValue) == nil { return true }
        return defaults.bool(forKey: key.rawValue)
    }

    /// Should the app pin the screen awake during recording right now?
    /// True only when (a) the user opted in via the toggle AND (b) iOS
    /// Low Power Mode is OFF. LPM is the user explicitly telling the
    /// system "save battery" — overriding it with a private app
    /// preference would be rude ("doesn't obey her system battery
    /// prefs"). Every keep-awake hold (`ScreenWakeController.keepAwake`)
    /// is gated on this instead of the raw toggle.
    var shouldKeepScreenOnDuringRecording: Bool {
        keepScreenOnDuringRecording && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }
}

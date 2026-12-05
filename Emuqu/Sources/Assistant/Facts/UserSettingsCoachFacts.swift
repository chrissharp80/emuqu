import Foundation

// The settings that shape what the coach does and says: the training goal,
// the peaking and overreach modes, the spoken coach and its alerts, the
// reports, heat tracking and sync. Without them the coach could not answer
// "why didn't you tell me about the turn" or "is heat tracking on", and the
// prompt's turn-alert guidance branched on settings it could not read.
extension UserProfileNamespace {
    /// One setting: its key under `user.settings.`, what it means, and its value.
    private struct CoachSetting {
        let key: String
        let meaning: String
        let value: @Sendable (UserSettings) -> FactValue
    }

    private static let coachSettings: [CoachSetting] = [
        .init(key: "training_goal", meaning: "the training goal the user picked: 'maintain', 'build' or 'peak'; it frames training advice and does not change the recovery score") {
            .string($0.trainingGoal.rawValue)
        },
        .init(key: "peaking_detection_enabled", meaning: "whether the app watches for a taper and peak before an event") { .boolean($0.peakingDetectionEnabled) },
        .init(key: "intentional_overreach_active", meaning: "whether the user has said they are overreaching on purpose (a camp or build block); high-load warnings are softened while it is in effect") {
            .boolean($0.isIntentionalOverreachInEffect)
        },
        .init(key: "coach_alerts_enabled", meaning: "whether the spoken coach gives alerts during a workout") { .boolean($0.coachAlertsEnabled) },
        .init(key: "periodic_coach_updates_enabled", meaning: "whether the spoken coach gives regular check-ins during a workout") { .boolean($0.enablePeriodicCoachUpdates) },
        .init(key: "mile_marker_alerts_enabled", meaning: "whether each mile or kilometre is announced during a workout") { .boolean($0.enableMileMarkerNotifications) },
        .init(key: "turn_by_turn_alerts_enabled", meaning: "whether turns on a followed route are announced") { .boolean($0.enableTurnByTurnAlerts) },
        .init(key: "turn_recap_updates_enabled", meaning: "whether a short recap is spoken after each turn of a followed route") { .boolean($0.enableTurnMarkerUpdates) },
        .init(key: "voice_mode_enabled", meaning: "whether the user can talk to the coach by voice") { .boolean($0.enableVoiceMode) },
        .init(key: "daily_report_enabled", meaning: "whether a daily report is sent") { .boolean($0.dailyReportEnabled) },
        .init(key: "auto_coach_report_enabled", meaning: "whether a coach report is emailed after each workout") { .boolean($0.enableAutoCoachReport) },
        .init(key: "heat_tracking_enabled", meaning: "whether heat acclimation is tracked from hot workouts") { .boolean($0.heatTrackingEnabled) },
        .init(
            key: "hrr_from_peak",
            meaning: "whether heart-rate recovery is shown from the workout's peak heart rate instead of the heart rate at Stop (workouts recorded before the peak was stored stay measured from Stop)"
        ) { .boolean($0.hrrFromPeak) },
        .init(key: "icloud_sync_enabled", meaning: "whether the user's data syncs through iCloud") { .boolean($0.iCloudSyncEnabled) },
        .init(key: "watch_connectivity_enabled", meaning: "whether the Apple Watch app is connected to the phone app") { .boolean($0.enableWatchConnectivity) }
    ]

    /// Every coach setting as a fact, `user.settings.<key>`.
    var coachSettingEntries: [FactEntry] {
        Self.coachSettings.map { setting in
            .fixed(key: "user.settings.\(setting.key)", description: "In Settings: \(setting.meaning).", valueType: "Value") {
                setting.value(self.settings())
            }
        }
    }

    /// The `get_user` settings bundle's rows for them.
    static var coachSettingBundleRows: [(String, String)] {
        coachSettings.map { ($0.key, "user.settings.\($0.key)") }
    }
}

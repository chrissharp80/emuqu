// Snapshot of the user's max HR, body weight and FTPs the workout cards compute with.

import SwiftUI

// Thin snapshot accessor so the extension file doesn't have to import
// everything SettingsManager depends on. A plain value type, NOT a
// singleton: `snapshot()` returns a fresh copy on each call.
struct UserSettingsBridge {
    let userMaxHR: Int
    let weightKg: Double
    /// The FTPs a workout's load is scored with (`preferredTrainingLoad`).
    let ftp: TrainingLoadPrecedence.FTPAnchors
    /// Whether the max HR and the weight rest on a profile value Apple Health
    /// filled in, noted on a workout whose snapshot they rebuild
    /// (`WorkoutMetadata.noteProfileFiguresRebuilt`).
    let profileFromAppleHealth: CloudSessionPayload.ProfileFromAppleHealth

    /// Snapshot `settingsManager`'s current state.
    static func snapshot(of settingsManager: SettingsManager) -> UserSettingsBridge {
        let s = settingsManager.settingsSnapshot
        return UserSettingsBridge(
            userMaxHR: s.effectiveMaxHR,
            weightKg: s.effectiveBodyWeightKg,
            ftp: .current(s),
            profileFromAppleHealth: CloudSessionPayload.ProfileFromAppleHealth(s)
        )
    }
}

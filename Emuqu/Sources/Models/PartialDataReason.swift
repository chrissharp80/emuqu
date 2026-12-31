// Why a recovered workout's data is incomplete.

import Foundation

/// Why a workout's data is incomplete. Set by the recovery path when
/// reconstructing a session whose normal `Stop` finalize never ran.
enum PartialDataReason: String, Codable, Equatable {
    /// App crashed or was force-quit mid-recording. Detected at launch
    /// via `PersistedRecordingState` + on-disk RR/track backups.
    case appCrashed
    /// Strap battery died or fell out of range; the recording phase
    /// continued without HR data, so HR-based metrics cover only the
    /// first portion of the session.
    case strapDisconnected
    /// User-driven: tapped Save-as-Complete on the launch interruption
    /// alert without resuming, accepting the partial record as final.
    case userInterrupted

    /// Short user-facing label rendered in the summary "Estimated"
    /// chip, alongside the metric values.
    var displayLabel: String {
        let b = LanguageManager.appBundle
        return switch self {
        case .appCrashed: String(localized: "Estimated — partial HR data", bundle: b)
        case .strapDisconnected: String(localized: "Estimated — strap dropout", bundle: b)
        case .userInterrupted: String(localized: "Saved as partial — interrupted", bundle: b)
        }
    }
}

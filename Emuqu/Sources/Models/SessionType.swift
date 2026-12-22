// What kind of session a recording is, and the length that makes an untyped
// recording an overnight one.

import Foundation
import UIKit

/// Type of HRV session - affects how it's stored and analyzed
enum SessionType: String, Codable, CaseIterable {
    case overnight // Primary daily reading (used in trends)
    case nap // Nap recording (separate from daily readings)
    case quick // Quick spot-check readings (2-5 min)
    case breathe // Apple Watch Breathe app HRV reading (SDNN only)
    case workout // Fitness effort capture — pairs with HRVSession.workoutMetadata

    var displayName: String {
        switch self {
        case .overnight: String(localized: "Overnight", bundle: LanguageManager.appBundle)
        case .nap: String(localized: "Nap", bundle: LanguageManager.appBundle)
        case .quick: String(localized: "Quick Reading", bundle: LanguageManager.appBundle)
        case .breathe: String(localized: "Watch Breathe", bundle: LanguageManager.appBundle)
        case .workout: String(localized: "Workout", bundle: LanguageManager.appBundle)
        }
    }

    var icon: String {
        switch self {
        case .overnight: "moon.stars.fill"
        case .nap: "powersleep"
        case .quick: "bolt.fill"
        case .breathe: "applewatch"
        case .workout: "figure.run"
        }
    }
}

extension SessionType {
    /// The type of a recording that states none (a recovered backup with no
    /// recorded type, a single-file RR import, an Emuqu export from before
    /// the `session_type` column): an overnight when it holds at least
    /// `overnightMinimumBeats` beats over at least `overnightMinimumDuration`
    /// (about an hour at 65 bpm, the least that reads as a night under the
    /// strap), otherwise a quick reading. A typical night holds 28,000 beats
    /// or more. A short recording typed as an overnight is scored as a night,
    /// and the archive's same-night merge folds it into the real night beside
    /// it; a quick reading is never folded into a night.
    static func ofUntypedRecording(beatCount: Int, duration: TimeInterval) -> SessionType {
        beatCount >= overnightMinimumBeats && duration >= overnightMinimumDuration ? .overnight : .quick
    }

    static let overnightMinimumBeats = 4_000
    static let overnightMinimumDuration: TimeInterval = 60 * 60
}

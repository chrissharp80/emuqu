import CoreLocation
import SwiftUI

/// The workout statistics cards of the post-workout summary: pace, heart rate,
/// power and cadence charts, the elevation profile, the heart-rate-recovery
/// card and the derived display values that sit beside them.
///
/// It needs the
/// session, the settings object and the GPS track; `units` reads the
/// process-wide store.
///
/// `elevationSeries` and `hrrProvenanceLabel` are statics here: both touch
/// no instance state, and only these cards use them.
///
/// Deliberately NOT a `View`: it returns view trees into the host view's
/// body, so SwiftUI view identity, animation and `@State` stay the host's.
/// `@MainActor` because those trees are built inside the host's
/// main-actor-isolated `body`.
@MainActor
struct WorkoutStatsCards {
    /// The session, kept on the heap: held inline it is several kilobytes,
    /// copied into every Debug frame that builds one of these, and a screen
    /// that builds several at once can run out the main-thread stack
    /// (`ViewSizeTests`).
    private let sessionBox: HeapValue<HRVSession>
    let settingsManager: SettingsManager
    let track: [CLLocation]
    /// Where this process's heart-rate-recovery capture for the session
    /// stands (`WorkoutLifecycle.hrrCaptures`); nil when none ran here.
    let hrrCapture: HRRCaptureState?

    init(session: HRVSession, settingsManager: SettingsManager, track: [CLLocation], hrrCapture: HRRCaptureState? = nil) {
        sessionBox = HeapValue(session)
        self.settingsManager = settingsManager
        self.track = track
        self.hrrCapture = hrrCapture
    }

    var session: HRVSession { sessionBox.value }

    var units: UnitsPreference { UnitsPreferenceStore.current }
}

extension WorkoutStatsCards {
    // MARK: - Headline-card derived values
    //
    // Pulled from the captured sample series (WorkoutMetadata.samples) with
    // fallback to aggregates. All return Strings (or nil) so the card can
    // conditionally show rows without null-check noise inline.

    /// Un-paused time; see `WorkoutActiveTime`.
    var activeDuration: TimeInterval? {
        WorkoutActiveTime.seconds(metadata: session.workoutMetadata, wallClock: session.duration)
    }

    /// H:MM:SS, or M:SS under an hour (`formatMMSS`).
    func formatDuration(sec: Int) -> String {
        let h = sec / 3600, m = (sec % 3600) / 60, s = sec % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return formatMMSS(sec)
    }

    /// The active (un-paused) duration as `formatDuration` writes it; nil
    /// without a duration. For the summary hero, so it shows the time the
    /// recorder's clock ran rather than wall clock including pauses.
    var activeDurationDisplay: String? {
        activeDuration.map { formatDuration(sec: Int($0)) }
    }

    var avgPaceDisplay: String? {
        // Overall avg = active time / distance. More meaningful than averaging
        // per-sample pace (which can be skewed by stationary periods); paused
        // time is left out, as the recorder's clock leaves it out.
        guard let distance = session.workoutMetadata?.distanceMeters, distance > WorkoutFigureMinimums.paceMeters,
              let duration = activeDuration, duration > WorkoutFigureMinimums.paceSeconds
        else { return nil }
        return units.formatPace(elapsedSec: Int(duration), distanceMeters: distance)
    }

    var peakHRDisplay: String? {
        guard let samples = session.workoutMetadata?.samples,
              let peak = samples.compactMap({ $0.heartRate }).max()
        else { return nil }
        return String(localized: "\(peak) bpm", bundle: LanguageManager.appBundle)
    }

    var avgCadenceDisplay: String? {
        guard let samples = session.workoutMetadata?.samples else { return nil }
        let values = samples.compactMap { $0.cadenceStepsPerMin }.filter { $0 > 0 }
        guard !values.isEmpty else { return nil }
        let avg = values.reduce(0, +) / Double(values.count)
        return String(localized: "\(Int(avg.rounded())) spm", bundle: LanguageManager.appBundle)
    }

    func formatMMSS(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%d:%02d", m, s)
    }
}

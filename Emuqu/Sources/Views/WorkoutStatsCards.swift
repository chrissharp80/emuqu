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

/// Active (un-paused) workout time for display: duration, average pace and
/// calories, the moving time every other workout figure is measured on
/// (`WorkoutMetadata.movingSeconds(wallClockDuration:)`, as
/// `HRVSession.activeWorkoutSeconds` reads it). A workout saved with its
/// active time (`WorkoutMetadata.activeSeconds`, the wall clock less the
/// pauses) shows that: its samples can stop while the phone is locked. One
/// saved before shows what it always did: the samples are stamped with the
/// recorder's clock, which stops while paused, so the last sample's offset
/// is the active time; with no samples, the wall-clock start → end less the
/// recorded pauses; with no workout metadata, the wall clock.
enum WorkoutActiveTime {
    static func seconds(metadata: WorkoutMetadata?, wallClock: TimeInterval?) -> TimeInterval? {
        guard let metadata else { return wallClock }
        return metadata.movingSeconds(wallClockDuration: wallClock)
    }
}

/// The least a workout must hold before a figure derived from it is shown;
/// below these the division gives a number that means nothing.
enum WorkoutFigureMinimums {
    /// An average pace: active time over distance.
    static let paceSeconds: TimeInterval = 10
    /// The distance an average pace, a route repeat or a stride length needs.
    static let paceMeters: Double = 100
    /// The live pace tile's running average, shown from early in the workout.
    static let livePaceMeters: Double = 50
    /// A per-hour rate (VAM, calorie rate), a stride length, and a route
    /// repeat's pace against its baseline.
    static let rateSeconds: TimeInterval = 60
    /// The climb a VAM figure needs.
    static let climbMeters: Double = 10
    /// The samples a moving-time share needs.
    static let movingTimeSamples = 10
    /// A grade-adjusted pace: enough paced samples, time and distance for
    /// the net climb to be a real one.
    static let gradeAdjustedPacedSamples = 30
    static let gradeAdjustedSeconds: TimeInterval = 300
    static let gradeAdjustedMeters: Double = 500
}

/// Unit symbols and measurements in the app language ("km", "mi", "ft",
/// "km/h", "kcal"), via `MeasurementFormatter` so no unit string needs a
/// catalog entry. Always the unit passed in: the caller has already applied
/// the user's units preference.
enum LocalizedUnit {
    static func symbol(_ unit: Unit) -> String {
        formatter(fractionDigits: 0).string(from: unit)
    }

    static func format(_ value: Double, _ unit: Unit, fractionDigits: Int = 0) -> String {
        formatter(fractionDigits: fractionDigits).string(from: Measurement(value: value, unit: unit))
    }

    private static func formatter(fractionDigits: Int) -> MeasurementFormatter {
        let f = MeasurementFormatter()
        f.locale = LanguageManager.appLocale
        f.unitStyle = .medium
        f.unitOptions = .providedUnit
        f.numberFormatter.locale = LanguageManager.appLocale
        f.numberFormatter.minimumFractionDigits = fractionDigits
        f.numberFormatter.maximumFractionDigits = fractionDigits
        return f
    }
}

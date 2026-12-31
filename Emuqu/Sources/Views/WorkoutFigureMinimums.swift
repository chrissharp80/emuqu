// The least a workout must hold before a figure derived from it is shown.

import CoreLocation
import SwiftUI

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

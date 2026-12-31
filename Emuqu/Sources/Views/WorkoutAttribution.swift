// Steps, distance and flights Apple Health counted inside today's workouts.

import Charts
import CoreLocation
import MapKit
import SwiftUI

/// Steps, distance and flights Apple Health counted inside today's workouts.
struct WorkoutAttribution: Equatable, Sendable {
    var steps: Int
    var distanceMeters: Double
    var flights: Int

    static let zero = WorkoutAttribution(steps: 0, distanceMeters: 0, flights: 0)

    /// The windows' totals; nil when Apple Health did not answer for any of them.
    static func total(of windows: [HealthKitManager.DayActivityAnswer]) -> WorkoutAttribution? {
        var total = WorkoutAttribution.zero
        for window in windows {
            guard let day = window.activity else { return nil }
            total.steps += day.stepCount
            total.distanceMeters += day.distanceMeters
            total.flights += day.flightsClimbed
        }
        return total
    }
}

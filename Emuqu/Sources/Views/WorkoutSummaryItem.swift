// The single presentation item for the Fitness tab's workout summary.

import Charts
import CoreLocation
import MapKit
import SwiftUI

/// Single presentation item for the workout summary, so there is exactly one
/// destination for the just-finished and the tapped workout.
/// `isJustCompleted` distinguishes the post-recording flow (which acknowledges
/// the finished recorder on dismiss) from tapping an old workout in Recent.
struct WorkoutSummaryItem: Identifiable {
    let session: HRVSession
    let isJustCompleted: Bool
    var id: UUID { session.id }
}

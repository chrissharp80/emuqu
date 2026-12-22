// The single presentation item for the Fitness tab's workout-summary sheet.

import Charts
import CoreLocation
import MapKit
import SwiftUI

/// Single presentation item for the workout-summary sheet, so there's exactly
/// ONE `.sheet(item:)` (two stacked ones drop the second).
/// `isJustCompleted` distinguishes the post-recording flow (which acknowledges
/// the finished recorder on dismiss) from tapping an old workout in Recent.
struct WorkoutSummaryItem: Identifiable {
    let session: HRVSession
    let isJustCompleted: Bool
    var id: UUID { session.id }
}

// The newest recent workout with a GPS route, for GPX download.

import Charts
import CoreLocation
import MapKit
import SwiftUI

/// The newest recent workout with a GPS route, or none, with how many
/// workouts could not be read on the way.
enum LatestRoute {
    /// A route, and how many newer workouts could not be read.
    case found(session: HRVSession, polyline: Data, unreadableNewer: Int)
    /// No readable workout has a route; `unreadable` could not be read.
    case none(unreadable: Int)
}

// What a GPX import came to.

import Charts
import CoreLocation
import MapKit
import SwiftUI

/// What a GPX import came to, handed from the detached import to the tab.
enum GPXImportOutcome: Sendable {
    /// A workout with the same start is already archived; nothing was written.
    case duplicate
    case imported(sport: Sport, minutes: Int, points: Int)
    /// The read, parse or archive write threw; the error's description.
    case failed(String)
}

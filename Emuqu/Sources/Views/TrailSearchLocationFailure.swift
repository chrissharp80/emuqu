// What a failed trail-search location lookup means for the sheet.

@preconcurrency import CoreLocation
import MapKit
import SwiftUI

/// What a failed trail-search location lookup means for the sheet.
enum TrailSearchLocationFailure: Equatable {
    /// Location access is denied or restricted: no fix will arrive, so the
    /// sheet points at Settings.
    case denied
    /// The lookup ended without a fix (timeout, no usable fix, location
    /// services off): the sheet offers "Try again".
    case gaveUp
    /// The sheet closed or the user asked again: nothing to show.
    case cancelled

    static func of(_ error: Error) -> TrailSearchLocationFailure {
        if error is CancellationError { return .cancelled }
        if (error as? LocationFinder.LookupError) == .permissionDenied { return .denied }
        return .gaveUp
    }
}

import CoreLocation
import Foundation

/// What one CLGeocoder request came back with, kept apart so the backoff can
/// count each kind on purpose (`RoadGeocodingService.noteFailure`).
enum GeocodeOutcome: Sendable {
    /// At least one placemark.
    case placemarks([CLPlacemark])
    /// The geocoder answered and found nothing: an empty list or
    /// `kCLErrorGeocodeFoundNoResult`.
    case noResult
    /// `kCLErrorNetwork`, which is also how Apple reports a rate limit.
    case network
    /// `kCLErrorGeocodeCanceled`, or the caller's own task cancelled: the
    /// app stopped the request itself.
    case canceled
    /// No answer within the request's deadline.
    case timedOut
    /// Any other error.
    case failed(Error)

    init(placemarks: [CLPlacemark]) {
        self = placemarks.isEmpty ? .noResult : .placemarks(placemarks)
    }

    init(error: Error) {
        if error is DeadlineExpired {
            self = .timedOut
        } else if error is CancellationError {
            self = .canceled
        } else {
            self = Self.outcome(ofGeocoderError: error)
        }
    }

    private static func outcome(ofGeocoderError error: Error) -> GeocodeOutcome {
        switch (error as? CLError)?.code {
        case .network?: return .network
        case .geocodeCanceled?: return .canceled
        case .geocodeFoundNoResult?: return .noResult
        default: return .failed(error)
        }
    }

    /// The geocoder answered: placemarks or a deliberate "nothing here".
    var isAnswer: Bool {
        switch self {
        case .placemarks, .noResult: return true
        default: return false
        }
    }

    /// Every outcome without placemarks counts toward the backoff except the
    /// app's own cancellation. A no-result answer counts on purpose, so
    /// repeated empty areas back off.
    var countsTowardBackoff: Bool {
        switch self {
        case .placemarks, .canceled: return false
        default: return true
        }
    }

    /// The outcome for the log, with the error domain and code of a failure.
    var logDescription: String {
        switch self {
        case let .placemarks(found): return "placemarks(\(found.count))"
        case .noResult: return "noResult"
        case .network: return "network(kCLErrorNetwork)"
        case .canceled: return "canceled"
        case .timedOut: return "timedOut"
        case let .failed(error): return "failed(\((error as NSError).domain) \((error as NSError).code))"
        }
    }
}

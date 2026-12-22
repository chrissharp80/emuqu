// A timestamped marker on a workout's post-session timeline.

import Foundation

/// A timestamped marker for the post-session timeline (interval transitions,
/// hill crests, user taps, sensor disconnects). Nothing in the app places
/// markers today; the type is kept so `liveMarkers` stored by another build
/// still decodes and round-trips.
struct LiveMarker: Codable, Equatable {
    enum Kind: String, Codable {
        case userFlag
        case intervalStart
        case intervalEnd
        case hillTop
        case strapDisconnect
        case strapReconnect
        case autoPause
        case autoResume
    }

    let kind: Kind
    let offsetSec: Double
    let note: String?
}

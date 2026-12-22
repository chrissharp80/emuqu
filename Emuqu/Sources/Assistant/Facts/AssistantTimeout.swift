import Foundation

/// How long each wait inside Flo may take before the answer goes on without
/// it, each with the reason for its length. Every wait names one
/// (`FactResolveTimeout.withTimeout`, `AssistantViewModel.collect`); none
/// writes its own number.
struct AssistantTimeout: Sendable, Equatable {
    let seconds: Double

    /// One read on the phone: a HealthKit sample or profile query, today's
    /// activity, a map search nearby, a road or saved-route lookup from the
    /// cached tiles. Three seconds is already slow for these.
    static let onDeviceRead = AssistantTimeout(seconds: 3)
    /// A HealthKit read across days or across a night (the week's activity,
    /// a night's live sleep and vitals, heart rate over the last ten
    /// minutes), which pages through samples.
    static let healthKitHistory = AssistantTimeout(seconds: 5)
    /// Apple Maps directions: one network request.
    static let directions = AssistantTimeout(seconds: 4)
    /// A cold GPS fix: `LocationFinder`'s own 5 s fix timeout and the hop back.
    static let coldLocationFix = AssistantTimeout(seconds: 7)
    /// Heat acclimatization: decodes every outdoor workout in the replay
    /// window and reads Apple Health's workouts.
    static let heatAcclimatization = AssistantTimeout(seconds: 8)
    /// A queued forward geocode: an in-flight geocoder call (5 s at most),
    /// the 1 s rate floor, then its own call of 5 s at most, so a shorter cap
    /// would report a slow but valid address as unmatched.
    static let forwardGeocode = AssistantTimeout(seconds: 12)
    /// A web search round trip, wider than the request's own 12 s timeout so
    /// a network error normally arrives first.
    static let webSearch = AssistantTimeout(seconds: 15)
    /// The best-effort summary of turns that fell out of the history window,
    /// which the user's question waits behind.
    static let conversationSummary = AssistantTimeout(seconds: 5)
    /// The best-effort pass for memory suggestions after a reply.
    static let factExtraction = AssistantTimeout(seconds: 8)
}

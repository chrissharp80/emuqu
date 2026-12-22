// location.set_address: forward-geocoding an address the user gave, and the
// confirmation and length rules every typed address passes.

import CoreLocation
import Foundation

extension WorkoutLiveCoachingNamespace {
    // ── Forward geocoding (AI-driven location override) ───────
    var locationSetAddressEntry: FactEntry {
        .actionAsync(
            key: "location.set_address",
            description: """
            [ACTION] Forward-geocode a free-text address the user TOLD you (e.g. 'I'm at the corner of Elm and 5th in Springfield', 'I'm at Lakeside Park entrance'). Apple's geocoder resolves loose natural-language queries — most corner-of \
            / landmark / address phrasings work. On success, the resolved road / city / state / country override the ambient road context so all subsequent live-location reads (and your own next-turn answers) reflect what the user said. \
            Use this when `workout.live.location.road` returns missing or stale and the user provides a verbal location. Returns the resolved address record on success; returns invalidParameter when the geocoder \
            can't match or can't be reached, and notRecorded when it doesn't answer in time (retry, don't ask the user to rephrase). The first call \
            changes nothing and returns status=confirmation_required with an ask_user question: ask it and end your reply; call again with the same address only if their next message is a plain yes.
            """,
            parameters: [
                ActionParam("address", "The free-text address the user gave. Examples: 'corner of Elm Pkwy and Hill Rd, Springfield', 'Lakeside Park trailhead', '1600 Pennsylvania Ave Washington DC'. Pass it verbatim — Apple's geocoder handles the parsing.")
            ],
            writes: .confirmed
        ) { args in await self.resolveLocationSetAddress(args) }
    }

    @MainActor private func resolveLocationSetAddress(_ args: [String: String]) async -> FactValue {
        let query = FactTextArgument.singleLine(args["address"])
        guard !query.isEmpty else {
            return .missing(reason: .invalidParameter, detail: "address is required")
        }
        if let unconfirmed = addressUnconfirmed(query) { return unconfirmed }
        switch await geocodedRoadContext(query) {
        case let .matched(context)?:
            // Apply the override on MainActor so the published
            // `current` propagates correctly.
            services.roadGeocodingService.overrideContext(context)
            return .record(roadContextRecord(context))
        case .unmatched?:
            return .missing(reason: .invalidParameter, detail: "geocoder couldn't match '\(query)' or couldn't be reached — if it already names a street and city, try again shortly; otherwise ask for a more specific address (street + city)")
        case nil:
            return .missing(reason: .notRecorded, detail: "the geocoder didn't answer in time (slow network or rate limit) — the address may be fine; try again in a moment rather than asking the user to rephrase it")
        }
    }

    /// The answer asking the user first, else nil once they confirmed this
    /// address. An address the model took from what it read (a web page, a
    /// route or road name) would move every later location answer.
    @MainActor private func addressUnconfirmed(_ query: String) -> FactValue? {
        Self.unconfirmedAddress(
            query, action: "location.set_address", question: Self.setAddressQuestion(query),
            context: .live(services)
        )
    }

    /// The longest free-text address the assistant may act on. It is shown
    /// whole in the app's question, and an address is a line, not a page.
    static let maxAddressLength = 200

    /// Why the assistant may not act on a free-text address the model
    /// supplied yet: it is too long, or the user has not confirmed it under
    /// the app's question. Nil once they have.
    @MainActor
    static func unconfirmedAddress(
        _ address: String, action: String, question: String, context: AssistantMemoryNamespace.DestructiveActionContext
    ) -> FactValue? {
        if let tooLong = addressTooLong(address) { return tooLong }
        return context.gate(action: action, target: address, question: question)
    }

    /// The refusal for an address longer than `maxAddressLength`, else nil.
    static func addressTooLong(_ address: String) -> FactValue? {
        guard address.count > maxAddressLength else { return nil }
        return .missing(
            reason: .invalidParameter,
            detail: "the address is \(address.count) characters; keep it to \(maxAddressLength) or fewer and call again"
        )
    }

    static func setAddressQuestion(_ address: String) -> String {
        String(localized: "Set your location to “\(address)”?", bundle: LanguageManager.appBundle)
    }

    static func routeToAddressQuestion(_ address: String) -> String {
        String(localized: "Get directions to “\(address)”?", bundle: LanguageManager.appBundle)
    }

    /// What a forward geocode came back with; nil from the timeout race
    /// means it did not come back in time.
    private enum AddressLookup: Sendable {
        case matched(RoadGeocodingService.RoadContext)
        case unmatched
    }

    // Forward-geocode is async; suspend on it directly.
    // Suspending timeout race (no semaphore bridge), so the MainActor is
    // never parked, for `AssistantTimeout.forwardGeocode` (forward
    // geocodes have no failure backoff, only the rate floor). A timeout is kept
    // apart from a no-match so the model doesn't ask the user to rephrase
    // an address that was never checked.
    @MainActor private func geocodedRoadContext(_ query: String) async -> AddressLookup? {
        let geocoding = services.roadGeocodingService
        return await FactResolveTimeout.withTimeout(.forwardGeocode) {
            if let context = await geocoding.geocodeAddress(query) {
                return AddressLookup.matched(context)
            }
            return AddressLookup.unmatched
        }
    }

    private func roadContextRecord(_ context: RoadGeocodingService.RoadContext) -> [String: FactValue] {
        [
            "status": .string("resolved"),
            "road": .from(context.road),
            "locality": .from(context.locality),
            "administrative_area": .from(context.administrativeArea),
            "country": .from(context.country),
            "country_code": .from(context.countryCode),
            "compact_address": .string(context.compactAddress),
            "lat": .double(context.observedAtCoord.latitude),
            "lon": .double(context.observedAtCoord.longitude)
        ]
    }
}

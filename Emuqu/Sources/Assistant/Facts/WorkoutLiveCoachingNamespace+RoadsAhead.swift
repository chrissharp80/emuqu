// location.roads_ahead: forward-looking road awareness from the OSM road graph,
// and the safety rule that withholds a road name the engine is unsure of.

import CoreLocation
import Foundation

extension WorkoutLiveCoachingNamespace {
    // `location.roads_ahead`: forward-looking
    // road network awareness ("you're approaching Birch Lane
    // in 200 ft") WITHOUT a destination route engaged.
    // Built on RoadAwarenessEngine over the OSM road graph
    // fetched + cached by RoadGraphService. Pure tile-cached
    // after the first call into a cell — no per-query latency
    // for repeated lookups within a 250 m radius. Returns a
    // structured event list AND a pre-built spoken phrase
    // the AI can read verbatim.
    var locationRoadsAheadEntry: FactEntry {
        .actionAsync(
            key: "location.roads_ahead",
            description: """
            [ACTION] Forward-looking road awareness — what's on the road AHEAD of the user, NOT behind them. Returns: current_road (snapped from OSM, may differ from `location.current.road` in newly-mapped areas), confidence (0–1, low \
            values mean don't quote a road name), road_continues_for_meters (distance until the current road ends or the name changes), events (ordered list of upcoming intersections with cross_streets + distance_meters + is_roundabout, OR a \
            final road_ends event with continuations). Each event includes a `kind` field ('intersection' or 'road_ends') and `distance_meters`. Also returns a pre-built `phrase` ('on Willow Grove, approaching Maple Ave in 220 \
            ft') the AI can speak verbatim — but ONLY when the engine could safely construct one. When no road could be matched, the result is neighborhood_only = true with confidence 0, no current_road and no events, and a \
            phrase like 'walking through Shimokitazawa' that is safe to say; never add a road name to it. Otherwise a low-confidence match returns notRecorded: do NOT invent a road name; say 'I don't have road data for this stretch' \
            instead. Works globally where OSM has road coverage; degrades gracefully in unnamed-street regions (Japan, Korea, parts of Latin America) by falling back to that neighborhood phrasing. PRIVACY: precise location is only released during \
            an active workout — when none is running this returns notRecorded.
            """,
            parameters: [],
            writes: .readOnly
        ) { _ in await self.resolveLocationRoadsAhead() }
    }

    @MainActor private func resolveLocationRoadsAhead() async -> FactValue {
        // Privacy: gate precise location on
        // an active workout (roads_ahead returns the user's
        // snapped road + lat/lon-derived geometry).
        guard self.workoutActive() else { return self.locationGatedOffMessage() }
        guard let cachedLoc = services.ambientLocationService.cachedLocation(maxAgeSec: 60) else {
            return .missing(reason: .notRecorded, detail: "no fresh GPS fix — open the app foreground or start a workout")
        }
        let neighborhoodFallback = services.ambientLocationService.cachedResolvedAddress(maxAgeSec: 300)?.subdivision
        guard let result = await roadAwareness(at: cachedLoc, neighborhoodFallback: neighborhoodFallback) else {
            return noRoadGraphMissing
        }
        guard roadsAheadIsSafeToQuote(result) || Self.isNeighborhoodOnly(result) else { return lowConfidenceMissing }
        return .record(roadsAheadRecord(result))
    }

    private var noRoadGraphMissing: FactValue {
        .missing(
            reason: .notRecorded,
            detail: "no road graph available for this area — OSM may not have coverage, or the tile fetch timed out"
        )
    }

    // Enforce the safety contract IN CODE, not just via
    // prompt: a model can quote tentative results despite
    // the prompt rule, and a fabricated road can prompt a
    // turn the user never needed. When confidence
    // is below the safety threshold OR the engine
    // couldn't construct a phrase, return .missing so
    // the model literally can't quote a road name —
    // there's nothing to quote.
    private func roadsAheadIsSafeToQuote(_ result: RoadAwarenessEngine.AwarenessResult) -> Bool {
        result.confidence >= 0.4 && result.phrase != nil
    }

    /// Nothing snapped, so the engine fell back to the neighbourhood: a
    /// phrase with no road name and no events, which is safe to say even at
    /// zero confidence because it claims no road.
    private static func isNeighborhoodOnly(_ result: RoadAwarenessEngine.AwarenessResult) -> Bool {
        result.currentRoadName == nil && result.events.isEmpty && result.phrase != nil
    }

    // The confidence blends the snap distance (0 at the 40 m snap limit)
    // with bearing trust, so 0.4 is reached within about 34 m of a road
    // with a trusted heading and about 26 m without one.
    private var lowConfidenceMissing: FactValue {
        .missing(
            reason: .notRecorded,
            detail: "road awareness confidence too low for this fix (more than ~26 m from the nearest road without a trusted heading, ~34 m with one, or no nameable road here) — say 'I don't have road data for this stretch'"
        )
    }

    // The engine is async (tile fetch).
    // Capped at `AssistantTimeout.onDeviceRead`. iOS App Watchdog
    // kills the app at ~10 s of unresponsive main,
    // and blocking like this adds up across calls.
    // When we time out, we return nil and the caller
    // (the AI) degrades gracefully ("road data not
    // available right now"). The Overpass fetch
    // continues in the background and warms the cache
    // for the next call.
    // Implemented as a suspending timeout race (no
    // semaphore bridge) that keeps the timed-out fetch
    // running (`.keepRunning`), so the background
    // cache-warm contract above still holds.
    @MainActor private func roadAwareness(
        at location: CLLocation,
        neighborhoodFallback: String?
    ) async -> RoadAwarenessEngine.AwarenessResult? {
        await FactResolveTimeout.withTimeout(.onDeviceRead, onDeadline: .keepRunning) {
            await RoadAwarenessEngine.awareness(
                for: location,
                neighborhoodFallback: neighborhoodFallback,
                roadGraph: services.roadGraphService
            )
        }
    }

    private func roadsAheadRecord(_ result: RoadAwarenessEngine.AwarenessResult) -> [String: FactValue] {
        var rec: [String: FactValue] = [
            "confidence": .double(result.confidence),
            "neighborhood_only": .boolean(Self.isNeighborhoodOnly(result))
        ]
        if let name = result.currentRoadName {
            rec["current_road"] = .string(name)
        }
        if let cont = result.roadContinuesForMeters {
            rec["road_continues_for_meters"] = .double(cont)
        }
        if let phrase = result.phrase {
            rec["phrase"] = .string(phrase)
        }
        rec["events"] = .list(result.events.map { roadEventRecord($0) })
        return rec
    }

    private func roadEventRecord(_ event: RoadAwarenessEngine.LookaheadEvent) -> FactValue {
        var er: [String: FactValue] = [
            "distance_meters": .double(event.distanceMeters)
        ]
        switch event.kind {
        case let .intersection(crossStreets, isRoundabout):
            er["kind"] = .string("intersection")
            er["cross_streets"] = .list(crossStreets.map { .string($0) })
            er["is_roundabout"] = .boolean(isRoundabout)
        case let .roadEnds(continuations):
            er["kind"] = .string("road_ends")
            er["continuations"] = .list(continuations.map { .string($0) })
        }
        return .record(er)
    }
}

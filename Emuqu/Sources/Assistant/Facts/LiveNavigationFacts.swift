import CoreLocation
import Foundation

// The navigation half of `WorkoutLiveCoachingNamespace`: the list of its
// entries and location.journey. The workout's reverse-geocoded location and
// the location.current / location.situation actions are in
// `LiveCoachingFacts.swift`; roads ahead, the detailed location, the address
// override, directions, and the thresholds / interval / HRR capture state
// each sit in a `WorkoutLiveCoachingNamespace+<Part>.swift` file.
//
// Anything these entries call in another file is internal rather than
// `private`, because Swift's `private` does not reach across files.

extension WorkoutLiveCoachingNamespace {
    /// Journey, route topology and roads-ahead facts.
    var navigationEntries: [FactEntry] {
        [
            journeyEntry,
            locationRoadsAheadEntry,
            locationCurrentDetailedEntry,
            locationSetAddressEntry,
            directionsRouteToEntry,
            directionsNextStepEntry,
            directionsClearEntry,
            workoutLiveThresholdsActiveEntry,
            workoutLiveThresholdsAnyBreachingEntry,
            workoutLiveThresholdsBreachStateEntry,
            workoutLiveIntervalActiveEntry,
            workoutLiveIntervalCurrentStepEntry,
            workoutLiveIntervalNextStepEntry,
            workoutLiveHrrCaptureStatusEntry
        ]
    }

    // MARK: - location.journey
    //
    // A named entry, a hoisted description constant and three resolver steps,
    // rather than one deeply nested element inside the `navigationEntries`
    // array literal. The description is a `static let` because its exact text
    // is the contract sent to the model — moving it must not reflow it.

    /// Journey shape, direction and recurrence for the active breadcrumb trail.
    private var journeyEntry: FactEntry {
        .fixed(
            key: "location.journey",
            description: Self.journeyDescription,
            valueType: "Record"
        ) {
            self.resolveJourney()
        }
    }

    private func resolveJourney() -> FactValue {
        let read = services.breadcrumbStore.readActive()
        if case .unreadableForNow = read {
            return .missing(reason: .unreadable, detail: ActiveTrailRead.unlockToContinueDetail)
        }
        guard let trail = read.trail else {
            return .missing(reason: .notRecorded, detail: "no active breadcrumb trail — journey intelligence runs on a Get Me Back trail; engage Get Me Back from the Fitness tab (a workout alone does not record one)")
        }
        guard let snap = JourneyIntelligenceService.snapshot(for: trail) else {
            return .missing(reason: .notYetComputed, detail: "trail too short to infer (need at least 3 fixes)")
        }
        var rec = Self.journeyRecord(from: snap)
        // Tier 2 recurrence — match the active trail against the archive's
        // historical patterns. Only emitted when >= 2 prior matching trails
        // exist in the bucket; otherwise the model gets nothing for this slot
        // and shouldn't fabricate a "your usual route" claim.
        if let recurrence = journeyRecurrence(for: trail) {
            rec["recurrence"] = recurrence
        }
        return .record(rec)
    }

    /// The always-present half of the journey record.
    static func journeyRecord(from snap: JourneyIntelligenceService.Snapshot) -> [String: FactValue] {
        var rec: [String: FactValue] = [
            "shape": .string(snap.shape.rawValue),
            "direction": .string(snap.direction.rawValue),
            "elapsed_seconds": .double(snap.elapsedSeconds),
            "path_length_meters": .double(snap.pathLengthMeters),
            "max_distance_from_origin_meters": .double(snap.maxDistanceFromOriginMeters)
        ]
        rec["crow_fly_to_origin_meters"] = snap.crowFlyToOriginMeters.map { .double($0) }
        rec["elapsed_at_farthest_seconds"] = snap.elapsedAtFarthestSeconds.map { .double($0) }
        rec["projected_total_seconds"] = snap.projectedTotalSeconds.map { .double($0) }
        rec["projected_remaining_seconds"] = snap.projectedRemainingSeconds.map { .double($0) }
        if let label = snap.originLabel, !label.isEmpty {
            rec["origin_label"] = .string(label)
        }
        return rec
    }

    /// nil when the trail does not match a historical cluster.
    func journeyRecurrence(for trail: BreadcrumbTrail) -> FactValue? {
        let archive = services.breadcrumbStore.loadArchive()
        guard let recurrence = RecurrenceClassifier.match(current: trail, archive: archive) else { return nil }
        return .record([
            "label": .string(recurrence.label),
            "prior_occurrences": .integer(recurrence.priorOccurrences),
            "median_duration_seconds": .double(recurrence.medianDurationSeconds),
            "median_path_length_meters": .double(recurrence.medianPathLengthMeters),
            "average_match_offset_meters": .double(recurrence.averageMatchOffsetMeters)
        ])
    }

    private static let journeyDescription = """
    [INTELLIGENCE] Where the user is heading, what shape the journey has, how long until they're done, AND whether this is a recurring route — derived from the active Get Me Back breadcrumb trail (a workout alone does not record one) \
    plus the breadcrumb archive. Returns: shape ('out_and_back_outbound' | 'out_and_back_returning' | 'loop' | 'point_to_point' | 'unknown'), direction ('toward_origin' | 'away_from_origin' | 'stationary' | 'unknown'), elapsed_seconds, \
    path_length_meters, crow_fly_to_origin_meters, max_distance_from_origin_meters, elapsed_at_farthest_seconds, projected_total_seconds (out-and-back only), projected_remaining_seconds (out-and-back only), origin_label, AND \
    when the route matches a historical pattern: recurrence { label (time of day and origin, e.g. 'morning route near Cedar Ln' — no weekday), prior_occurrences (count of matching trails in the archive), median_duration_seconds (typical duration), median_path_length_meters \
    (typical distance), average_match_offset_meters (how tightly the current shape matches the cluster — under 50m = strong match, 50-75m = loose). When recurrence is present the AI can say 'this is your usual morning \
    loop, you typically finish in 47 min'. Use for any 'where am I going / how long / am I almost back / is this my normal route' question. Returns notRecorded when Get Me Back is not engaged.
    """

}

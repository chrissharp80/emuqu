import Foundation

/// The sensor a workout's saved distance (`WorkoutMetadata.distanceMeters`)
/// came from. The iPhone pedometer's distance is a Core Motion reading and a
/// distance Apple Health supplied is a HealthKit one: a provider that may
/// train on its input is given neither (`HealthDataShaping`), and the second
/// stays out of iCloud (`CloudSessionPayload`). GPS, foot pod and erg
/// distances are measured by Emuqu or a paired sensor.
enum WorkoutDistanceSource: String, Codable, Sendable {
    case gps
    case footPod
    case pedometer
    case erg
    /// Apple Health's passive walking and running distance, or a distance
    /// measured along an Apple Watch workout's route, put on a workout the
    /// app could not finish recording (`WorkoutRecoveryService`).
    case appleHealth

    /// The largest of the GPS, pedometer and foot-pod distances, as the live
    /// screen shows it, with the sensor that measured it; nil source when
    /// none measured any. A tie goes to GPS, then the foot pod, so a distance
    /// is called the pedometer's only when the pedometer alone measured that
    /// much.
    static func leading(gps: Double, pedometer: Double, footPod: Double) -> (meters: Double, source: Self?) {
        let meters = max(gps, pedometer, footPod)
        guard meters > 0 else { return (meters, nil) }
        if gps == meters { return (meters, .gps) }
        return (meters, footPod == meters ? .footPod : .pedometer)
    }
}

/// What measured a workout's distance and pace while it records, as the
/// recorder knows it each second: carried on the live snapshot
/// (`AssistantContext.LiveWorkoutSnapshot.distanceSources`) and handed to the
/// coach's fact sheet (`WorkoutAIContext.limited`), so a provider that may
/// train on its input is not given what the iPhone pedometer measured.
struct LiveDistanceSources: Codable, Equatable, Sendable {
    /// The sensor the distance shown now came from; nil before any distance.
    let current: WorkoutDistanceSource?
    /// The current pace and speed were measured from the pedometer's distance.
    let paceFromPedometer: Bool
    /// Some recorded second's distance or pace was the pedometer's
    /// (`WorkoutCapture.pedometerOffsets`), so the split paces and the trends
    /// worked out from the rows include it.
    let rowsIncludePedometer: Bool

    /// What a snapshot that did not record its sources is read as: every
    /// distance and pace the pedometer's.
    static let unrecorded = LiveDistanceSources(current: .pedometer, paceFromPedometer: true, rowsIncludePedometer: true)

    /// Whether the distance shown now is the pedometer's.
    var distanceFromPedometer: Bool { current == .pedometer }
}

extension LiveDistanceSources {
    /// The sources of this second: the leading distance's sensor, whether
    /// `pace` measured its speed from the pedometer while that sensor led,
    /// and whether an earlier row was the pedometer's.
    init(current: WorkoutDistanceSource?, pace: LivePaceEstimator, rowsIncludePedometer: Bool) {
        self.init(
            current: current, paceFromPedometer: pace.measuredByPedometer(leadingDistance: current),
            rowsIncludePedometer: rowsIncludePedometer
        )
    }
}

extension WorkoutMetadata {
    /// Whether the saved distance may be the iPhone pedometer's. With a
    /// recorded source, when that source is the pedometer. Without one (a
    /// workout saved before the source was kept, or rebuilt from per-second
    /// rows that do not say which sensor led), when the sport is one the
    /// pedometer measures (`LivePaceEstimator.countsSteps`) and either no GPS
    /// track was saved or the workout was rebuilt: nothing then shows the
    /// distance came from elsewhere.
    var distanceMayBeFromPedometer: Bool {
        if let distanceSource { return distanceSource == .pedometer }
        guard LivePaceEstimator.countsSteps(sport) else { return false }
        return gpsPolyline == nil || recoveredAt != nil
    }
}

/// Which of a saved workout's per-second rows may carry the iPhone
/// pedometer's distance or a pace measured from it.
enum PedometerRows: Equatable, Sendable {
    /// The rows at these offsets (`WorkoutMetadata.pedometerOffsets`); none
    /// when empty.
    case marked(Set<Int>)
    /// Every row: the workout's distance may be the pedometer's, or its rows
    /// were saved before they were marked in a sport the pedometer measures.
    case all

    /// Whether the row at `offset` may carry the pedometer's distance or pace.
    func contains(_ offset: Int) -> Bool {
        switch self {
        case let .marked(offsets): offsets.contains(offset)
        case .all: true
        }
    }

    /// Whether no row may.
    var isEmpty: Bool {
        if case let .marked(offsets) = self { return offsets.isEmpty }
        return false
    }
}

extension WorkoutMetadata {
    /// Whether the pedometer counted during this workout and so could have
    /// measured a row or the pace: a sport it measures
    /// (`LivePaceEstimator.countsSteps`) whose distance is not the rower's.
    var pedometerMayHaveCounted: Bool {
        LivePaceEstimator.countsSteps(sport) && distanceSource != .erg
    }

    /// The rows whose distance or pace may be the pedometer's. Every row when
    /// the saved distance may be (`distanceMayBeFromPedometer`); the marked
    /// rows when the rows were marked; and, for a workout saved before they
    /// were, every row when the pedometer counted, as a live snapshot that
    /// does not record its sources is read (`LiveDistanceSources.unrecorded`).
    var pedometerRows: PedometerRows {
        if distanceMayBeFromPedometer { return .all }
        if let pedometerOffsets { return .marked(Set(pedometerOffsets)) }
        return pedometerMayHaveCounted ? .all : .marked([])
    }

    /// The marked offsets that name one of `samples`, sorted; nil stays nil
    /// (the rows were not marked). A trim drops the marks of the rows it cuts.
    static func pedometerOffsets(_ offsets: [Int]?, in samples: [WorkoutSample]) -> [Int]? {
        offsets.map { Set(samples.map(\.offsetSec)).intersection($0).sorted() }
    }
}

import CoreLocation
import Foundation

/// The track and altitude of an archived foot workout (sections 4.1 and 18.3).
enum VO2ArchiveTrack {
    struct Track: Equatable, Sendable {
        var fixes: [VO2Fix]
        var altitudes: [VO2AltitudeSample]
        var profile: VO2RecordingProfile
        /// Grade uncertainty, in points, that every step of an older
        /// workout's stored track carries (section 18.3); 0 for every other
        /// track.
        var gradeUncertainty: Double = 0
    }

    /// Positions that pass the app's own filter carry no stored accuracy; they
    /// are treated as good to this many metres.
    static let storedFixAccuracy = 10.0
    /// Part of every archived workout's catalog fingerprint, so a change to
    /// these rules reads each workout again, including one an earlier rule
    /// left out.
    static let rulesKey = "altitude-2"
    /// A saved climb of 0 under a calculated climb above this is a total the
    /// barometer did not record, not a reference.
    static let unrecordedClimbMeters = 15.0
    /// The most the climb gap may change the walking cost by: the most any
    /// workout may claim without a lab test (section 13).
    static let worstCostShift = 0.10
    static let revisitMeters = 15.0
    static let revisitSeconds = 300.0
    static let minimumRevisits = 10
    static let worstRevisitDifference = 5.0
    static let revisitStride = 3

    /// The saved sensor trace when there is one; otherwise the route of an
    /// Apple Watch workout covering the same time (`watchRoute`); otherwise
    /// the stored GPS track as Imported, unless its altitude is badly wrong
    /// (section 18.3, `gradeUncertainty`).
    static func track(_ session: HRVSession, _ metadata: WorkoutMetadata, watchRoute: Track?) -> Result<Track, VO2NotUsedReason> {
        if let trace = metadata.sensorTrace {
            return trace.barometer.isEmpty ? .failure(.noAltitude) : .success(native(trace))
        }
        if let watchRoute { return .success(watchRoute) }
        guard let polyline = metadata.gpsPolyline else { return .failure(.noAltitude) }
        let decoded = GPXExporter.decode(polyline: polyline, startDate: session.startDate)
        guard let times = GPXExporter.recordedFixTimes(metadata, count: decoded.count) else { return .failure(.noTimedTrack) }
        let timed = GPXExporter.timedAsRecorded(decoded, metadata: metadata)
        let located = zip(timed, times).map { fix, time in (fix: fix, seconds: time.timeIntervalSince(session.startDate)) }
            .filter { $0.fix.verticalAccuracy >= 0 }
        let uncertainty = gradeUncertainty(located, savedClimb: metadata.elevationGainMeters, movingSeconds: metadata.activeSeconds)
        return uncertainty.map { .success(stored(located, gradeUncertainty: $0)) } ?? .failure(.noAltitude)
    }

    /// The stored track as Imported, carrying its grade uncertainty.
    static func stored(_ located: [(fix: CLLocation, seconds: Double)], gradeUncertainty: Double) -> Track {
        let fixes = located.map { VO2Fix(time: $0.seconds, latitude: $0.fix.coordinate.latitude, longitude: $0.fix.coordinate.longitude, horizontalAccuracy: storedFixAccuracy, chipSpeed: nil, speedAccuracy: nil) }
        let altitudes = located.map { VO2AltitudeSample(time: $0.seconds, meters: $0.fix.altitude) }
        return Track(fixes: fixes, altitudes: altitudes, profile: .imported, gradeUncertainty: gradeUncertainty)
    }

    static func native(_ trace: WorkoutSensorTrace) -> Track {
        Track(
            fixes: trace.fixes.map {
                VO2Fix(time: $0.seconds, latitude: $0.latitude, longitude: $0.longitude, horizontalAccuracy: $0.horizontalAccuracy, chipSpeed: $0.speed, speedAccuracy: $0.speedAccuracy)
            },
            altitudes: trace.barometer.map { VO2AltitudeSample(time: $0.seconds, meters: $0.meters) },
            profile: .native
        )
    }

    /// Section 18.3: the grade uncertainty, in points, the stored altitude
    /// carries, or nil when it is badly wrong. Its climb, worked out with the
    /// app's own climb calculation, is set against the barometer's saved
    /// climb; the gap over the horizontal distance is the uncertainty, and
    /// the altitude is badly wrong when that gap changes the walking cost at
    /// the workout's average speed and climb by more than `worstCostShift`.
    /// With no usable saved climb the altitude is used, with no added
    /// uncertainty, only when it agrees with itself where the track comes
    /// back.
    static func gradeUncertainty(_ located: [(fix: CLLocation, seconds: Double)], savedClimb: Double?, movingSeconds: Double?) -> Double? {
        let climb = calculatedClimb(located)
        guard let saved = usableSavedClimb(savedClimb, calculated: climb) else { return agreesWithItself(located) ? 0 : nil }
        let distance = horizontalDistance(located)
        guard distance > 0, let seconds = [movingSeconds, timeSpan(located)].compactMap({ $0 }).first(where: { $0 > 0 }) else { return nil }
        let shift = costShift(speed: distance / seconds, savedGrade: 100 * saved / distance, calculatedGrade: 100 * climb / distance)
        return shift <= worstCostShift ? 100 * abs(climb - saved) / distance : nil
    }

    /// The saved climb, unless it is missing or a 0 the barometer did not
    /// record.
    static func usableSavedClimb(_ saved: Double?, calculated: Double) -> Double? {
        guard let saved, saved > 0 || calculated <= unrecordedClimbMeters else { return nil }
        return saved
    }

    /// The share by which the walking cost (section 5.1) at `speed` differs
    /// between the two grades.
    static func costShift(speed: Double, savedGrade: Double, calculatedGrade: Double) -> Double {
        let reference = VO2CostModel.walk(speed: speed, grade: savedGrade)
        return abs(VO2CostModel.walk(speed: speed, grade: calculatedGrade) - reference) / reference
    }

    static func calculatedClimb(_ located: [(fix: CLLocation, seconds: Double)]) -> Double {
        let samples = located.map { (timestamp: $0.fix.timestamp, altitudeMeters: $0.fix.altitude) }
        return BarometricAltitudeProcessor.process(samples: samples).gainMeters
    }

    static func horizontalDistance(_ located: [(fix: CLLocation, seconds: Double)]) -> Double {
        zip(located, located.dropFirst()).reduce(0) { total, pair in total + pair.1.fix.distance(from: pair.0.fix) }
    }

    static func timeSpan(_ located: [(fix: CLLocation, seconds: Double)]) -> Double? {
        guard let first = located.first, let last = located.last else { return nil }
        return last.seconds - first.seconds
    }

    /// Points within 15 m of each other and at least 5 minutes apart, at
    /// least 10 such pairs, with a median altitude difference of 5 m or less.
    static func agreesWithItself(_ located: [(fix: CLLocation, seconds: Double)]) -> Bool {
        let differences = revisitDifferences(located)
        return differences.count >= minimumRevisits && VO2Statistics.median(differences) <= worstRevisitDifference
    }

    /// Altitude differences between points within 15 m of each other and at
    /// least 5 minutes apart, as on an out-and-back or a loop. Points are
    /// bucketed into a grid of about 15 m, so only neighbouring cells are
    /// compared.
    static func revisitDifferences(_ located: [(fix: CLLocation, seconds: Double)]) -> [Double] {
        let sampled = stride(from: 0, to: located.count, by: revisitStride).map { located[$0] }
        let grid = Dictionary(grouping: sampled.indices) { cell(of: sampled[$0].fix) }
        var differences: [Double] = []
        for (index, point) in sampled.enumerated() {
            differences += neighbours(of: point.fix, in: grid).filter { $0 > index }.compactMap { revisit(point, sampled[$0]) }
        }
        return differences
    }

    struct Cell: Hashable {
        var row: Int
        var column: Int
    }

    /// About 15 m on a side: latitude degrees are ~111 km everywhere, and
    /// longitude degrees shrink with the cosine of latitude.
    static func cell(of fix: CLLocation) -> Cell {
        let metersPerDegree = 111_320.0
        let row = Int((fix.coordinate.latitude * metersPerDegree / revisitMeters).rounded(.down))
        let scale = max(cos(fix.coordinate.latitude * .pi / 180), 0.01)
        return Cell(row: row, column: Int((fix.coordinate.longitude * metersPerDegree * scale / revisitMeters).rounded(.down)))
    }

    static func neighbours(of fix: CLLocation, in grid: [Cell: [Int]]) -> [Int] {
        let center = cell(of: fix)
        return (-1 ... 1).flatMap { row in
            (-1 ... 1).flatMap { column in grid[Cell(row: center.row + row, column: center.column + column)] ?? [] }
        }
    }

    /// The altitude difference when the two points are a revisit.
    static func revisit(_ first: (fix: CLLocation, seconds: Double), _ second: (fix: CLLocation, seconds: Double)) -> Double? {
        guard abs(second.seconds - first.seconds) >= revisitSeconds, second.fix.distance(from: first.fix) <= revisitMeters else { return nil }
        return abs(second.fix.altitude - first.fix.altitude)
    }
}

import CoreLocation
import Foundation

/// The track and altitude of an archived foot workout (sections 4.1 and 18.3).
enum VO2ArchiveTrack {
    struct Track: Equatable, Sendable {
        var fixes: [VO2Fix]
        var altitudes: [VO2AltitudeSample]
        var profile: VO2RecordingProfile
        /// See `VO2WorkoutInput.altitudeGradeSD`.
        var altitudeGradeSD = 0.0
        /// The map heights a stored track took, so a change to them is
        /// noticed (section 18.3); nil when it kept its own altitude.
        var streetHeights: [Double?]?
    }

    /// Positions that pass the app's own filter carry no stored accuracy; they
    /// are treated as good to this many metres.
    static let storedFixAccuracy = 10.0
    static let climbAgreementMeters = 15.0
    static let revisitMeters = 15.0
    static let revisitSeconds = 300.0
    static let minimumRevisits = 10
    static let worstRevisitDifference = 5.0
    static let revisitStride = 3

    /// The saved sensor trace when there is one; otherwise the route of an
    /// Apple Watch workout covering the same time (`watchRoute`); otherwise
    /// the stored GPS track, Imported, with heights from the person's own
    /// barometer walks where they cover it (`streetHeights`), else with its
    /// own altitude unless that is badly wrong
    /// (`altitudeGradeSD(_:savedClimb:)`, section 18.3).
    static func track(_ session: HRVSession, _ metadata: WorkoutMetadata, watchRoute: Track?, streetHeights: VO2StreetHeights?) -> Result<Track, VO2NotUsedReason> {
        if let trace = metadata.sensorTrace {
            return trace.barometer.isEmpty ? .failure(.noAltitude) : .success(native(trace))
        }
        if let watchRoute { return .success(watchRoute) }
        guard let polyline = metadata.gpsPolyline else { return .failure(.noAltitude) }
        let decoded = GPXExporter.decode(polyline: polyline, startDate: session.startDate)
        let located = locatedFixes(decoded, session: session, metadata: metadata).filter { $0.fix.verticalAccuracy >= 0 }
        guard !located.isEmpty else { return .failure(.noTimedTrack) }
        let fixes = located.map { VO2Fix(time: $0.seconds, latitude: $0.fix.coordinate.latitude, longitude: $0.fix.coordinate.longitude, horizontalAccuracy: storedFixAccuracy, chipSpeed: nil, speedAccuracy: nil) }
        if let mapped = streetHeights?.heights(latitudes: fixes.map(\.latitude), longitudes: fixes.map(\.longitude)) {
            return .success(Track(fixes: fixes, altitudes: altitudes(fixes, mapped), profile: .imported, streetHeights: mapped))
        }
        guard let gradeSD = altitudeGradeSD(located, savedClimb: metadata.elevationGainMeters) else { return .failure(.noAltitude) }
        let altitudes = located.map { VO2AltitudeSample(time: $0.seconds, meters: $0.fix.altitude) }
        return .success(Track(fixes: fixes, altitudes: altitudes, profile: .imported, altitudeGradeSD: gradeSD))
    }

    /// A sample for each fix that has a map height.
    static func altitudes(_ fixes: [VO2Fix], _ heights: [Double?]) -> [VO2AltitudeSample] {
        zip(fixes, heights).compactMap { fix, meters in
            guard let meters else { return nil }
            return VO2AltitudeSample(time: fix.time, meters: meters)
        }
    }

    /// Each stored fix with the seconds after the start it was taken at: the
    /// stored times when the workout kept them, otherwise the second of the
    /// per-second samples it was placed at (`TrackSampleAlignment`, as the
    /// workout's charts and exports place it), on the wall clock. A fix that
    /// cannot be placed is left out.
    static func locatedFixes(_ decoded: [CLLocation], session: HRVSession, metadata: WorkoutMetadata) -> [(fix: CLLocation, seconds: Double)] {
        if let times = GPXExporter.recordedFixTimes(metadata, count: decoded.count) {
            let timed = GPXExporter.timedAsRecorded(decoded, metadata: metadata)
            return zip(timed, times).map { fix, time in (fix: fix, seconds: time.timeIntervalSince(session.startDate)) }
        }
        let offsets = TrackSampleAlignment.activeOffsets(of: decoded, session: session)
        return zip(decoded, offsets).compactMap { fix, offset in
            guard let offset else { return nil }
            let seconds = metadata.wallClockSeconds(forActiveOffset: offset)
            let placed = CLLocation(
                coordinate: fix.coordinate, altitude: fix.altitude, horizontalAccuracy: fix.horizontalAccuracy,
                verticalAccuracy: fix.verticalAccuracy, timestamp: session.startDate.addingTimeInterval(seconds)
            )
            return (fix: placed, seconds: seconds)
        }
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

    /// Section 18.3: the stored altitude's grade uncertainty, percent, or nil
    /// when it is badly wrong. Total climb from the stored altitude, with the
    /// app's own climb calculation, is set against the saved barometer climb.
    /// The gap, spread over the distance, is the uncertainty every step
    /// carries. The altitude is badly wrong when that gap changes the
    /// walk's cost at its average speed and climb (`VO2CostModel.walk`) by
    /// more than `VO2Display.floorWithoutLabTest`, the most any workout may
    /// claim without a lab test (section 13). A saved climb of 0 m under a
    /// calculated climb above `climbAgreementMeters` is a total the
    /// barometer did not record, not a reference. With no usable saved
    /// climb, the altitude stands only when the trace agrees with itself
    /// where the track comes back (`agreesWithItself`).
    static func altitudeGradeSD(_ located: [(fix: CLLocation, seconds: Double)], savedClimb: Double?) -> Double? {
        let samples = located.map { (timestamp: $0.fix.timestamp, altitudeMeters: $0.fix.altitude) }
        let climb = BarometricAltitudeProcessor.process(samples: samples).gainMeters
        let reference = savedClimb.flatMap { $0 == 0 && climb > climbAgreementMeters ? nil : $0 }
        let distance = horizontalDistance(located)
        let moving = (located.last?.seconds ?? 0) - (located.first?.seconds ?? 0)
        guard let reference, distance > 0, moving > 0 else { return agreesWithItself(located) ? 0 : nil }
        let gapGrade = 100 * abs(climb - reference) / distance
        let speed = distance / moving
        let grade = 100 * reference / distance
        let cost = VO2CostModel.walk(speed: speed, grade: grade)
        let shifted = VO2CostModel.walk(speed: speed, grade: grade + gapGrade)
        return abs(shifted - cost) <= VO2Display.floorWithoutLabTest * cost ? gapGrade : nil
    }

    /// The trace agreeing with itself where the track comes back: at least
    /// `minimumRevisits` pairs, median difference `worstRevisitDifference`
    /// or less.
    static func agreesWithItself(_ located: [(fix: CLLocation, seconds: Double)]) -> Bool {
        let differences = revisitDifferences(located)
        return differences.count >= minimumRevisits && VO2Statistics.median(differences) <= worstRevisitDifference
    }

    /// Ground covered between consecutive fixes, metres.
    static func horizontalDistance(_ located: [(fix: CLLocation, seconds: Double)]) -> Double {
        zip(located, located.dropFirst()).reduce(0) { $0 + $1.0.fix.distance(from: $1.1.fix) }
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

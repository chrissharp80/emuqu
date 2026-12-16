import CoreLocation
import Foundation

/// The track and altitude of an archived foot workout (sections 4.1 and 18.3).
enum VO2ArchiveTrack {
    struct Track: Equatable, Sendable {
        var fixes: [VO2Fix]
        var altitudes: [VO2AltitudeSample]
        var profile: VO2RecordingProfile
    }

    /// Positions that pass the app's own filter carry no stored accuracy; they
    /// are treated as good to this many metres.
    static let storedFixAccuracy = 10.0
    static let climbAgreementShare = 0.15
    static let climbAgreementMeters = 15.0
    static let revisitMeters = 15.0
    static let revisitSeconds = 300.0
    static let minimumRevisits = 10
    static let worstRevisitDifference = 5.0
    static let revisitStride = 3

    /// The saved sensor trace when there is one; otherwise the route of an
    /// Apple Watch workout covering the same time (`watchRoute`); otherwise
    /// the stored GPS track, accepted as Imported only when its altitude
    /// passes both checks of section 18.3.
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
        guard altitudePassesChecks(located, savedClimb: metadata.elevationGainMeters) else { return .failure(.noAltitude) }
        let fixes = located.map { VO2Fix(time: $0.seconds, latitude: $0.fix.coordinate.latitude, longitude: $0.fix.coordinate.longitude, horizontalAccuracy: storedFixAccuracy, chipSpeed: nil, speedAccuracy: nil) }
        let altitudes = located.map { VO2AltitudeSample(time: $0.seconds, meters: $0.fix.altitude) }
        return .success(Track(fixes: fixes, altitudes: altitudes, profile: .imported))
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

    /// Total climb from the stored altitude, with the app's own climb
    /// calculation, within 15 percent or 15 m of the saved barometer climb,
    /// and the trace agreeing with itself where the track comes back.
    static func altitudePassesChecks(_ located: [(fix: CLLocation, seconds: Double)], savedClimb: Double?) -> Bool {
        guard let savedClimb else { return false }
        let samples = located.map { (timestamp: $0.fix.timestamp, altitudeMeters: $0.fix.altitude) }
        let climb = BarometricAltitudeProcessor.process(samples: samples).gainMeters
        let tolerance = max(climbAgreementMeters, climbAgreementShare * savedClimb)
        guard abs(climb - savedClimb) <= tolerance else { return false }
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

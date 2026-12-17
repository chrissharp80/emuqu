import CoreLocation
@testable import Emuqu
import XCTest

/// Section 18.3: where an archived foot workout's track and altitude come
/// from. The saved sensor trace first; for a workout saved before it, the
/// route of an Apple Watch workout covering the same time; otherwise the
/// stored track, unless its altitude is badly wrong, with the gap to the
/// saved barometer climb carried as grade uncertainty.
final class VO2ArchiveTrackTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func session(trace: WorkoutSensorTrace?) -> HRVSession {
        var session = HRVSession(startDate: start, tags: [], sessionType: .workout)
        session.endDate = start.addingTimeInterval(1800)
        var metadata = WorkoutMetadata(sport: .hike)
        metadata.sensorTrace = trace
        session.workoutMetadata = metadata
        return session
    }

    private var watchRoute: VO2ArchiveTrack.Track {
        VO2ArchiveTrack.Track(
            fixes: [VO2Fix(time: 0, latitude: 47, longitude: 8, horizontalAccuracy: 5, chipSpeed: 1.2, speedAccuracy: 0.3)],
            altitudes: [VO2AltitudeSample(time: 0, meters: 400)], profile: .imported
        )
    }

    private var trace: WorkoutSensorTrace {
        WorkoutSensorTrace(
            barometer: [.init(seconds: 0, meters: 0)],
            fixes: [.init(seconds: 0, latitude: 46, longitude: 7, horizontalAccuracy: 4, speed: 1.1, speedAccuracy: 0.2)]
        )
    }

    func testAWorkoutWithoutATraceUsesTheWatchRoute() throws {
        let saved = session(trace: nil)
        let track = try VO2ArchiveTrack.track(saved, XCTUnwrap(saved.workoutMetadata), watchRoute: watchRoute, streetHeights: nil).get()
        XCTAssertEqual(track, watchRoute)
    }

    func testTheSavedTraceComesBeforeAWatchRoute() throws {
        let saved = session(trace: trace)
        let track = try VO2ArchiveTrack.track(saved, XCTUnwrap(saved.workoutMetadata), watchRoute: watchRoute, streetHeights: nil).get()
        XCTAssertEqual(track.profile, .native)
        XCTAssertEqual(track.fixes.first?.latitude, 46)
    }

    func testWithoutATraceARouteOrAStoredTrackItIsNotUsed() throws {
        let saved = session(trace: nil)
        XCTAssertEqual(VO2ArchiveTrack.track(saved, try XCTUnwrap(saved.workoutMetadata), watchRoute: nil, streetHeights: nil), .failure(.noAltitude))
    }

    /// A straight walk north at 1.5 m/s, one fix every 5 s, climbing evenly
    /// by `climb` metres.
    private func straightWalk(climb: Double, fixes: Int = 800) -> [(fix: CLLocation, seconds: Double)] {
        (0 ..< fixes).map { index in
            let seconds = Double(index) * 5
            let north = seconds * 1.5
            let location = CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: 47 + north / 111_320, longitude: 8), altitude: climb * Double(index) / Double(fixes - 1),
                horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: start.addingTimeInterval(seconds)
            )
            return (location, seconds)
        }
    }

    func testAClimbThatMatchesTheBarometerCarriesNoExtraUncertainty() throws {
        let walk = straightWalk(climb: 60)
        let climb = BarometricAltitudeProcessor.process(samples: walk.map { (timestamp: $0.fix.timestamp, altitudeMeters: $0.fix.altitude) }).gainMeters
        let sd = try XCTUnwrap(VO2ArchiveTrack.altitudeGradeSD(walk, savedClimb: climb))
        XCTAssertEqual(sd, 0, accuracy: 1e-9)
    }

    /// A gap of 15 m on a 6 km walk changes its cost by far less than the
    /// floor, so the walk is used, with the gap over the distance as grade
    /// uncertainty.
    func testASmallClimbGapIsUsedWithItsGradeUncertainty() throws {
        let walk = straightWalk(climb: 60)
        let climb = BarometricAltitudeProcessor.process(samples: walk.map { (timestamp: $0.fix.timestamp, altitudeMeters: $0.fix.altitude) }).gainMeters
        let sd = try XCTUnwrap(VO2ArchiveTrack.altitudeGradeSD(walk, savedClimb: climb - 15))
        let distance = VO2ArchiveTrack.horizontalDistance(walk)
        XCTAssertEqual(sd, 100 * 15 / distance, accuracy: 1e-6)
    }

    func testAClimbGapThatChangesTheCostBeyondTheFloorIsNotUsed() {
        let walk = straightWalk(climb: 300)
        XCTAssertNil(VO2ArchiveTrack.altitudeGradeSD(walk, savedClimb: 0.5))
    }

    /// A saved climb of 0 m under a climbing track is a total the barometer
    /// did not record; with no place the track comes back, nothing vouches
    /// for the altitude.
    func testAZeroSavedClimbUnderAClimbIsNotAReference() {
        XCTAssertNil(VO2ArchiveTrack.altitudeGradeSD(straightWalk(climb: 60), savedClimb: 0))
        XCTAssertNil(VO2ArchiveTrack.altitudeGradeSD(straightWalk(climb: 60), savedClimb: nil))
    }
}

import CoreLocation
@testable import Emuqu
import XCTest

/// Section 18.3: where an archived foot workout's track and altitude come
/// from. The saved sensor trace first; for a workout saved before it, the
/// route of an Apple Watch workout covering the same time; otherwise the
/// stored track, only when its altitude passes the checks.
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
        let track = try VO2ArchiveTrack.track(saved, XCTUnwrap(saved.workoutMetadata), watchRoute: watchRoute).get()
        XCTAssertEqual(track, watchRoute)
    }

    func testTheSavedTraceComesBeforeAWatchRoute() throws {
        let saved = session(trace: trace)
        let track = try VO2ArchiveTrack.track(saved, XCTUnwrap(saved.workoutMetadata), watchRoute: watchRoute).get()
        XCTAssertEqual(track.profile, .native)
        XCTAssertEqual(track.fixes.first?.latitude, 46)
    }

    func testWithoutATraceARouteOrAStoredTrackItIsNotUsed() throws {
        let saved = session(trace: nil)
        XCTAssertEqual(VO2ArchiveTrack.track(saved, try XCTUnwrap(saved.workoutMetadata), watchRoute: nil), .failure(.noAltitude))
    }

    // MARK: Stored track altitude (section 18.3)

    /// A one-way walk north, one fix every 10 s at 1.5 m/s, climbing
    /// steadily by `climb` metres: it never comes back over its own ground.
    private func oneWayWalk(climb: Double, fixes: Int = 240) -> [(fix: CLLocation, seconds: Double)] {
        let metersPerDegree = 111_320.0
        return (0 ..< fixes).map { index in
            let seconds = Double(index) * 10
            let coordinate = CLLocationCoordinate2D(latitude: 47 + seconds * 1.5 / metersPerDegree, longitude: 8)
            let altitude = 400 + climb * Double(index) / Double(fixes - 1)
            let fix = CLLocation(
                coordinate: coordinate, altitude: altitude, horizontalAccuracy: 5, verticalAccuracy: 3,
                timestamp: start.addingTimeInterval(seconds)
            )
            return (fix: fix, seconds: seconds)
        }
    }

    func testTheDesignsExampleWalkMovesItsCostByLessThanTheLimit() {
        let speed = 6_700.0 / (66 * 60)
        let shift = VO2ArchiveTrack.costShift(speed: speed, savedGrade: 0, calculatedGrade: 100 * 15 / 6_700)
        XCTAssertLessThan(shift, VO2ArchiveTrack.worstCostShift, "a 6.7 km walk in 66 minutes with a 15 m gap is used")
        XCTAssertEqual(shift, 0.021, accuracy: 0.002)
    }

    func testAOneWayWalkWhoseClimbMatchesTheBarometerIsUsed() throws {
        let walk = oneWayWalk(climb: 60)
        let climb = VO2ArchiveTrack.calculatedClimb(walk)
        let distance = VO2ArchiveTrack.horizontalDistance(walk)
        XCTAssertFalse(VO2ArchiveTrack.agreesWithItself(walk), "a one-way route never comes back over its own ground")
        let uncertainty = try XCTUnwrap(VO2ArchiveTrack.gradeUncertainty(walk, savedClimb: climb + 10, movingSeconds: nil))
        XCTAssertEqual(uncertainty, 100 * 10 / distance, accuracy: 1e-9, "the gap over the distance, in grade points")
    }

    func testAClimbGapThatMovesTheCostTooFarIsNotUsed() {
        let walk = oneWayWalk(climb: 60)
        let climb = VO2ArchiveTrack.calculatedClimb(walk)
        XCTAssertNil(VO2ArchiveTrack.gradeUncertainty(walk, savedClimb: climb + 300, movingSeconds: nil))
    }

    func testWithNoUsableSavedClimbOnlyATrackThatAgreesWithItselfIsUsed() {
        let walk = oneWayWalk(climb: 60)
        XCTAssertNil(VO2ArchiveTrack.gradeUncertainty(walk, savedClimb: nil, movingSeconds: nil))
        XCTAssertNil(VO2ArchiveTrack.gradeUncertainty(walk, savedClimb: 0, movingSeconds: nil), "0 m saved under a 60 m climb was not recorded")
        let outAndBack = walk + walk.reversed().map { point in (fix: point.fix, seconds: 4_800 - point.seconds) }
        XCTAssertEqual(VO2ArchiveTrack.gradeUncertainty(outAndBack, savedClimb: nil, movingSeconds: nil), 0)
    }

    func testASavedClimbOfZeroCountsOnlyUnderASmallCalculatedClimb() {
        XCTAssertEqual(VO2ArchiveTrack.usableSavedClimb(0, calculated: 10), 0)
        XCTAssertNil(VO2ArchiveTrack.usableSavedClimb(0, calculated: 20))
        XCTAssertNil(VO2ArchiveTrack.usableSavedClimb(nil, calculated: 5))
        XCTAssertEqual(VO2ArchiveTrack.usableSavedClimb(40, calculated: 90), 40)
    }

    func testAWorkoutStoredUnderEarlierRulesIsReadAgainButKnownAsTheSameWorkout() {
        let watch = UUID()
        let keys = VO2ArchiveKeys(fileHash: "abc", watch: watch, now: start)
        XCTAssertNotEqual(keys.loaded, "abc|" + watch.uuidString, "a fingerprint from earlier rules does not match")
        XCTAssertTrue(keys.isSameWorkout("abc|" + watch.uuidString))
        XCTAssertTrue(keys.isSameWorkout("abc|" + watch.uuidString + "|19700"))
        XCTAssertFalse(keys.isSameWorkout("abc|"), "another Watch workout is another reading")
        XCTAssertTrue(VO2ArchiveKeys(fileHash: "abc", watch: nil, now: start).isSameWorkout("abc|"))
    }
}

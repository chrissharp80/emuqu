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
}

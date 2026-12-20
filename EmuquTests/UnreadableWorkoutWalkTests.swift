@testable import Emuqu
import Foundation
import XCTest

/// The GPX export's route walk and the route comparison's prior-run walk count
/// workouts they cannot read instead of skipping them silently.
@MainActor
final class UnreadableWorkoutWalkTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("UnreadableWorkoutWalkTests-\(UUID().uuidString)", isDirectory: true)

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private func workout(hoursAgo: Double, route: String?, polyline: Data?) -> HRVSession {
        var session = HRVSession(startDate: Date().addingTimeInterval(-hoursAgo * 3_600), tags: [], sessionType: .workout)
        var metadata = WorkoutMetadata(sport: .run)
        metadata.recognizedRouteName = route
        metadata.gpsPolyline = polyline
        session.workoutMetadata = metadata
        session.state = .complete
        return session
    }

    /// Archives `session`, then replaces its file with bytes that do not decode.
    private func archiveUnreadable(_ session: HRVSession, in archive: SessionArchive) throws {
        let entry = try archive.archive(session)
        try Data("not a session".utf8).write(to: directory.appendingPathComponent(entry.filePath))
    }

    func testAnUnreadableNewerWorkoutIsCountedAndTheOlderRouteFound() throws {
        let archive = SessionArchive(directory: directory)
        let older = workout(hoursAgo: 48, route: nil, polyline: Data([1, 2, 3]))
        _ = try archive.archive(older)
        try archiveUnreadable(workout(hoursAgo: 2, route: nil, polyline: Data([4, 5, 6])), in: archive)

        let entries = archive.store.entries.sorted { $0.date > $1.date }
        guard case .found(let session, _, let unreadableNewer) = FitnessTabView.firstEntryWithPolyline(entries, archive: archive) else {
            return XCTFail("the older routed workout is found")
        }
        XCTAssertEqual(session.id, older.id)
        XCTAssertEqual(unreadableNewer, 1)
    }

    func testNoReadableRouteReportsTheUnreadableCount() throws {
        let archive = SessionArchive(directory: directory)
        _ = try archive.archive(workout(hoursAgo: 48, route: nil, polyline: nil))
        try archiveUnreadable(workout(hoursAgo: 2, route: nil, polyline: nil), in: archive)

        guard case .none(let unreadable) = FitnessTabView.firstEntryWithPolyline(archive.store.entries, archive: archive) else {
            return XCTFail("no routed workout")
        }
        XCTAssertEqual(unreadable, 1)
    }

    func testPriorRunsCountAnUnreadableWorkout() throws {
        let archive = SessionArchive(directory: directory)
        let today = workout(hoursAgo: 1, route: "River Loop", polyline: nil)
        let prior = workout(hoursAgo: 48, route: "River Loop", polyline: nil)
        _ = try archive.archive(prior)
        try archiveUnreadable(workout(hoursAgo: 24, route: "River Loop", polyline: nil), in: archive)

        let result = FitnessSummaryCards.priorRuns(ofRoute: "River Loop", excluding: today.id, archive: archive)
        XCTAssertEqual(result.runs.map(\.id), [prior.id])
        XCTAssertEqual(result.unreadableWorkouts, 1)
    }
}

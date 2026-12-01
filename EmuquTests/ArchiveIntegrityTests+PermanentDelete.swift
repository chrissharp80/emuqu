import CoreLocation
@testable import Emuqu
import XCTest

// MARK: - Every store a session deleted forever leaves

extension ArchiveIntegrityTests {
    /// The files in `directory` whose names start with `id`.
    private func files(of id: UUID, in directory: URL) throws -> [String] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix(id.uuidString) }
    }

    /// A workout deleted forever takes the GPS track and sample streams a
    /// crash left in its track backup with it.
    @MainActor
    func testDeletingAWorkoutForeverRemovesItsTrackBackup() throws {
        let (service, _) = trashService()
        let workout = createTestSession()
        _ = try archive.archive(workout)
        try archive.delete(workout.id)
        let fix = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 51, longitude: -1),
            altitude: 10, horizontalAccuracy: 5, verticalAccuracy: 5, course: 0, speed: 3, timestamp: workout.startDate
        )
        service.workoutTrackBackup.appendIncremental(
            sessionId: workout.id, sport: .run, startDate: workout.startDate,
            track: [WorkoutTrackBackup.PersistedFix(fix)], samples: [], healthKitHROffsets: [], barometricSamples: []
        )
        let tracks = archiveDirectory.appendingPathComponent("WorkoutBackup", isDirectory: true)
        XCTAssertNotNil(service.workoutTrackBackup.retrieve(workout.id))
        XCTAssertFalse(try files(of: workout.id, in: tracks).isEmpty)

        XCTAssertTrue(service.permanentlyDelete(workout.id))

        XCTAssertNil(service.workoutTrackBackup.retrieve(workout.id))
        XCTAssertEqual(try files(of: workout.id, in: tracks), [], "the track backup outlived the workout")
    }

    /// A night deleted forever takes its duplicates in quarantine with it,
    /// and those of a copy retired into it; another session's stay.
    @MainActor
    func testDeletingANightForeverRemovesItsQuarantinedDuplicates() throws {
        let (service, _) = trashService()
        let night = createTestSession()
        _ = try archive.archive(night)
        let retired = UUID()
        archive.archiveLock.withLock { archive.state.recordFold(of: retired, into: night.id) }
        let unrelated = UUID()
        let quarantine = archive.store.quarantineDirectory
        try FileManager.default.createDirectory(at: quarantine, withIntermediateDirectories: true)
        for name in ["\(night.id.uuidString).json", "\(retired.uuidString).1700000000000.json", "\(unrelated.uuidString).json"] {
            try Data("{}".utf8).write(to: quarantine.appendingPathComponent(name))
        }
        try archive.delete(night.id)

        XCTAssertTrue(service.permanentlyDelete(night.id))

        XCTAssertEqual(try files(of: night.id, in: quarantine), [], "a quarantined copy outlived the night")
        XCTAssertEqual(try files(of: retired, in: quarantine), [], "a retired copy's duplicate outlived the night")
        XCTAssertEqual(try files(of: unrelated, in: quarantine).count, 1)
    }
}

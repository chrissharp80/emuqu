@testable import Emuqu
import XCTest

/// "The coach stops recognising it on your workouts": deleting a saved
/// route the live workout is following unbinds it at once, and a route the
/// workout was not following is left alone.
@MainActor
final class SavedRouteDeletionTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("SavedRouteDeletionTests-\(UUID().uuidString)", isDirectory: true)

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    /// A recorder whose collector and crash backups keep their files in
    /// `directory`, never the app's.
    private func recorderFollowing(savedRoute id: UUID) -> WorkoutRecorder {
        let collector = RRCollector(
            polarManager: SnapshotFixtures.polarManager(), healthKit: HealthKitManager.forTests(),
            archive: SessionArchive(directory: directory),
            rawBackup: TestCollectorStores.rawBackup(in: directory),
            baselineTracker: TestCollectorStores.baselineTracker(in: directory),
            settingsManager: AppDependencies.current.app.settingsManager,
            services: CollectorServices(.current)
        )
        let recorder = WorkoutRecorder(
            core: collector.recordingCore, conversation: VoiceConversationController.shared,
            services: TestCollectorStores.workoutServices(in: directory)
        )
        recorder.route.planned = Route.fromGPX(name: "Daily loop", track: [])
        recorder.route.savedRouteId = id
        recorder.route.wasAutoDetected = true
        return recorder
    }

    func testDeletingTheFollowedRouteUnbindsIt() {
        let id = UUID()
        let recorder = recorderFollowing(savedRoute: id)

        recorder.forgetDeletedSavedRoute(id)

        XCTAssertNil(recorder.route.planned, "the coach would keep naming a deleted route")
        XCTAssertNil(recorder.route.savedRouteId)
        XCTAssertFalse(recorder.route.wasAutoDetected)
    }

    func testDeletingAnotherRouteLeavesTheFollowedOne() {
        let recorder = recorderFollowing(savedRoute: UUID())

        recorder.forgetDeletedSavedRoute(UUID())

        XCTAssertNotNil(recorder.route.planned)
    }
}

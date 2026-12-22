@testable import Emuqu
import Foundation
import XCTest

/// End saves a workout without its active energy; the energy is written to
/// the saved copy afterwards, once the weight for its date is known, with
/// whether that weight rests on Apple Health.
@MainActor
final class WorkoutEnergyWriteBackTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("WorkoutEnergyWriteBackTests-\(UUID().uuidString)", isDirectory: true)
    private lazy var archive = SessionArchive(directory: directory)
    private let start = Date(timeIntervalSince1970: 1_760_000_000)

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    /// A ten-minute walk with 50 m of climb, saved as End saves it: no energy.
    private func savedWalk() throws -> HRVSession {
        var session = HRVSession(startDate: start, sessionType: .workout)
        session.endDate = start.addingTimeInterval(600)
        session.workoutMetadata = WorkoutMetadata(
            sport: .walk, elevationGainMeters: 50,
            samples: (1 ... 600).map { WorkoutSample(offsetSec: $0, heartRate: 110, mets: 4) }
        )
        _ = try archive.archive(session)
        return session
    }

    private func job(_ session: HRVSession, settingsWeights: [VO2SettingsWeight] = []) -> WorkoutEnergyWriteBack.Job {
        WorkoutEnergyWriteBack.Job(sessionId: session.id, startDate: start, settingsWeights: settingsWeights)
    }

    private func storedEnergy(_ id: UUID) -> Double? {
        archive.retrieveOrLog(id)?.workoutMetadata?.activeKilocalories
    }

    private func storedWeightMark(_ id: UUID) -> Bool? {
        archive.retrieveOrLog(id)?.workoutMetadata?.bodyWeightFromAppleHealth
    }

    /// The saved workout exists without its energy while the Apple Health
    /// read is still out, and gets it when the read answers.
    func testTheSaveDoesNotWaitAndTheWriteBackStoresTheEnergy() async throws {
        let walk = try savedWalk()
        let (answers, answer) = AsyncStream<[VO2DatedValue]?>.makeStream()
        let writeBack = Task {
            await WorkoutEnergyWriteBack.run(job(walk), readAppleHealth: {
                var next = answers.makeAsyncIterator()
                return await next.next() ?? nil
            }, archive: self.archive)
        }
        await Task.yield()
        XCTAssertNotNil(archive.retrieveOrLog(walk.id), "End saved the workout")
        XCTAssertNil(storedEnergy(walk.id), "saved without waiting on the weight")
        answer.yield([VO2DatedValue(date: start.addingTimeInterval(-86_400), value: 82)])
        answer.finish()
        let wrote = await writeBack.value
        XCTAssertTrue(wrote)
        let expected = try XCTUnwrap(WorkoutEnergy.savedKilocalories(of: try XCTUnwrap(walk.workoutMetadata), bodyWeightKg: 82))
        XCTAssertEqual(try XCTUnwrap(storedEnergy(walk.id)), expected, accuracy: 1e-9)
        XCTAssertEqual(storedWeightMark(walk.id), true, "the energy rests on Apple Health's body mass")
    }

    func testAnUnansweredReadWritesNothing() async throws {
        let walk = try savedWalk()
        let wrote = await WorkoutEnergyWriteBack.run(job(walk), readAppleHealth: { nil }, archive: archive)
        XCTAssertFalse(wrote)
        XCTAssertNil(storedEnergy(walk.id))
    }

    /// A Settings weight is used without reading Apple Health.
    func testASettingsWeightWritesWithoutReadingAppleHealth() async throws {
        let walk = try savedWalk()
        let settings = [VO2SettingsWeight(date: .distantPast, value: 70, filledFromAppleHealth: false)]
        let wrote = await WorkoutEnergyWriteBack.run(job(walk, settingsWeights: settings), readAppleHealth: {
            XCTFail("Apple Health read with a Settings weight")
            return nil
        }, archive: archive)
        XCTAssertTrue(wrote)
        let expected = try XCTUnwrap(WorkoutEnergy.savedKilocalories(of: try XCTUnwrap(walk.workoutMetadata), bodyWeightKg: 70))
        XCTAssertEqual(try XCTUnwrap(storedEnergy(walk.id)), expected, accuracy: 1e-9)
        XCTAssertEqual(storedWeightMark(walk.id), false, "a typed weight rests on no Apple Health value")
    }

    /// A Settings weight Apple Health filled in is marked so, from the job
    /// taken at Stop to the energy saved at it.
    func testASettingsWeightAppleHealthFilledMarksTheEnergy() async throws {
        let walk = try savedWalk()
        var settings = UserSettings()
        settings.bodyWeightKg = 88
        settings.profileFieldsFromHealth = [.bodyWeight]
        let job = WorkoutEnergyWriteBack.job(for: walk, settings: settings)
        XCTAssertEqual(job.settingsWeights.map(\.filledFromAppleHealth), [true])
        let wrote = await WorkoutEnergyWriteBack.run(job, readAppleHealth: {
            XCTFail("Apple Health read with a Settings weight")
            return nil
        }, archive: archive)
        XCTAssertTrue(wrote)
        XCTAssertEqual(storedWeightMark(walk.id), true)
    }

    /// A workout that already has its energy keeps it.
    func testSavedEnergyIsNeverRewritten() async throws {
        let walk = try savedWalk()
        XCTAssertTrue(WorkoutEnergyWriteBack.write(.init(kg: 70, restsOnAppleHealth: false), sessionId: walk.id, archive: archive))
        let first = storedEnergy(walk.id)
        XCTAssertFalse(WorkoutEnergyWriteBack.write(.init(kg: 95, restsOnAppleHealth: true), sessionId: walk.id, archive: archive))
        XCTAssertEqual(storedEnergy(walk.id), first)
        XCTAssertEqual(storedWeightMark(walk.id), false)
    }
}

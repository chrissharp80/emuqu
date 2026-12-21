@testable import Emuqu
import XCTest

/// A copy without beats is never written over a stored copy that has them:
/// that write is refused and the fuller copy, with the caller's change, is
/// saved instead.
@MainActor
final class ArchiveBeatWriteTests: XCTestCase {
    private lazy var directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ArchiveBeatWriteTests-\(UUID().uuidString)", isDirectory: true)
    private lazy var archive = SessionArchive(directory: directory)

    override func tearDown() async throws {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            // swallow-ok: a test that archived nothing leaves no directory to remove.
        }
        try await super.tearDown()
    }

    private func archivedNight(beats: Int) throws -> HRVSession {
        let id = UUID()
        let start = Date().addingTimeInterval(-86400)
        let points = (0 ..< beats).map { RRPoint(t_ms: Int64($0) * 1000, rr_ms: 1000) }
        let session = HRVSession(
            id: id, startDate: start, endDate: start.addingTimeInterval(3600), state: .complete,
            sessionType: .overnight, rrSeries: beats == 0 ? nil : RRSeries(points: points, sessionId: id, startDate: start),
            analysisResult: nil, artifactFlags: nil
        )
        _ = try archive.archive(session, skipSameNightMerge: true)
        return session
    }

    func testABeatlessCopyKeepsTheStoredBeatsAndTheChange() throws {
        let night = try archivedNight(beats: 120)
        var lightweight = try XCTUnwrap(try archive.retrieveLightweight(night.id))
        XCTAssertNil(lightweight.rrSeries)
        lightweight.perceivedReadiness = 0.6

        _ = try archive.archive(lightweight, skipSameNightMerge: true)

        let stored = try XCTUnwrap(try archive.retrieve(night.id))
        XCTAssertEqual(stored.rrSeries?.points.count, 120)
        XCTAssertEqual(stored.perceivedReadiness, 0.6)
    }

    func testTheRefusedWriteIsLogged() async throws {
        let night = try archivedNight(beats: 120)
        var lightweight = try XCTUnwrap(try archive.retrieveLightweight(night.id))
        lightweight.perceivedReadiness = 0.4

        _ = try archive.archive(lightweight, skipSameNightMerge: true)

        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        let logged = AppDependencies.current.app.debugLogger.entries.contains {
            $0.level == .warning && $0.message.contains("refused a write of \(night.id.uuidString.prefix(8))")
        }
        XCTAssertTrue(logged)
    }

    func testANightWithNoBeatsIsWrittenAsItIs() throws {
        let night = try archivedNight(beats: 0)
        var edited = night
        edited.perceivedReadiness = 0.3

        _ = try archive.archive(edited, skipSameNightMerge: true)

        let stored = try XCTUnwrap(try archive.retrieve(night.id))
        XCTAssertNil(stored.rrSeries)
        XCTAssertEqual(stored.perceivedReadiness, 0.3)
    }
}

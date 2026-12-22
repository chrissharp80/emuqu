@testable import Emuqu
import XCTest

/// A previous crash report that is there but cannot be read, or is not
/// clean UTF-8, is not "no report": a termination report must not be
/// written over it.
final class CrashLogPreviousReportTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CrashLogPreviousReportTests_\(UUID().uuidString)")
    private lazy var manager = CrashLogManager(systemDiagnostics: .shared, storageDirectory: directory)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private var previousCrashURL: URL { directory.appendingPathComponent("previous_crash.txt") }

    func testNoPreviousReportReadsAsNone() throws {
        XCTAssertNil(try manager.readPreviousCrashLog())
    }

    func testAPreviousReportCutMidCharacterIsKeptAheadOfTheTerminationReport() throws {
        try Data([0x41, 0xFF, 0x42]).write(to: previousCrashURL)
        manager.recordTermination(sessionId: UUID(), sessionStart: .distantFuture, sessionType: "overnight")
        let content = try XCTUnwrap(manager.readPreviousCrashLog())
        XCTAssertTrue(content.hasPrefix("A\u{FFFD}B"), "the earlier report was written over")
        XCTAssertTrue(content.contains("EMUQU TERMINATION REPORT"))
    }

    func testAReportThatCannotBeReadIsNotTreatedAsNone() throws {
        try FileManager.default.createDirectory(at: previousCrashURL, withIntermediateDirectories: true)
        XCTAssertThrowsError(try manager.readPreviousCrashLog())
        manager.recordTermination(sessionId: UUID(), sessionStart: .distantPast, sessionType: "overnight")
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: previousCrashURL.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
        let waiting = try String(contentsOf: directory.appendingPathComponent("termination_log.txt"), encoding: .utf8)
        XCTAssertTrue(waiting.contains("EMUQU TERMINATION REPORT"), "the termination report was lost")
    }

    func testAnUnreadableBackupIndexThrowsRatherThanReadingAsNoEntry() throws {
        try Data("not json".utf8).write(to: directory.appendingPathComponent("backup_index.json"))
        XCTAssertThrowsError(try RawRRBackup.storedIndexEntry(for: UUID(), in: directory))
    }

    func testAMissingBackupIndexReadsAsNoEntry() throws {
        XCTAssertNil(try RawRRBackup.storedIndexEntry(for: UUID(), in: directory))
    }
}

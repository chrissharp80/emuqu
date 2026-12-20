@testable import Emuqu
import XCTest

/// The log export's read of the log file. A file that exists but cannot be
/// read must fail loudly, so the export falls back to the in-memory buffer
/// and says so, rather than exporting an empty log under a normal header.
final class DebugLogExportTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("DebugLogExportTests-\(UUID().uuidString)", isDirectory: true)

    override func setUpWithError() throws {
        try super.setUpWithError()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    /// No file yet (nothing flushed since Persistent Logging was turned on)
    /// is an empty log, not a failure.
    func testAMissingLogFileReadsAsEmpty() throws {
        let missing = directory.appendingPathComponent("debug_log.txt")
        XCTAssertEqual(try DebugLogger.readLogFile(at: missing), "")
    }

    func testAReadableLogFileReadsAsItsText() throws {
        let file = directory.appendingPathComponent("debug_log.txt")
        try Data("line one\nline two\n".utf8).write(to: file)
        XCTAssertEqual(try DebugLogger.readLogFile(at: file), "line one\nline two\n")
    }

    /// A file that is there but is not UTF-8 text throws, so the export can
    /// tell a failed read from an empty log.
    func testAnUnreadableLogFileThrows() throws {
        let file = directory.appendingPathComponent("debug_log.txt")
        try Data([0x6C, 0x6F, 0x67, 0xFF, 0xFE, 0x0A]).write(to: file)
        XCTAssertThrowsError(try DebugLogger.readLogFile(at: file))
    }

    /// The fallback export names the failure in its header's source line.
    func testTheFallbackSourceSaysTheFileCouldNotBeRead() {
        struct ReadFailure: LocalizedError { var errorDescription: String? { "planted read failure" } }
        let source = DebugLogger.unreadableFileSource(ReadFailure())
        XCTAssertTrue(source.contains("the log file could not be read"), source)
        XCTAssertTrue(source.contains("planted read failure"), source)
    }

    // MARK: - Size bound while running

    private func fileSize(_ url: URL) throws -> Int {
        try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
    }

    /// Every flush keeps the file at or under the bound, not only the launch
    /// trim: a long session of logging never grows it past the size the
    /// export promises. The newest lines are the ones kept, whole.
    func testWritesKeepTheFileUnderItsBoundAndKeepTheNewestLines() throws {
        let url = directory.appendingPathComponent("debug_log.txt")
        let file = BoundedLogFile(url: url, bound: 1_000, trimTarget: 500)
        for number in 0..<300 {
            file.write(Data("line \(number) of the running log\n".utf8))
            XCTAssertLessThanOrEqual(try fileSize(url), 1_000, "after line \(number)")
        }
        let text = try XCTUnwrap(String(data: Data(contentsOf: url), encoding: .utf8))
        XCTAssertTrue(text.hasSuffix("line 299 of the running log\n"))
        XCTAssertTrue(text.hasPrefix("line "), "the kept text starts on a whole line")
    }

    /// A file already over the bound when this run starts writing (another
    /// process, an older build) is trimmed by the first write, by bytes.
    func testTheFirstWriteTrimsAFileAlreadyOverTheBound() throws {
        let url = directory.appendingPathComponent("debug_log.txt")
        let oversized = (0..<400).map { "old line \($0)\n" }.joined()
        try Data(oversized.utf8).write(to: url)
        let file = BoundedLogFile(url: url, bound: 1_000, trimTarget: 500)
        file.write(Data("new line\n".utf8))
        XCTAssertLessThanOrEqual(try fileSize(url), 500)
        let text = try XCTUnwrap(String(data: Data(contentsOf: url), encoding: .utf8))
        XCTAssertTrue(text.hasSuffix("old line 399\nnew line\n"))
    }
}

/// A logger built from fixed lines shows those lines and catalogs the ones
/// the app would, and leaves the process's log alone.
@MainActor
final class InMemoryDebugLoggerTests: XCTestCase {
    func testItHoldsTheLinesItIsGivenAndCatalogsTheProblems() {
        let at = Date(timeIntervalSince1970: 1_622_534_400)
        let entries: [DebugLogger.LogEntry] = [
            .init(timestamp: at, message: "[Archive] Loaded", category: "SessionArchive", level: .info),
            .init(timestamp: at, message: "[Sync] Upload failed", category: "CloudKit", level: .error),
            .init(timestamp: at, message: "⚠️ low battery", category: "Polar", level: .info)
        ]
        let logger = DebugLogger(inMemory: entries)
        XCTAssertEqual(logger.entries.map(\.message), entries.map(\.message))
        XCTAssertEqual(logger.errorCatalog.map(\.message), ["[Sync] Upload failed"])
        XCTAssertFalse(logger.persistentLoggingEnabled, "a fixture logger must never write a log file")
        XCTAssertFalse(logger === DebugLogger.shared)
    }

    /// The level alone decides what Recent Problems lists: an `.info` line
    /// with a marker in its text is not a problem, a `.warning` line without
    /// one is.
    func testTheCatalogReadsTheLevelNotTheText() {
        let at = Date(timeIntervalSince1970: 1_622_534_400)
        let entries: [DebugLogger.LogEntry] = [
            .init(timestamp: at, message: "[Import] ERROR column not found, using default", category: "Import", level: .info),
            .init(timestamp: at, message: "[Polar] ❌ scan retried", category: "Polar", level: .info),
            .init(timestamp: at, message: "[Sync] quota reached", category: "CloudKit", level: .warning)
        ]
        XCTAssertEqual(DebugLogger(inMemory: entries).errorCatalog.map(\.message), ["[Sync] quota reached"])
    }

    /// A Mac copies files from a cabled iPhone's app-group container only
    /// from under its `Library/`, so the log is kept there to be pulled
    /// without an export.
    func testTheLogIsKeptWhereACabledMacCanCopyIt() {
        let container = AppConfig.sharedContainerURL().standardizedFileURL.path
        let log = DebugLogger.logFileLocation.standardizedFileURL.path
        XCTAssertTrue(log.hasPrefix(container + "/Library/"), "the log is at \(log)")
    }
}

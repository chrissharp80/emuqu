@testable import Emuqu
import XCTest

/// A single picked file through the import screen's view model: the read and
/// the parser its shape calls for, the analysis, and the save on Done. Run
/// over a temporary directory and fake services, never the app's archive,
/// Apple Health or pipeline.
@MainActor
final class ImportViewModelPipelineTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ImportViewModelPipelineTests-\(UUID().uuidString)", isDirectory: true)
    private let recorded = Date(timeIntervalSince1970: 1_800_000_000)

    /// What the fake services were given.
    @MainActor
    private final class Calls {
        var analyzed: [HRVSession] = []
        var recentBefore: [Date] = []
        var saved: [HRVSession] = []
    }

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    // MARK: - Reading the file

    /// A plain RR file loads as one reading; with no recording date in it,
    /// nothing is analysed until the user dates it.
    func testAPlainRRFileLoadsAndWaitsForItsDate() async throws {
        let calls = Calls()
        let vm = ImportViewModel(services: services(calls))
        await vm.loadFile(at: try plainRRFile())

        let result = try XCTUnwrap(vm.importResult)
        XCTAssertEqual(result.beatCount, 120)
        XCTAssertNil(result.recordingDate, "the premise: a plain file states no date")
        XCTAssertFalse(vm.isImporting)
        XCTAssertNil(vm.errorMessage)

        await vm.analyzeImportedData()
        XCTAssertTrue(calls.analyzed.isEmpty, "analysed before the user dated it")
        XCTAssertNil(vm.importedSession)
    }

    /// A file that holds no RR data shows the failure and ends the spinner.
    func testAFileWithoutRRDataShowsTheFailure() async throws {
        let url = directory.appendingPathComponent("notes.txt")
        try Data("not a heartbeat in here".utf8).write(to: url)
        let vm = ImportViewModel(services: services(Calls()))
        await vm.loadFile(at: url)

        XCTAssertNil(vm.importResult)
        XCTAssertNotNil(vm.errorMessage)
        XCTAssertFalse(vm.isImporting)
        XCTAssertEqual(vm.importStatusMessage, String(localized: "Import failed", bundle: LanguageManager.appBundle))
    }

    /// The picker's own failure is shown as it came.
    func testAPickerFailureIsShown() {
        let vm = ImportViewModel(services: services(Calls()))
        vm.handleFileSelection(.failure(CocoaError(.fileReadNoPermission)))
        XCTAssertEqual(vm.errorMessage, CocoaError(.fileReadNoPermission).localizedDescription)
        XCTAssertFalse(vm.isImporting)
    }

    /// An Emuqu export lists the sessions the archive does not hold yet: all
    /// of them in an empty archive.
    func testAnEmuquExportListsTheSessionsNotYetArchived() async throws {
        let vm = ImportViewModel(services: services(Calls()))
        await vm.loadFile(at: try emuquExport())

        XCTAssertEqual(vm.flowHRVResult?.sessions.count, 2)
        XCTAssertEqual(vm.flowNewSessions.count, 2)
        XCTAssertFalse(vm.isImporting)
        XCTAssertEqual(vm.importStatusMessage, String(localized: "Ready to import \(2) sessions", bundle: LanguageManager.appBundle))
    }

    // MARK: - Analysis

    /// A dated reading is analysed with its artifacts flagged and shown
    /// unscored: the save scores it against the nights before it.
    func testADatedReadingIsAnalysedAndShown() async throws {
        let calls = Calls()
        let vm = try await loaded(calls)
        await vm.analyzeImportedData()

        let session = try XCTUnwrap(vm.importedSession)
        XCTAssertEqual(calls.analyzed.count, 1)
        XCTAssertEqual(session.startDate, recorded)
        XCTAssertEqual(session.artifactFlags?.count, 120)
        XCTAssertNotNil(session.analysisResult)
        XCTAssertEqual(session.state, .complete)
        XCTAssertNil(session.recoveryScore)
        XCTAssertEqual(calls.recentBefore, [recorded])
        XCTAssertTrue(vm.showingResults)
        XCTAssertFalse(vm.isAnalyzing)
    }

    /// An analysis without enough clean data shows the failure and leaves no
    /// reading to save.
    func testAnAnalysisWithoutCleanDataShowsTheFailure() async throws {
        let vm = try await loaded(Calls(), analysis: nil)
        await vm.analyzeImportedData()

        XCTAssertNil(vm.importedSession)
        XCTAssertEqual(vm.errorMessage, String(localized: "Analysis failed - insufficient clean data", bundle: LanguageManager.appBundle))
        XCTAssertFalse(vm.isAnalyzing)
        XCTAssertEqual(vm.importStatusMessage, "")
        XCTAssertFalse(vm.showingResults)
    }

    // MARK: - Done and Discard

    /// Done saves the reading with the sleep Apple Health measured, as
    /// offsets into the recording, and closes the screen.
    func testDoneSavesTheReadingWithItsSleepAndCloses() async throws {
        let calls = Calls()
        let vm = try await loaded(calls)
        await vm.analyzeImportedData()
        vm.importedSleep = SleepData(
            date: recorded, sleepStart: recorded.addingTimeInterval(10), sleepEnd: recorded.addingTimeInterval(100),
            totalSleepMinutes: 1, inBedMinutes: 2, awakeMinutes: 0, sleepEfficiency: 90, boundarySource: .healthKit
        )
        vm.keepImport()
        await vm.waitForWork()

        let saved = try XCTUnwrap(calls.saved.first)
        XCTAssertEqual(calls.saved.count, 1)
        XCTAssertEqual(saved.sleepStartMs, 10_000)
        XCTAssertEqual(saved.sleepEndMs, 100_000)
        XCTAssertNotNil(saved.sleepSnapshot)
        XCTAssertTrue(vm.dismissRequested)
        XCTAssertFalse(vm.showingResults)
        XCTAssertEqual(vm.importSave, .idle)
    }

    /// A reading at the time of one already archived shows the collector's
    /// own message; any other failure is shown as a failed save. Neither
    /// closes the screen.
    func testAFailedSaveShowsWhyAndKeepsTheScreen() async throws {
        let duplicate = try await loaded(Calls(), saveError: RRCollector.CollectorError.duplicateImport)
        await duplicate.analyzeImportedData()
        await duplicate.saveImportedSession()
        XCTAssertEqual(duplicate.errorMessage, RRCollector.CollectorError.duplicateImport.localizedDescription)
        XCTAssertFalse(duplicate.dismissRequested)
        XCTAssertFalse(duplicate.showingResults)

        let disk = CocoaError(.fileWriteOutOfSpace)
        let full = try await loaded(Calls(), saveError: disk)
        await full.analyzeImportedData()
        await full.saveImportedSession()
        XCTAssertEqual(full.errorMessage, String(localized: "Failed to save: \(disk.localizedDescription)", bundle: LanguageManager.appBundle))
        XCTAssertFalse(full.dismissRequested)
    }

    /// Discard drops the reading and its sleep without saving.
    func testDiscardDropsTheReading() async throws {
        let calls = Calls()
        let vm = try await loaded(calls)
        await vm.analyzeImportedData()
        vm.discardImport()

        XCTAssertNil(vm.importedSession)
        XCTAssertNil(vm.importResult)
        XCTAssertNil(vm.importedSleep)
        XCTAssertFalse(vm.showingResults)
        XCTAssertTrue(calls.saved.isEmpty)
    }

    // MARK: - Helpers

    /// A view model with a plain RR file loaded and dated `recorded`.
    private func loaded(
        _ calls: Calls, analysis: HRVAnalysisResult? = ImportViewModelPipelineTests.analysis(), saveError: (any Error)? = nil
    ) async throws -> ImportViewModel {
        let vm = ImportViewModel(services: services(calls, analysis: analysis, saveError: saveError))
        await vm.loadFile(at: try plainRRFile())
        vm.importRecordingDate = recorded
        return vm
    }

    private func services(
        _ calls: Calls, analysis: HRVAnalysisResult? = ImportViewModelPipelineTests.analysis(), saveError: (any Error)? = nil
    ) -> ImportServices {
        ImportServices(
            archive: SessionArchive(directory: directory.appendingPathComponent("Archive", isDirectory: true)),
            analyze: { session, _ in
                calls.analyzed.append(session)
                return analysis
            },
            readSleep: { _, _ in throw CocoaError(.featureUnsupported) },
            recentSessions: { before in
                calls.recentBefore.append(before)
                return []
            },
            saveOne: { session in
                if let saveError { throw saveError }
                calls.saved.append(session)
            },
            saveBatch: { $0.count }
        )
    }

    /// 120 beats of 800 ms, one per line, with no date.
    private func plainRRFile() throws -> URL {
        let url = directory.appendingPathComponent("rr.txt")
        try Data(Array(repeating: "800", count: 120).joined(separator: "\n").utf8).write(to: url)
        return url
    }

    /// Two overnight readings in Emuqu's own multi-session export.
    private func emuquExport() throws -> URL {
        let rows = [recorded, recorded.addingTimeInterval(200_000)].map { start in
            let points = (0 ..< 300).map { RRPoint(t_ms: Int64($0) * 1_000, rr_ms: 1_000) }
            let series = RRSeries(points: points, sessionId: UUID(), startDate: start)
            var session = HRVSession(startDate: start, sessionType: .overnight)
            session.rrSeries = series
            return ExportDataView.rrCSVRows(for: session, series: series, timeZone: .gmt)
        }
        let url = directory.appendingPathComponent("export.csv")
        try Data(([RRDataImporter.emuquRRExportHeader] + rows).joined(separator: "\n").utf8).write(to: url)
        return url
    }

    private static func analysis() -> HRVAnalysisResult {
        HRVAnalysisResult(
            windowStart: 0, windowEnd: 120,
            timeDomain: TimeDomainMetrics(meanRR: 800, sdnn: 40, rmssd: 35, pnn50: 15, sdsd: 30, meanHR: 75, sdHR: 4, triangularIndex: nil),
            frequencyDomain: nil,
            nonlinear: NonlinearMetrics(sd1: 25, sd2: 50, sd1Sd2Ratio: 0.5, sampleEntropy: 1.4, approxEntropy: 1.2, dfaAlpha1: 0.9, dfaAlpha2: nil, dfaAlpha1R2: 0.95),
            ansMetrics: nil, artifactPercentage: 0, cleanBeatCount: 120, analysisDate: Date(timeIntervalSince1970: 1_800_000_000)
        )
    }
}

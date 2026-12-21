@testable import Emuqu
import HealthKit
import XCTest

/// The import screen's work runs in its view model, one piece at a time.
/// Leaving the screen stops a batch before its write, so nothing is saved
/// after the user left, but a write that started finishes; the close after
/// a finished batch is a wait the leaving cancels.
@MainActor
final class ImportViewModelTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ImportViewModelTests-\(UUID().uuidString)", isDirectory: true)

    /// Holds a fake service at a point the test chooses, until it opens it.
    @MainActor
    private final class Gate {
        private var waiter: CheckedContinuation<Void, Never>?
        private(set) var reached = false

        func wait() async {
            reached = true
            await withCheckedContinuation { waiter = $0 }
        }

        func open() {
            waiter?.resume()
            waiter = nil
        }
    }

    /// What the fake services saw.
    @MainActor
    private final class Calls {
        var saveBatch = 0
    }

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private func analysis() -> HRVAnalysisResult {
        HRVAnalysisResult(
            windowStart: 0, windowEnd: 300,
            timeDomain: TimeDomainMetrics(meanRR: 1000, sdnn: 55, rmssd: 45, pnn50: 20, sdsd: 40, meanHR: 60, sdHR: 5, triangularIndex: nil),
            frequencyDomain: nil,
            nonlinear: NonlinearMetrics(sd1: 30, sd2: 60, sd1Sd2Ratio: 0.5, sampleEntropy: 1.5, approxEntropy: 1.3, dfaAlpha1: 0.9, dfaAlpha2: nil, dfaAlpha1R2: 0.95),
            ansMetrics: nil, artifactPercentage: 1.0, cleanBeatCount: 300, analysisDate: Date()
        )
    }

    private func services(
        calls: Calls, analyzeGate: Gate? = nil, saveGate: Gate? = nil, sleepError: (any Error)? = nil
    ) -> ImportServices {
        let result = analysis()
        return ImportServices(
            archive: SessionArchive(directory: directory.appendingPathComponent("Archive", isDirectory: true)),
            analyze: { _, _ in
                await analyzeGate?.wait()
                return result
            },
            readSleep: { _, _ in throw sleepError ?? HKError(.errorNoData) },
            recentSessions: { _ in [] },
            saveOne: { _ in },
            saveBatch: { sessions in
                calls.saveBatch += 1
                await saveGate?.wait()
                return sessions.count
            }
        )
    }

    /// An Emuqu export of two recordings of `type`, on different days.
    private func export(_ type: SessionType) throws -> RRDataImporter.FlowHRVMultiSessionResult {
        let rows = [Date(timeIntervalSince1970: 1_800_000_000), Date(timeIntervalSince1970: 1_800_200_000)].map { start in
            let points = (0 ..< 300).map { RRPoint(t_ms: Int64($0) * 1_000, rr_ms: 1_000) }
            let series = RRSeries(points: points, sessionId: UUID(), startDate: start)
            var session = HRVSession(startDate: start, sessionType: type)
            session.rrSeries = series
            return ExportDataView.rrCSVRows(for: session, series: series, timeZone: .gmt)
        }
        let csv = ([RRDataImporter.emuquRRExportHeader] + rows).joined(separator: "\n")
        return try RRDataImporter().parseFlowHRVMultiSession(csv, fileName: "export.csv")
    }

    private func viewModel(_ services: ImportServices, export: RRDataImporter.FlowHRVMultiSessionResult) -> ImportViewModel {
        let viewModel = ImportViewModel(services: services)
        viewModel.flowHRVResult = export
        return viewModel
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < deadline else { return XCTFail("the condition was not met in time") }
            await sleepQuietly(10_000_000, context: "ImportViewModelTests.waitFor")
        }
    }

    func testLeavingDuringAnalysisSavesNothing() async throws {
        let (calls, gate) = (Calls(), Gate())
        let vm = viewModel(services(calls: calls, analyzeGate: gate), export: try export(.nap))
        vm.startFlowImport()
        try await waitFor { gate.reached }

        vm.cancelUnlessWriting()
        gate.open()
        await vm.waitForWork()

        XCTAssertEqual(calls.saveBatch, 0, "the batch was saved after the screen was left")
        XCTAssertFalse(vm.isSavingBatch)
        XCTAssertEqual(vm.importStatusMessage, String(localized: "Import cancelled. Nothing was saved.", bundle: LanguageManager.appBundle))
    }

    func testLeavingDuringTheWriteDoesNotStopIt() async throws {
        let (calls, gate) = (Calls(), Gate())
        let vm = viewModel(services(calls: calls, saveGate: gate), export: try export(.nap))
        vm.startFlowImport()
        try await waitFor { gate.reached }

        XCTAssertTrue(vm.isWriting)
        vm.cancelUnlessWriting()
        gate.open()
        await vm.waitForWork()

        XCTAssertEqual(calls.saveBatch, 1)
        XCTAssertEqual(vm.importStatusMessage, String(localized: "COMPLETE: \(2) sessions imported/updated", bundle: LanguageManager.appBundle))
    }

    func testAFinishedBatchAsksToCloseAfterThePause() async throws {
        let calls = Calls()
        let vm = viewModel(services(calls: calls), export: try export(.nap))
        vm.startFlowImport()
        try await waitFor { calls.saveBatch == 1 && !vm.isWriting }

        XCTAssertFalse(vm.dismissRequested, "the screen closed before the outcome could be read")
        await vm.waitForWork()
        XCTAssertTrue(vm.dismissRequested)
    }

    func testLeavingBeforeTheCloseCancelsIt() async throws {
        let calls = Calls()
        let vm = viewModel(services(calls: calls), export: try export(.nap))
        vm.startFlowImport()
        try await waitFor { calls.saveBatch == 1 && !vm.isWriting }

        vm.cancelUnlessWriting()
        await vm.waitForWork()

        XCTAssertFalse(vm.dismissRequested, "a screen the user already left was closed")
    }

    func testAnUnansweredSleepReadSavesNothing() async throws {
        let calls = Calls()
        let vm = viewModel(services(calls: calls, sleepError: HKError(.errorDatabaseInaccessible)), export: try export(.overnight))
        vm.startFlowImport()
        await vm.waitForWork()

        XCTAssertEqual(calls.saveBatch, 0)
        XCTAssertEqual(vm.errorMessage, String(localized: "Apple Health couldn't be read just now. Close this and try again.", bundle: LanguageManager.appBundle))
    }
}

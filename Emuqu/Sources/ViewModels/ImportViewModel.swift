import Foundation
import Observation

/// What the import screen works through: the archive it checks for copies,
/// the analysis, Apple Health's sleep for a night's window, the nights
/// before a reading, and the saves. The screen that opens the import builds
/// it from the collector (`init(collector:)`); tests pass their own.
@MainActor
struct ImportServices {
    let archive: SessionArchive
    let analyze: @MainActor (HRVSession, ImportSleepWindow.Offsets) async -> HRVAnalysisResult?
    let readSleep: @MainActor (_ start: Date, _ end: Date) async throws -> SleepData
    let recentSessions: @MainActor (_ before: Date) async -> [HRVSession]
    let saveOne: @MainActor (HRVSession) async throws -> Void
    let saveBatch: @MainActor ([HRVSession]) async throws -> Int
}

extension ImportServices {
    init(collector: RRCollector) {
        let pipeline = collector.analysisPipeline
        let scoring = collector.scoring
        let sleepQueries = collector.healthKit.sleepQueries
        self.init(
            archive: collector.archive,
            analyze: { session, sleep in await ImportAnalysis.run(session, sleep: sleep, pipeline: pipeline, scoring: scoring) },
            readSleep: { start, end in try await sleepQueries.fetchSleepData(for: start, recordingEnd: end) },
            recentSessions: { before in await collector.recentSessionsAsync(limit: MorningResultsView.recentSessionsContextLimit, before: before) },
            saveOne: { try await collector.saveImportedSession($0) },
            saveBatch: { try await collector.saveImportedSessionsBatch($0) }
        )
    }
}

/// The live recording pipeline (`HRVAnalysisPipeline`) on an imported
/// recording, so an imported night carries what a live night of the same
/// data would: PNS/SNS, readiness and nocturnal HR, the window's metadata
/// (consolidation included) and the overnight HR stats. An overnight picks
/// its window within its sleep, when known; any other reading, and an
/// overnight with no window to pick, is analysed whole. The pipeline is not
/// main-actor isolated, so the analysis runs off the main actor. Nil when
/// there is not enough clean data.
enum ImportAnalysis {
    @MainActor
    static func run(
        _ session: HRVSession, sleep: ImportSleepWindow.Offsets, pipeline: HRVAnalysisPipeline, scoring: SessionScoringContext
    ) async -> HRVAnalysisResult? {
        let ansConfig = scoring.ansConfig(for: session)
        if session.sessionType == .overnight, let windowed = await pipeline.analyzeWithAutoWindow(
            session: session, sleepStartMs: sleep.startMs, wakeTimeMs: sleep.wakeMs,
            trainingContext: nil, ansConfig: ansConfig, baselineStats: scoring.scoringBaselineStats(for: session)
        ) {
            return windowed
        }
        return await pipeline.analyzeFullSession(session: session, peakCapacity: nil, trainingContext: nil, ansConfig: ansConfig)
    }
}

/// The import screen's state and work: reading the picked file, the
/// preview's duplicate check, the analysis and the saves. One piece of work
/// runs at a time (`work`). Leaving the screen cancels it unless it is
/// writing (`cancelUnlessWriting`); each step checks for a cancellation
/// before the next session and before the write, so nothing is saved after
/// the user left, and a write that started finishes.
@Observable
@MainActor
final class ImportViewModel {
    var importResult: RRDataImporter.ImportResult?
    var eliteHRVResult: RRDataImporter.EliteHRVSummaryResult?
    var flowHRVResult: RRDataImporter.FlowHRVMultiSessionResult?
    var importedSession: HRVSession?
    var errorMessage: String?
    var showingResults = false
    /// One short, localized line about where the import is. The step-by-step
    /// detail goes to the debug log, not the screen.
    var importStatusMessage = ""
    /// When a plain RR file that states no recording date was recorded, as
    /// the user sets it in the preview. Nil until they do; Analyze waits for
    /// it, so an old recording is never filed under the time of import.
    var importRecordingDate: Date?
    /// Apple Health's measured sleep the results screen handed over for the
    /// unsaved imported reading. Kept here, not written to the archive (the
    /// reading is not there yet), and applied to the reading Done saves.
    var importedSleep: SleepData?
    /// Whether Done's save is running. The results screen stays up during
    /// the save, so Done and Discard are ignored until it ends.
    var importSave: ImportSaveState = .idle
    var isImporting = false
    var isAnalyzing = false
    var isSavingBatch = false
    /// A save is running; the screen cannot be left until it ends.
    private(set) var isWriting = false
    var batchImportProgress: (current: Int, total: Int)?
    /// The Emuqu-export sessions the archive doesn't hold yet, worked out once
    /// when the file is parsed rather than on every render.
    var flowNewSessions: [RRDataImporter.FlowHRVMultiSessionResult.SessionRRData] = []
    /// The same for an Elite HRV summary: only these are imported, so the
    /// button's count and the import agree.
    var eliteNewSessions: [RRDataImporter.EliteHRVSummaryResult.SessionSummary] = []
    var cachedRecentSessions: [HRVSession] = []
    /// Set when the screen should close: after a save, or once a finished
    /// batch has been on screen for `closeDelay`.
    private(set) var dismissRequested = false

    /// How long a finished batch's outcome stays on screen before it closes,
    /// so the user can read it.
    static let closeDelay: Duration = .seconds(1.5)

    let importer = RRDataImporter()
    let services: ImportServices
    @ObservationIgnored private var work: Task<Void, Never>?

    init(services: ImportServices) {
        self.services = services
    }

    /// Runs `operation` as the screen's one piece of work, in place of any
    /// earlier one.
    func run(_ operation: @escaping @MainActor @Sendable (ImportViewModel) async -> Void) {
        work?.cancel()
        work = Task { [weak self] in
            guard let self else { return }
            await operation(self)
        }
    }

    /// The screen is going away: stops whatever has not started writing. A
    /// write runs to its end, and what follows it then sees no cancellation.
    func cancelUnlessWriting() {
        guard !isWriting else { return }
        work?.cancel()
    }

    /// Returns once the work running now has ended.
    func waitForWork() async {
        await work?.value
    }

    /// Import detail for the debug log only — English diagnostic text, not
    /// screen copy.
    func log(_ message: String) {
        debugLog("[Import] \(message)")
    }

    /// The localized status line on screen, also written to the debug log.
    func updateStatus(_ message: String) {
        importStatusMessage = message
        log(message)
    }

    /// A batch the screen left before its write: nothing was saved, and
    /// the status line says so rather than the last step it reached.
    func endCancelledBatch() {
        isSavingBatch = false
        isAnalyzing = false
        batchImportProgress = nil
        importStatusMessage = String(localized: "Import cancelled. Nothing was saved.", bundle: LanguageManager.appBundle)
        log("Import cancelled: the screen was left before anything was saved")
    }

    /// A file load the screen left before it finished: nothing from it is
    /// shown, the spinner goes and Select File works again.
    func endCancelledLoad() {
        isImporting = false
        importStatusMessage = ""
        log("File load cancelled: the screen was left before it finished")
    }

    /// Waits `closeDelay`, then asks the screen to close; leaving first
    /// cancels the wait.
    func requestCloseAfterPause() async {
        do {
            try await Task.sleep(for: Self.closeDelay)
            dismissRequested = true
        } catch {
            log("Close after import skipped: the screen was left first")
        }
    }

    /// The screen closes now (a saved reading).
    func requestClose() {
        dismissRequested = true
    }

    /// Runs `save` as the write the screen cannot be left during.
    func writing<T>(_ save: () async throws -> T) async rethrows -> T {
        isWriting = true
        defer { isWriting = false }
        return try await save()
    }
}

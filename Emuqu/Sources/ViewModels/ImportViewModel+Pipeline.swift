import Foundation

// Reading the picked file, the single-reading analysis and its save.

extension ImportViewModel {
    /// What a picked file turned out to be, parsed off the main actor.
    enum ParsedImportFile {
        case flowHRV(RRDataImporter.FlowHRVMultiSessionResult)
        case eliteHRV(RRDataImporter.EliteHRVSummaryResult)
        case standardRR(RRDataImporter.ImportResult)
    }

    func handleFileSelection(_ result: Result<[URL], Error>) {
        clearLoadedFile()
        switch result {
        case let .success(urls):
            guard let url = urls.first else { return }
            isImporting = true
            run { await $0.loadFile(at: url) }
        case let .failure(error):
            log("ERROR: File picker error - \(ImportErrorLog.describe(error))")
            errorMessage = error.localizedDescription
        }
    }

    private func clearLoadedFile() {
        errorMessage = nil
        importResult = nil
        eliteHRVResult = nil
        flowHRVResult = nil
        flowNewSessions = []
        eliteNewSessions = []
        importRecordingDate = nil
        importedSleep = nil
        importStatusMessage = ""
    }

    /// Read the picked file and hand it to whichever parser its shape calls
    /// for. The read, the format check, the parse and the archive check run
    /// off the main actor, so a multi-megabyte export doesn't freeze the
    /// screen.
    func loadFile(at url: URL) async {
        do {
            importStatusMessage = String(localized: "Opening file: \(url.lastPathComponent)", bundle: LanguageManager.appBundle)
            log("Opening \(ImportErrorLog.file(url))")
            let importer = importer
            let parsed = try await Task.detached(priority: .userInitiated) {
                try Self.parseFile(at: url, importer: importer)
            }.value
            guard !Task.isCancelled else { return endCancelledLoad() }
            switch parsed {
            case .flowHRV(let result): await showFlowHRV(result)
            case .eliteHRV(let result): await showEliteHRV(result)
            case .standardRR(let result): showStandardRR(result)
            }
        } catch {
            log("ERROR: \(ImportErrorLog.describe(error))")
            errorMessage = error.localizedDescription
            isImporting = false
            importStatusMessage = String(localized: "Import failed", bundle: LanguageManager.appBundle)
        }
    }

    /// One read of the file (`RRDataImporter.readFile`, which holds the
    /// security scope), then whichever parser its shape calls for. A plain RR
    /// file is parsed from the same text rather than read a second time.
    nonisolated private static func parseFile(at url: URL, importer: RRDataImporter) throws -> ParsedImportFile {
        let content = try importer.readFile(at: url)
        let fileName = url.lastPathComponent
        if importer.isFlowHRVMultiSession(content) {
            return .flowHRV(try importer.parseFlowHRVMultiSession(content, fileName: fileName))
        }
        if importer.isEliteHRVSummary(content) {
            return .eliteHRV(try importer.parseEliteHRVSummary(content, fileName: fileName))
        }
        return .standardRR(try importer.importContent(content, fileName: fileName))
    }

    /// Emuqu's own multi-session RR export. The count on screen is the
    /// sessions the button will import, not every session in the file.
    private func showFlowHRV(_ flowResult: RRDataImporter.FlowHRVMultiSessionResult) async {
        log("Detected Emuqu multi-session RR export format")
        log("SUCCESS: Found \(flowResult.sessions.count) sessions with raw RR data")
        log("Total RR intervals: \(flowResult.sessions.reduce(0) { $0 + $1.beatCount })")
        let newSessions = await newFlowSessions(flowResult)
        flowNewSessions = newSessions
        flowHRVResult = flowResult
        isImporting = false
        importStatusMessage = String(localized: "Ready to import \(newSessions.count) sessions", bundle: LanguageManager.appBundle)
    }

    /// The archive check runs once here, not on every render of the preview.
    /// The count on screen is the sessions the button will import.
    private func showEliteHRV(_ eliteResult: RRDataImporter.EliteHRVSummaryResult) async {
        log("Detected Elite HRV summary format")
        log("SUCCESS: Parsed \(eliteResult.sessions.count) sessions")
        let newSessions = await newEliteSessions(eliteResult)
        eliteNewSessions = newSessions
        eliteHRVResult = eliteResult
        isImporting = false
        importStatusMessage = String(localized: "Ready to import \(newSessions.count) sessions", bundle: LanguageManager.appBundle)
    }

    /// The Elite HRV sessions the archive holds no copy of, by the rule a
    /// single save applies (`SessionArchive.holdsCopy`: same type,
    /// overlapping span), worked out off the main actor.
    private func newEliteSessions(
        _ eliteResult: RRDataImporter.EliteHRVSummaryResult
    ) async -> [RRDataImporter.EliteHRVSummaryResult.SessionSummary] {
        let archive = services.archive
        let importer = importer
        let fileName = eliteResult.originalFileName
        let summaries = eliteResult.sessions
        return await Task.detached(priority: .userInitiated) {
            summaries.filter { !archive.store.holdsCopy(of: importer.createAnalyzedSession(from: $0, originalFileName: fileName)) }
        }.value
    }

    /// A plain single-session RR file, already parsed with the read.
    private func showStandardRR(_ importedResult: RRDataImporter.ImportResult) {
        log("Detected standard RR data format")
        log("SUCCESS: Found \(importedResult.beatCount) RR intervals")
        log("Duration: \(String(format: "%.1f", locale: LanguageManager.appLocale, importedResult.durationMinutes)) minutes")
        log("Format: \(importedResult.sourceFormat.rawValue)")
        importResult = importedResult
        isImporting = false
        importStatusMessage = String(localized: "File loaded - \(importedResult.beatCount) beats", bundle: LanguageManager.appBundle)
    }

    func startAnalysis() { run { await $0.analyzeImportedData() } }

    /// Analysed by the live pipeline (`ImportServices.analyze`). A file that
    /// does not say when it was recorded is dated by the user
    /// (`importRecordingDate`, which the preview asks for before Analyze is
    /// enabled), never by the time of import. Leaving the screen stops it
    /// between steps.
    func analyzeImportedData() async {
        guard let result = importResult, let startDate = result.recordingDate ?? importRecordingDate else { return }
        isAnalyzing = true
        updateStatus(String(localized: "Creating session from imported data...", bundle: LanguageManager.appBundle))
        let source = ImportErrorLog.file(named: result.originalFileName)
        log("Source: \(source), RR intervals: \(result.beatCount)")
        guard var session = await makeImportedSession(from: result, startingAt: startDate) else { return }
        guard !Task.isCancelled else { return endCancelledAnalysis() }
        updateStatus(String(localized: "Running HRV analysis...", bundle: LanguageManager.appBundle))
        let analysisResult = await services.analyze(session, ImportSleepWindow.Offsets())
        guard !Task.isCancelled else { return endCancelledAnalysis() }
        guard let analysisResult else {
            return failAnalysis(String(localized: "Analysis failed - insufficient clean data", bundle: LanguageManager.appBundle), log: "ERROR: analysis failed")
        }
        session.analysisResult = analysisResult
        session.state = .complete
        session.recoveryScore = nil // scored by `SessionImport.save`, against the nights before it, not here
        logAnalysisSuccess(result: analysisResult)
        await presentResults(session)
    }

    private func endCancelledAnalysis() {
        isAnalyzing = false
        log("Analysis cancelled: the screen was left")
    }

    /// The imported recording as a session dated `startDate`, with its
    /// artifact flags; nil (after reporting the failure) when it holds no RR
    /// series.
    private func makeImportedSession(from result: RRDataImporter.ImportResult, startingAt startDate: Date) async -> HRVSession? {
        var session = importer.createSession(from: result, startingAt: startDate)
        log("Session created with \(session.rrSeries?.points.count ?? 0) points")
        guard let series = session.rrSeries else {
            failAnalysis(String(localized: "Analysis failed - no RR data", bundle: LanguageManager.appBundle), log: "ERROR: No RR series in session")
            return nil
        }
        session.artifactFlags = await detectAndLogArtifacts(in: series)
        return session
    }

    /// Pre-load recent sessions off the main thread, then show the results
    /// sheet.
    private func presentResults(_ session: HRVSession) async {
        let recentSessions = await services.recentSessions(session.startDate)
        guard !Task.isCancelled else { return endCancelledAnalysis() }
        importedSession = session
        cachedRecentSessions = recentSessions
        isAnalyzing = false
        importStatusMessage = String(localized: "Analysis complete", bundle: LanguageManager.appBundle)
        showingResults = true
    }

    /// Surface an analysis failure to the user and drop out of the spinner.
    /// The progress line is cleared, so the error card is not shown beside a
    /// stale "Running HRV analysis...".
    func failAnalysis(_ message: String, log line: String) {
        log(line)
        errorMessage = message
        isAnalyzing = false
        importStatusMessage = ""
    }

    /// The artifact flags stored on an imported session, detected off the
    /// main actor.
    static func detectArtifacts(in series: RRSeries) async -> [ArtifactFlags] {
        await Task.detached(priority: .userInitiated) { ArtifactDetector().detectArtifacts(in: series) }.value
    }

    /// Detect artifacts and report the rate — a high one is worth flagging in
    /// the import log even though it doesn't stop the analysis.
    private func detectAndLogArtifacts(in series: RRSeries) async -> [ArtifactFlags] {
        updateStatus(String(localized: "Detecting artifacts...", bundle: LanguageManager.appBundle))
        let flags = await Self.detectArtifacts(in: series)
        let artifactCount = flags.filter(\.isArtifact).count
        // `flags.count` is zero for an empty series, which would make this a
        // 0/0 Double division — NaN, formatted into the user-visible log as
        // "nan%".
        guard let artifactPct = ImportSleepWindow.artifactPercent(artifactCount: artifactCount, totalBeats: flags.count) else {
            log("Artifacts detected: none — the series contains no beats")
            return flags
        }
        log("Artifacts detected: \(artifactCount)/\(flags.count) (\(String(format: "%.1f", locale: LanguageManager.appLocale, artifactPct))%)")
        if artifactPct > Self.highArtifactPercent {
            log("WARNING: High artifact percentage may affect analysis quality")
        }
        return flags
    }

    /// Above this share of artifacts the import log warns about quality.
    static let highArtifactPercent: Double = 25

    private func logAnalysisSuccess(result: HRVAnalysisResult) {
        log("SUCCESS: Analysis complete")
        log("RMSSD: \(String(format: "%.1f", locale: LanguageManager.appLocale, result.timeDomain.rmssd)) ms")
        log("Clean beats: \(result.cleanBeatCount)")
    }

    func discardImport() {
        guard importSave.acceptsAction else { return }
        importedSession = nil
        importedSleep = nil
        importResult = nil
        showingResults = false
    }

    /// The report's Done: it has already handed its Tags & Notes edits over
    /// (`MorningResultsView.onKeep`), so the reading saved carries them.
    func keepImport() {
        guard importSave.acceptsAction else { return }
        importSave = .saving
        run { viewModel in
            await viewModel.saveImportedSession()
            viewModel.importSave = .idle
        }
    }

    /// Tags & Notes edited on the imported reading's report, handed over as
    /// the report's Done runs (`MorningResultsView.onKeep`), before the save,
    /// so they land on the reading Done saves. A copy already archived is
    /// updated too, under the id of the night the archive merged it into
    /// when it did (`SessionArchive.archivedId(of:)`); a reading not saved
    /// (or discarded) has no archived copy, and that failure is only logged
    /// (`ReadingEditFailure`). Any other failure is shown.
    func applyReportTags(_ tags: [ReadingTag], notes: String?, sessionId: UUID) {
        guard importedSession?.id == sessionId else { return }
        importedSession?.tags = tags
        importedSession?.notes = notes
        Task { await writeReportTags(tags, notes: notes, sessionId: sessionId) }
    }

    /// The archived copy's update for `applyReportTags`, off the main actor.
    private func writeReportTags(_ tags: [ReadingTag], notes: String?, sessionId: UUID) async {
        let archive = services.archive
        do {
            try await Task.detached { try archive.updateTags(archive.archivedId(of: sessionId), tags: tags, notes: notes) }.value
        } catch {
            debugLog("[ImportDataView] Report tags not written to the archive for \(sessionId.uuidString.prefix(8)): \(error)")
            guard ReadingEditFailure.mustReport(error, acceptanceSavesEdit: false) else { return }
            errorMessage = String(localized: "Couldn't save: \(error.localizedDescription)", bundle: LanguageManager.appBundle)
        }
    }

    /// `saveImportedSession` throws `duplicateImport` for a reading at the
    /// same time as one already archived, and `importNotAnalyzed` for one the
    /// pipeline could not score; the screen shows those messages as written
    /// rather than as a generic save failure. The save is a write: leaving
    /// the screen does not stop it.
    func saveImportedSession() async {
        guard var session = importedSession else { return }
        if let sleep = importedSleep { applyMeasuredSleep(sleep, to: &session) }
        do {
            try await writing { try await services.saveOne(session) }
            showingResults = false
            requestClose()
        } catch {
            errorMessage = Self.saveFailureMessage(error)
            showingResults = false
        }
    }

    /// Apple Health's measured sleep, which the results screen handed over
    /// while the reading was unsaved, written onto the reading Done saves:
    /// the snapshot, and its bounds as offsets into the recording (a bound
    /// that cannot be represented is left out, as on import).
    private func applyMeasuredSleep(_ sleep: SleepData, to session: inout HRVSession) {
        let offsets = ImportSleepWindow.offsets(
            sleepStart: sleep.sleepStart, sleepEnd: sleep.sleepEnd, recordingStart: session.startDate, note: { log($0) }
        )
        session.sleepSnapshot = sleep
        session.sleepStartMs = offsets.startMs
        session.sleepEndMs = offsets.wakeMs
    }

    private static func saveFailureMessage(_ error: Error) -> String {
        if let collectorError = error as? RRCollector.CollectorError {
            switch collectorError {
            case .duplicateImport, .importNotAnalyzed: return collectorError.localizedDescription
            default: break
            }
        }
        return String(localized: "Failed to save: \(error.localizedDescription)", bundle: LanguageManager.appBundle)
    }
}

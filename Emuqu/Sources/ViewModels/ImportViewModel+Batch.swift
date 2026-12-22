import Foundation

// The batch imports: an Elite HRV summary and Emuqu's own multi-session export.

extension ImportViewModel {
    /// How analysing one imported session went.
    enum ImportedAnalysis {
        case analyzed(HRVSession)
        /// Not enough data to analyse: counted as failed, and the rest of the
        /// batch goes on.
        case failed
        /// Apple Health's sleep read failed or timed out. The batch stops and
        /// saves nothing, so the file can be imported again whole.
        case healthUnanswered
    }

    /// How the Flow batch's analysis ended.
    enum FlowAnalysis {
        case analyzed(sessions: [HRVSession], failedCount: Int)
        /// Apple Health's sleep read failed or timed out: nothing is saved.
        case healthUnanswered
        /// The screen was left: nothing is saved.
        case cancelled
    }

    func startFlowImport() { run { await $0.importAllFlowHRVSessions() } }

    func startEliteImport() { run { await $0.importAllEliteHRVSessions() } }

    // MARK: - Elite HRV

    /// Elite HRV summaries carry pre-computed metrics, so this path skips
    /// re-analysis entirely and just materialises + saves the sessions the
    /// archive doesn't hold yet (the ones the button counts). Leaving the
    /// screen before the write saves nothing.
    func importAllEliteHRVSessions() async {
        guard let eliteResult = eliteHRVResult else { return }
        let summaries = eliteNewSessions
        isSavingBatch = true
        batchImportProgress = (0, summaries.count)
        updateStatus(String(localized: "Preparing batch import of \(summaries.count) sessions...", bundle: LanguageManager.appBundle))
        let startTime = Date()
        guard let sessions = await materialiseEliteSessions(summaries, originalFileName: eliteResult.originalFileName),
              !Task.isCancelled else { return endCancelledBatch() }
        log("Created \(sessions.count) sessions in memory")
        updateStatus(String(localized: "Saving to archive...", bundle: LanguageManager.appBundle))
        do {
            let processedCount = try await writing { try await services.saveBatch(sessions) }
            log("Batch import completed in \(String(format: "%.1f", locale: LanguageManager.appLocale, Date().timeIntervalSince(startTime)))s")
            log("Results: \(processedCount) processed (new + updated), \(sessions.count - processedCount) unchanged")
            if reportBatchOutcome(processed: processedCount, total: sessions.count) { await requestCloseAfterPause() }
        } catch {
            log("FAIL: Batch save error: \(error.localizedDescription)")
            failBatch(String(localized: "Failed to save sessions: \(error.localizedDescription)", bundle: LanguageManager.appBundle))
        }
    }

    /// Build every session in memory first — fast, and it keeps the archive
    /// write to a single batch. Nil when the screen was left meanwhile.
    private func materialiseEliteSessions(
        _ summaries: [RRDataImporter.EliteHRVSummaryResult.SessionSummary],
        originalFileName: String
    ) async -> [HRVSession]? {
        let source = ImportErrorLog.file(named: originalFileName)
        log("Source: \(source)")
        var sessions: [HRVSession] = []
        for (index, summary) in summaries.enumerated() {
            if Task.isCancelled { return nil }
            batchImportProgress = (index + 1, summaries.count)
            if index % Self.eliteStatusEvery == 0 {
                updateStatus(String(localized: "Creating sessions: \(index + 1)/\(summaries.count)", bundle: LanguageManager.appBundle))
            }
            sessions.append(importer.createAnalyzedSession(from: summary, originalFileName: originalFileName))
            await Task.yield()
        }
        return sessions
    }

    /// How many Elite HRV sessions are built between status updates.
    static let eliteStatusEvery = 50

    // MARK: - The batch's outcome

    /// Surface a batch-save failure and clear the progress UI.
    func failBatch(_ message: String) {
        isSavingBatch = false
        batchImportProgress = nil
        errorMessage = message
        importStatusMessage = String(localized: "Import failed", bundle: LanguageManager.appBundle)
    }

    /// Report the batch result. True when the screen should close after a
    /// beat (`requestCloseAfterPause`), so the user can read it. Sessions
    /// that failed analysis are named on screen, and the screen then stays up.
    func reportBatchOutcome(processed: Int, total: Int, failed: Int = 0) -> Bool {
        isSavingBatch = false
        batchImportProgress = nil
        let unchanged = total - processed
        if failed > 0, processed + unchanged > 0 {
            importStatusMessage = String(localized: "COMPLETE: imported or updated \(processed), could not analyze \(failed)", bundle: LanguageManager.appBundle)
            log("Note: \(failed) sessions failed analysis and were not saved")
            return false
        }
        if processed > 0 {
            log("SUCCESS: Processed \(processed) sessions")
            importStatusMessage = String(localized: "COMPLETE: \(processed) sessions imported/updated", bundle: LanguageManager.appBundle)
            if unchanged > 0 { log("Note: \(unchanged) sessions were already up to date") }
            return true
        }
        return reportNothingImported(unchanged: unchanged)
    }

    /// No session was new: every one already up to date (the screen closes),
    /// or none could be imported.
    private func reportNothingImported(unchanged: Int) -> Bool {
        guard unchanged > 0 else {
            errorMessage = String(localized: "No valid sessions to import", bundle: LanguageManager.appBundle)
            importStatusMessage = String(localized: "Import failed", bundle: LanguageManager.appBundle)
            return false
        }
        importStatusMessage = String(localized: "All \(unchanged) sessions already up to date", bundle: LanguageManager.appBundle)
        log("All sessions were already imported with same data")
        return true
    }

    // MARK: - Emuqu multi-session export

    /// Emuqu's own export carries raw RR, so every session is re-analysed
    /// through the full pipeline before it reaches the archive. A sleep read
    /// Apple Health did not answer, or leaving the screen, stops the batch
    /// before anything is saved.
    func importAllFlowHRVSessions() async {
        guard let flowResult = flowHRVResult else { return log("ERROR: flowHRVResult is nil") }
        logImportInventory(flowResult)
        guard let newSessions = await sessionsToImport(flowResult), !Task.isCancelled else { return }
        isSavingBatch = true
        batchImportProgress = (0, newSessions.count)
        let startTime = Date()
        switch await analyzeFlowSessions(newSessions, originalFileName: flowResult.originalFileName) {
        case .cancelled:
            endCancelledBatch()
        case .healthUnanswered:
            failBatch(String(localized: "Apple Health couldn't be read just now. Close this and try again.", bundle: LanguageManager.appBundle))
        case let .analyzed(sessions, failedCount):
            await saveFlowSessions(sessions, failedCount: failedCount, startTime: startTime)
        }
    }

    /// The new sessions, or nil (with the status saying so) when every one is
    /// already imported.
    private func sessionsToImport(
        _ flowResult: RRDataImporter.FlowHRVMultiSessionResult
    ) async -> [RRDataImporter.FlowHRVMultiSessionResult.SessionRRData]? {
        let newSessions = await newFlowSessions(flowResult)
        guard newSessions.isEmpty else { return newSessions }
        log("ERROR: No new sessions to import - all filtered as duplicates")
        importStatusMessage = String(localized: "All sessions already imported", bundle: LanguageManager.appBundle)
        return nil
    }

    private func logImportInventory(_ flowResult: RRDataImporter.FlowHRVMultiSessionResult) {
        log("=== IMPORT START ===")
        log("Total sessions in CSV: \(flowResult.sessions.count)")
        for (i, session) in flowResult.sessions.enumerated() {
            log("CSV[\(i)]: date=\(session.sessionDate) parsed=\(session.date) beats=\(session.beatCount)")
        }
        log("Archive has \(services.archive.store.entries.count) entries")
    }

    /// Filter to the sessions the archive holds no copy of, by the rule a
    /// single save applies (`SessionArchive.holdsCopy`: same type,
    /// overlapping span), so a workout or nap near an overnight never hides
    /// it. Worked out off the main actor.
    func newFlowSessions(
        _ flowResult: RRDataImporter.FlowHRVMultiSessionResult
    ) async -> [RRDataImporter.FlowHRVMultiSessionResult.SessionRRData] {
        log("=== DUPLICATE CHECK ===")
        let archive = services.archive
        let importer = importer
        let fileName = flowResult.originalFileName
        let sessions = flowResult.sessions
        let newSessions = await Task.detached(priority: .userInitiated) {
            sessions.filter { !archive.store.holdsCopy(of: importer.createSessionFromFlowHRVData($0, originalFileName: fileName)) }
        }.value
        log("New sessions after filter: \(newSessions.count) of \(sessions.count)")
        return newSessions
    }

    /// Each new session through the analysis pipeline, in order; stops at
    /// the first unanswered sleep read or at a cancellation.
    func analyzeFlowSessions(
        _ newSessions: [RRDataImporter.FlowHRVMultiSessionResult.SessionRRData], originalFileName: String
    ) async -> FlowAnalysis {
        log("=== ANALYSIS START ===")
        updateStatus(String(localized: "Preparing to import \(newSessions.count) sessions with full HRV analysis...", bundle: LanguageManager.appBundle))
        var analyzed: [HRVSession] = []
        var failedCount = 0
        for (index, sessionData) in newSessions.enumerated() {
            if Task.isCancelled { return .cancelled }
            batchImportProgress = (index + 1, newSessions.count)
            switch await analyzeImportedSession(sessionData, index: index, originalFileName: originalFileName) {
            case let .analyzed(session): analyzed.append(session)
            case .failed: failedCount += 1
            case .healthUnanswered: return .healthUnanswered
            }
        }
        log("Analyzed: \(analyzed.count) success, \(failedCount) failed")
        return Task.isCancelled ? .cancelled : .analyzed(sessions: analyzed, failedCount: failedCount)
    }

    /// The analysed batch in one write, which leaving the screen does not
    /// stop once it began; skipped when the screen was left before it.
    func saveFlowSessions(_ sessions: [HRVSession], failedCount: Int, startTime: Date) async {
        guard !Task.isCancelled else { return endCancelledBatch() }
        updateStatus(String(localized: "Saving \(sessions.count) sessions to archive...", bundle: LanguageManager.appBundle))
        do {
            let processed = try await writing { try await services.saveBatch(sessions) }
            log("Saved: \(processed), Unchanged: \(sessions.count - processed), Failed: \(failedCount), in \(Int(Date().timeIntervalSince(startTime)))s")
            if reportBatchOutcome(processed: processed, total: sessions.count, failed: failedCount) { await requestCloseAfterPause() }
        } catch {
            log("ERROR: Save failed: \(error)")
            failBatch(String(localized: "Failed to save sessions: \(error.localizedDescription)", bundle: LanguageManager.appBundle))
        }
    }

    // MARK: - One session of the batch

    /// Run the live HRV analysis pipeline on a single imported session.
    /// Only an overnight reads Apple Health sleep: its window is chosen within
    /// it. A workout, nap or quick reading keeps its exported type and is
    /// analysed whole.
    func analyzeImportedSession(
        _ sessionData: RRDataImporter.FlowHRVMultiSessionResult.SessionRRData, index: Int, originalFileName: String
    ) async -> ImportedAnalysis {
        log("Analyzing[\(index)]: \(sessionData.sessionDate) with \(sessionData.beatCount) beats")
        var session = importer.createSessionFromFlowHRVData(sessionData, originalFileName: originalFileName)
        guard let series = session.rrSeries else {
            log("  FAILED: No RR series")
            return .failed
        }
        guard let sleep = await sleepWindow(of: session, sessionData: sessionData) else { return .healthUnanswered }
        session.artifactFlags = await Self.detectArtifacts(in: series)
        guard let analysisResult = await services.analyze(session, sleep) else {
            log("  FAILED: not enough clean data to analyse")
            return .failed
        }
        logWindow(analysisResult)
        return .analyzed(Self.completed(session, with: analysisResult))
    }

    /// The analysed session, left unscored: `SessionImport.saveBatch` scores
    /// it against the nights before it.
    private static func completed(_ session: HRVSession, with result: HRVAnalysisResult) -> HRVSession {
        var completed = session
        completed.analysisResult = result
        completed.state = .complete
        completed.recoveryScore = nil
        debugLog("[Import]   SUCCESS: RMSSD=\(String(format: "%.1f", locale: LanguageManager.appLocale, result.timeDomain.rmssd))")
        return completed
    }

    /// The whole recording for anything but an overnight, whose window is
    /// its Apple Health sleep (`sleepBounds`); nil when that read went
    /// unanswered.
    private func sleepWindow(
        of session: HRVSession, sessionData: RRDataImporter.FlowHRVMultiSessionResult.SessionRRData
    ) async -> ImportSleepWindow.Offsets? {
        guard session.sessionType == .overnight else { return ImportSleepWindow.Offsets() }
        return await sleepBounds(for: sessionData)
    }

    /// HealthKit sleep boundaries for the imported recording, as offsets into
    /// it. Both nil means we use the full recording as the sleep period, which
    /// is what an answer of none gives (`TrainingHealthQueries.answersAsNone`).
    /// Nil when the read failed or timed out: archiving the whole recording as
    /// sleep would keep wrong bounds for a night Health may have.
    private func sleepBounds(for sessionData: RRDataImporter.FlowHRVMultiSessionResult.SessionRRData) async -> ImportSleepWindow.Offsets? {
        let sessionStartDate = sessionData.date
        let sessionEndDate = sessionStartDate.addingTimeInterval(Double(sessionData.rrIntervals.reduce(0, +)) / 1000.0)
        do {
            let sleepData = try await services.readSleep(sessionStartDate, sessionEndDate)
            return offsets(of: sleepData, from: sessionStartDate)
        } catch {
            return noSleepBounds(failedWith: error)
        }
    }

    /// The whole recording as the sleep period for a read answered with
    /// none; nil, logged as stopping the import, for any other error.
    private func noSleepBounds(failedWith error: any Error) -> ImportSleepWindow.Offsets? {
        guard TrainingHealthQueries.answersAsNone(error) else {
            log("  Apple Health ERROR: could not read sleep data (\(error.localizedDescription)) - import stopped, nothing saved")
            return nil
        }
        log("  Apple Health has no sleep data to read (\(error.localizedDescription)) - using full recording as sleep period")
        return ImportSleepWindow.Offsets()
    }

    /// Convert HealthKit's absolute sleep boundaries into offsets into the
    /// recording, logging each as it goes. The arithmetic lives in
    /// `ImportSleepWindow` so it can be tested: a bare `Int64(interval * 1000)`
    /// traps on a non-finite or out-of-range date, and its inputs come from a
    /// file the user supplied. What stays here is the logging.
    private func offsets(of sleepData: SleepData, from sessionStartDate: Date) -> ImportSleepWindow.Offsets {
        let window = ImportSleepWindow.offsets(
            sleepStart: sleepData.sleepStart, sleepEnd: sleepData.sleepEnd, recordingStart: sessionStartDate, note: { log($0) }
        )
        if let startMs = window.startMs, let sleepStart = sleepData.sleepStart {
            log("  Apple Health sleep start: \(sleepStart) (\(startMs / 60000) min into recording)")
        }
        if let wakeMs = window.wakeMs, let sleepEnd = sleepData.sleepEnd {
            log("  Apple Health wake time: \(sleepEnd) (\(wakeMs / 60000) min into recording)")
        }
        if window.startMs == nil, window.wakeMs == nil {
            log("  Apple Health: NO SLEEP DATA for this date - using full recording as sleep period")
        }
        return window
    }

    /// Which slice the pipeline read, from the result's window metadata.
    private func logWindow(_ result: HRVAnalysisResult) {
        guard let position = result.windowRelativePosition else {
            log("  Window: \(result.windowSelectionReason ?? "whole recording")")
            return
        }
        log("  Window found: \(result.windowSelectionReason ?? ""), position: \(String(format: "%.0f", locale: LanguageManager.appLocale, position * 100))%")
    }
}

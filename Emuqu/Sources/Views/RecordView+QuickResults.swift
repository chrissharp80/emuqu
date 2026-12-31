// A finished quick reading: its results card, the full report cover, and
// what its Discard and Done do.

import SwiftUI

extension RecordView {
    /// Results Preview (for streaming readings) - tap to see full report
    @ViewBuilder
    var quickResultsSection: some View {
        if let session = sessionState.currentSession,
           session.state == .complete,
           !sessionState.needsAcceptance,
           let result = session.analysisResult {
            QuickResultsCard(
                session: session,
                result: result,
                baselineNights: collector.baselineTracker.daysCollected,
                adviceLoad: .about(session, live: TrainingLoadRegistry.live(from: dependencies.analysis.trainingMetricsCache, reading: session)),
                onViewReport: { presentQuickReport(session: session, result: result) },
                onDone: clearFinishedQuickReading
            )
        }
    }

    func presentQuickReport(session: HRVSession, result: HRVAnalysisResult) {
        Task {
            cachedRecentSessions = await collector.recentSessionsAsync(
                limit: MorningResultsView.recentSessionsContextLimit, before: session.startDate)
            quickPresentation = ResultsPresentation(session: session, result: result)
        }
    }

    /// Done on a finished quick reading, from the card or the report. The
    /// reading was archived with its tags as it stopped and edits made in the
    /// report are written as they happen, so Done saves nothing more; above
    /// all it does not score it: a quick reading carries no recovery score or
    /// sleep and vitals snapshots (see `analyzeStreamingData`).
    func clearFinishedQuickReading() {
        collector.control.resetSession()
        selectedTags.removeAll()
        sessionNotes = ""
        selectedSessionType = nil
    }

    func quickCover(_ presentation: ResultsPresentation) -> some View {
        NavigationStack {
            withErrorAlert(withTagSaveFailureAlert(quickResults(presentation), shown: true), shown: true)
                .toolbar { quickDoneToolbar }
                .alert(String(localized: "Couldn't delete this reading. Try again.", bundle: LanguageManager.appBundle), isPresented: $quickDiscardFailed) {
                    quickDiscardFailedActions
                }
        }
    }

    private var quickDiscardFailedActions: some View {
        Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) {}
    }

    func quickResults(_ presentation: ResultsPresentation) -> some View {
        let session = presentation.session
        return MorningResultsView(
            session: session,
            result: presentation.result,
            recentSessions: cachedRecentSessions,
            onDiscard: { discardQuickReading(session) },
            discardMessage: String(localized: "This moves the reading to the Trash. You can restore it from Settings → More settings → iCloud & Data → Trash.", bundle: LanguageManager.appBundle),
            onUpdateTags: { saveReportTags($0, notes: $1, sessionId: session.id) },
            onUpdateSleep: { dependencies.collection.reanalysisService.updateSessionSleepBoundaries(sessionId: session.id, sleepData: $0) }
        )
    }

    /// A delete that fails keeps the report open over the reading, which is
    /// still archived, and says so; the user can try again.
    func discardQuickReading(_ session: HRVSession) {
        Task {
            do {
                try await dependencies.storage.sessionDeletion.moveToTrash(session.id)
            } catch {
                debugLog("[RecordView] ⚠️ Failed to delete discarded session \(session.id.uuidString.prefix(8)): \(error)", level: .warning)
                quickDiscardFailed = true
                return
            }
            resetAfterQuickReading()
        }
    }

    func resetAfterQuickReading() {
        quickPresentation = nil
        clearFinishedQuickReading()
    }

    /// The report's Done: the same as the card's (`clearFinishedQuickReading`).
    var quickDoneToolbar: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button(String(localized: "Done", bundle: LanguageManager.appBundle), action: resetAfterQuickReading)
        }
    }
}

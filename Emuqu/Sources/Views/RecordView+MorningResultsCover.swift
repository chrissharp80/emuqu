// The full-screen morning results report over the Record tab, and what its
// discard, manual window, sleep edit and Done do.

import SwiftUI

extension RecordView {
    func morningCover(_ presentation: ResultsPresentation) -> some View {
        NavigationStack {
            withErrorAlert(withTagSaveFailureAlert(morningResultsWithAlert(presentation), shown: true), shown: true)
                .toolbar { morningDoneToolbar }
        }
    }

    func morningResultsWithAlert(_ presentation: ResultsPresentation) -> some View {
        morningResults(presentation)
            .alert(sleepEditFailedTitle, isPresented: $sleepEditSaveFailed) {
                Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) {}
            } message: {
                Text(String(localized: "Your timeline change couldn't be stored. Please try again.", bundle: LanguageManager.appBundle))
            }
    }

    var sleepEditFailedTitle: String {
        String(localized: "Sleep edit not saved", bundle: LanguageManager.appBundle)
    }

    func morningResults(_ presentation: ResultsPresentation) -> some View {
        let session = presentation.session
        return MorningResultsView(
            session: session,
            result: presentation.result,
            recentSessions: cachedRecentSessions,
            onDiscard: { dismissMorningReading() },
            discardMessage: readingDiscardMessage,
            onReanalyze: { await dependencies.collection.sessionReanalysis.reanalyzeSession($0, method: $1) },
            onUpdateTags: { saveReportTags($0, notes: $1, sessionId: session.id) },
            onReanalyzeAt: { await dependencies.collection.reanalysisService.reanalyzeAtPosition(session, targetMs: $0) },
            onApplyManualResult: { await applyManualMorningResult($0, to: session) },
            onUpdateSleep: { dependencies.collection.reanalysisService.updateSessionSleepBoundaries(sessionId: session.id, sleepData: $0) },
            onAdjustSleep: { adjustMorningSleep($0, for: session) },
            onUnlinkSegment: { await dependencies.collection.reanalysisService.unlinkSegment(segmentId: $0, fromSession: session.id) },
            linkedSegments: presentation.linkedSegments
        )
    }

    func dismissMorningReading() {
        discardMorningReading()
        morningPresentation = nil
    }

    /// The morning sheet must not only preview a manual window but
    /// apply it: a choice held in `@State` only never
    /// recomputes the score. Persisting through `ReanalysisService` makes
    /// `windowUserAdjusted` + `recoveryScore` stick.
    func applyManualMorningResult(_ manualResult: HRVAnalysisResult, to session: HRVSession) async -> HRVSession? {
        await dependencies.collection.reanalysisService.applyManualAnalysis(session, result: manualResult)
    }

    /// Surfaces persist failure (see DashboardV2View's onAdjust note) once
    /// the off-main save reports that nothing was stored.
    func adjustMorningSleep(_ sleepData: SleepData, for session: HRVSession) {
        let save = dependencies.collection.reanalysisService.updateSessionSleepBoundaries(
            sessionId: session.id, sleepData: sleepData, isUserAdjustment: true
        )
        Task {
            guard await !save.value else { return }
            sleepEditSaveFailed = true
        }
    }

    var morningDoneToolbar: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button(String(localized: "Done", bundle: LanguageManager.appBundle), action: finishMorningReading)
        }
    }

    func finishMorningReading() {
        acceptSession()
        morningPresentation = nil
    }
}

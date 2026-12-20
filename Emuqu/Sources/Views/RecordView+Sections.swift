import SwiftUI

// MARK: - RecordView Sections

extension RecordView {
    // MARK: - Acceptance Section

    var acceptanceSection: some View {
        VStack(spacing: 12) {
            Text(String(localized: "Save this reading?", bundle: LanguageManager.appBundle))
                .font(.headline)

            Text(String(localized: "Accepting saves this reading to your history.", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.textSecondary)
                .multilineTextAlignment(.center)

            acceptanceButtons
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    private var acceptanceButtons: some View {
        HStack(spacing: 12) {
            readingDiscardButton

            Button(action: acceptSession) {
                Label(String(localized: "Save", bundle: LanguageManager.appBundle), systemImage: "checkmark")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    /// What Discard does to a reading awaiting review (`rejectSession`): one
    /// saved for review moves to the Trash and leaves the baseline; a night
    /// that was archived before the review is left as it was. The acceptance
    /// card and the morning report say it with the same words. A recording the
    /// archive folded into a night it already held cannot be taken back out
    /// of that night, and the message says so instead.
    var readingDiscardMessage: String {
        if sessionState.reviewFoldedIntoSessionId != nil {
            return String(
                localized: "This recording was added to a night already in your history, and that cannot be undone here. Discarding clears this review; the night stays in your history with this recording in it. To remove it, delete the night from History.",
                bundle: LanguageManager.appBundle
            )
        }
        return String(
            localized: "This discards the reading and leaves it out of your baseline. If it was already saved, it moves to the Trash, where you can restore it from Settings → iCloud & Data → Trash. A night that was in your history before this recording stays as it was.",
            bundle: LanguageManager.appBundle
        )
    }

    /// Discard asks first, and says what it does to the saved copy.
    private var readingDiscardButton: some View {
        Button(role: .destructive) {
            confirmingReadingDiscard = true
        } label: {
            Label(String(localized: "Discard", bundle: LanguageManager.appBundle), systemImage: "trash")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(.red)
        .confirmationDialog(
            String(localized: "Discard this reading?", bundle: LanguageManager.appBundle),
            isPresented: $confirmingReadingDiscard,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Discard", bundle: LanguageManager.appBundle), role: .destructive, action: rejectSession)
        } message: {
            Text(readingDiscardMessage)
        }
    }

    // MARK: - Body sections
    // MARK: - Record stack sections
    //
    // One property per child of the stack, in the order they render. Each keeps
    // its original guard conditions and its original explanatory comment; only
    // the enclosing declaration is new.

    /// Step 1: Session Type Picker (hidden during active sessions)
    @ViewBuilder
    var sessionTypeSection: some View {
        if !isSessionActive {
            RecordSessionSelector(selectedSessionType: $selectedSessionType)
        }
    }

    /// Selected session indicator with "Change" button
    @ViewBuilder
    var selectedSessionSection: some View {
        if selectedSessionType != nil, !isSessionActive {
            RecordSelectedSessionHeader(
                selectedSessionType: selectedSessionType,
                onChange: clearSelectedSession
            )
        }
    }

    /// Reading-type tag picker — pre-session ("flag this as
    /// 'sick' / 'late caffeine' before I start") so the
    /// selected tags persist onto the session when it is
    /// saved: `persistTagsAndNotes` for a quick reading (at
    /// stop) or one awaiting acceptance, `preSessionTagged`
    /// for an overnight or nap (at auto-accept). They are
    /// held in this view's state until then. Same gating
    /// as `RecordSelectedSessionHeader` above so tags only
    /// appear once the user has committed to a session
    /// type; hidden the moment recording starts so the
    /// live HRV view stays clean.
    @ViewBuilder
    var preSessionTagSection: some View {
        if selectedSessionType != nil, !isSessionActive {
            ReadingTagSelector(
                selectedTags: selectedTags,
                onToggle: { toggleTag($0) },
                onMore: { showingTagPicker = true }
            )
        }
    }

    /// Step 2: Connection Section (any session type that records from the strap)
    /// Hidden during: overnight streaming, morning acceptance, or morning
    /// processing (which includes the strap download, `.fetchingDevice`)
    @ViewBuilder
    var connectionSection: some View {
        if selectedSessionType != nil, !streamingLifecycle.isOvernightStreaming,
           !sessionState.needsAcceptance, morningCoordination.morningStatus == nil {
            let needsConnection = [SessionType.overnight, .nap, .quick].contains(selectedSessionType)
            if needsConnection, !deviceStatus.isStreaming {
                ConnectionPanel(polarManager: collector.polarManager, selectedSessionType: selectedSessionType)
            }
        }
    }

    /// Recoverable data — shown whenever the strap holds data the app is missing, regardless of session type selection.
    /// This must be visible immediately after connecting so the user can recover crashed/orphaned sessions.
    /// Triggers on EITHER: a recording the app never downloaded (`hasUnrecoveredData`) OR one still running that
    /// no session owns (Recover stops it first). A recording already downloaded is the strap's backup, not missing data.
    @ViewBuilder
    var recoverableDataSection: some View {
        if deviceStatus.isDeviceConnected, collector.offersStrapRecovery, !fetchFailed, !sessionState.needsAcceptance, !deviceStatus.isStreaming, !sessionState.isCollecting, deviceStatus.fetchProgress == nil, morningCoordination.morningStatus == nil {
            RecoverableDataCard(
                deviceName: deviceStatus.connectedDeviceType?.displayName ?? String(localized: "Device", bundle: LanguageManager.appBundle),
                onRecover: panels.recoverStoredData,
                onDiscard: deleteStrapCopy,
                isDeleting: isDeletingStrapCopy
            )
        }
    }

    /// Step 3: Active session controls (connected + streaming/recording/paused).
    @ViewBuilder
    var activeSessionSection: some View {
        if deviceStatus.isDeviceConnected || streamingLifecycle.isPaused,
           morningCoordination.morningStatus == nil, selectedSessionType != nil {
            // These sections are hidden during quick streaming to keep the live view at
            // the top, but stay visible during overnight streaming / paused so the user
            // still sees the status UI.
            if !deviceStatus.isStreaming || streamingLifecycle.isOvernightStreaming || streamingLifecycle.isPaused {
                retryFetchSection
                continueRecoverySection
                overnightRecordingSectionIfSelected
            }
            quickReadingSectionIfSelected
        }
    }

    /// Retry Fetch Section (shown when fetch failed)
    @ViewBuilder
    var retryFetchSection: some View {
        if fetchFailed {
            RetryFetchCard(
                isRetrying: isRetrying,
                isConnected: deviceStatus.connectionState == .connected,
                // Surface the specific reason for the most recent failure so the user
                // picks the right next step. Polar SDK errors get humanised; anything
                // else falls back to the platform localizedDescription.
                errorReason: sessionState.lastError.map { PolarErrorMessages.humanize($0) },
                onRetry: retryFetch,
                onCancelRetry: cancelFetchRetry,
                onDismiss: dismissFailedFetch
            )
        }
    }

    func cancelFetchRetry() {
        collector.polarManager.recording.cancelActiveTransfer()
        isRetrying = false
    }

    func dismissFailedFetch() {
        fetchFailed = false
        collector.control.resetSession()
        selectedSessionType = nil
    }

    /// The interrupted-workout cards, outside `activeSessionSection`: they
    /// need neither a connected strap (the recovery card is what tells the
    /// user to connect it) nor a session type. Hidden only while a quick
    /// reading streams or the morning card runs, like the rest.
    @ViewBuilder
    var workoutRecoverySection: some View {
        if morningCoordination.morningStatus == nil,
           !deviceStatus.isStreaming || streamingLifecycle.isOvernightStreaming || streamingLifecycle.isPaused {
            strapRecoverySection
            recoveredWorkoutReviewSection
        }
    }

    /// Interrupted-workout recovery from
    /// the strap. Shows whenever a workout was
    /// recording when the app died (persisted state,
    /// not yet archived). Pulls the H10's complete
    /// on-device recording — no Lost Sessions
    /// disk-browsing, targeted at exactly this session.
    /// The manual "recover from strap" card hides once a
    /// recovery is pending review — otherwise both show and
    /// the user can trigger a second (junk) recovery.
    @ViewBuilder
    var strapRecoverySection: some View {
        if let workoutId = interruptedWorkoutId,
           morningCoordination.recoveredWorkoutReview == nil {
            workoutStrapRecoveryCard(sessionId: workoutId)
        }
    }

    /// Review/trim a just-recovered workout
    /// before keeping it. A crash can leave the strap
    /// recording long after you finish; this lets you
    /// drag the end back instead of a silent garbage save.
    @ViewBuilder
    var recoveredWorkoutReviewSection: some View {
        if let review = morningCoordination.recoveredWorkoutReview {
            RecoveredWorkoutReviewCard(
                review: review,
                failureMessage: recoveredWorkoutFailure,
                onSave: { keepRecoveredWorkout(review, endSec: $0) },
                onDiscard: { discardRecoveredWorkout(review) }
            )
        }
    }

    /// Continue Recovery card — positioned right before the recording
    /// section so both resume affordances are in the same visual area.
    @ViewBuilder
    var continueRecoverySection: some View {
        if (selectedSessionType == .overnight || selectedSessionType == .nap)
            && !streamingLifecycle.isOvernightStreaming && !streamingLifecycle.isPaused,
            let recentSession = sessionState.recentPausedSession {
            panels.continueRecoveryCard(session: recentSession)
        }
    }

    @ViewBuilder
    var overnightRecordingSectionIfSelected: some View {
        if selectedSessionType == .overnight || selectedSessionType == .nap {
            panels.overnightRecordingSection
        }
    }

    /// Quick Reading Section
    @ViewBuilder
    var quickReadingSectionIfSelected: some View {
        if selectedSessionType == .quick {
            panels.quickReadingSection
        }
    }

    /// Morning Processing Card (shown during stop -> analyze flow)
    @ViewBuilder
    var morningProcessingSection: some View {
        if let status = morningCoordination.morningStatus {
            MorningProcessingCard(
                status: status,
                onSkipDeviceFetch: {
                    collector.overnightRun.deviceFetchPolicy = .skipByUser
                    collector.polarManager.recording.cancelActiveTransfer()
                },
                onSkipSleepWait: {
                    collector.morningProcessingService.skipSleepWait = true
                }
            )
        }
    }

    /// Live Data Section (when quick streaming only - not overnight)
    /// Guard with morningStatus == nil to prevent flashing during
    /// the stop-overnight → morning-processing transition.
    @ViewBuilder
    var liveDataSection: some View {
        if deviceStatus.isStreaming, !streamingLifecycle.isOvernightStreaming, morningCoordination.morningStatus == nil {
            LiveDataPanel(polarManager: collector.polarManager)
        }
    }

    /// Verification Section (when pending acceptance)
    @ViewBuilder
    var verificationSectionIfPending: some View {
        if let verification = sessionState.verificationResult {
            RecordVerificationSection(
                verification: verification,
                recoveryWindow: sessionState.recoveryWindow,
                limits: verificationLimits
            )
        }
    }

    /// The limits the shown result was verified against: a quick reading by
    /// the relaxed streaming verifier (the only one that verifies `.quick`
    /// sessions), everything else by the overnight one.
    private var verificationLimits: Verification.Config {
        sessionState.currentSession?.sessionType == .quick
            ? collector.streamingVerification.config
            : collector.verification.config
    }

    /// Results Preview for quick readings (tap to see full results)
    /// Overnight/nap sessions auto-accept and navigate to Dashboard.
    @ViewBuilder
    var morningResultsPreviewSection: some View {
        if sessionState.needsAcceptance,
           let session = sessionState.currentSession,
           let result = session.analysisResult,
           session.sessionType != .overnight,
           session.sessionType != .nap {
            morningResultsPreview(session: session, result: result)
        }
    }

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

    /// Acceptance: quick readings need Save/Discard
    /// Overnight/nap sessions auto-accept via onChange handler.
    @ViewBuilder
    var acceptanceSectionIfNeeded: some View {
        if sessionState.needsAcceptance,
           let sessionType = sessionState.currentSession?.sessionType,
           sessionType != .overnight,
           sessionType != .nap {
            acceptanceSection
        }
    }

    // MARK: - Results covers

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
            discardMessage: String(localized: "This moves the reading to the Trash. You can restore it from Settings → iCloud & Data → Trash.", bundle: LanguageManager.appBundle),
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

    // MARK: - Callbacks
    //
    // Each of these would, as an inline closure, put its enclosing
    // view one level past the spec nesting limit. Lifting the closure out is
    // the flattening; the call sites above read as the intent.

    func scrollToTop(_ proxy: ScrollViewProxy) {
        withAnimation { proxy.scrollTo("recordTop", anchor: .top) }
    }

    func clearSelectedSession() {
        withAnimation { selectedSessionType = nil }
    }

    /// A Save that stored nothing keeps the card up (`retrimRecoveredWorkout`)
    /// and the card says so, rather than the tap appearing to do nothing.
    func keepRecoveredWorkout(_ review: MorningCoordination.RecoveredWorkoutReview, endSec: Double) {
        interruptedWorkoutId = nil
        recoveredWorkoutFailure = nil
        Task {
            let closed = await collector.recovery.retrimRecoveredWorkout(sessionId: review.sessionId, endSec: endSec)
            if !closed {
                recoveredWorkoutFailure = String(localized: "Couldn't save the trimmed workout. Try again.", bundle: LanguageManager.appBundle)
            }
        }
    }

    /// The same for a Discard whose delete failed.
    func discardRecoveredWorkout(_ review: MorningCoordination.RecoveredWorkoutReview) {
        interruptedWorkoutId = nil
        recoveredWorkoutFailure = nil
        if !collector.recovery.discardRecoveredWorkout(sessionId: review.sessionId) {
            recoveredWorkoutFailure = String(localized: "Couldn't delete this workout. Try again.", bundle: LanguageManager.appBundle)
        }
    }
}

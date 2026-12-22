import SwiftUI

/// Recording view for HRV data collection - supports both overnight H10 recording and quick streaming
struct RecordView: View {
    @Environment(\.dependencies) var dependencies
    @Environment(RRCollector.self) var collector
    // Direct sub-object observation. Recording state lives on these
    // @Observable sub-objects, not on `RRCollector`; holding them here shows
    // which object each read depends on. Recording-state reads in this view
    // (and its extensions) go through these references.
    @Environment(DeviceStatus.self) var deviceStatus
    @Environment(StreamingLifecycle.self) var streamingLifecycle
    @Environment(SessionState.self) var sessionState
    @Environment(MorningCoordination.self) var morningCoordination
    @Environment(SettingsManager.self) var settingsManager
    @Binding var selectedTab: MainTabView.Tab
    var scrollToTopToken: UUID = .init()
    @State var selectedTags: Set<ReadingTag> = []
    @State var showingTagPicker = false
    @State var sessionNotes = ""
    @State private var showingError = false
    @HeapState var morningPresentation: ResultsPresentation?
    @HeapState var quickPresentation: ResultsPresentation?
    /// The Marco Altini moment. While
    /// `pendingMorningPresentation` is non-nil, the PreScorePromptView
    /// (full-screen) gates the score reveal. On prompt completion, the
    /// answers are persisted to the session's morning-feeling tags and
    /// `morningPresentation` is set, triggering the actual results sheet.
    @HeapState var pendingMorningPresentation: ResultsPresentation?
    /// The morning feeling, asked before the night's score is first shown:
    /// from the Stop, while the strap downloads and the night is analysed,
    /// or, for a night that reached review another way, once it is ready
    /// (`routeOvernightAcceptance`).
    @State var morningFeeling: MorningFeelingAsk?
    @State var fetchFailed = false
    @State var isRetrying = false
    @State var showingDiscardConfirm = false
    /// The acceptance card's Discard waiting for confirmation.
    @State var confirmingReadingDiscard = false
    @State var isDiscarding = false
    /// The Recover card's delete is waiting on the strap.
    @State var isDeletingStrapCopy = false
    /// Sleep timeline edit failed to persist (see
    /// DashboardV2View.sleepEditSaveFailed).
    @State var sleepEditSaveFailed = false
    /// Discarding a quick reading from its report failed to delete it.
    @State var quickDiscardFailed = false
    /// Why a tag or note edit on an archived reading was not stored; drives
    /// the "Couldn't save" alert (`withTagSaveFailureAlert`). Nil when there is
    /// nothing to report.
    @State var tagSaveFailureMessage: String?
    @State var selectedSessionType: SessionType? = .overnight
    @State var cachedRecentSessions: [HRVSession] = []
    /// Interrupted-workout (crash) recover-from-strap UI state.
    @State private var isRecoveringWorkout = false
    @State private var workoutRecoverMessage: String?
    /// Loaded once on appear (NOT per-render — it scans backup headers) so the
    /// recovery card shows even when the crash flag is missing.
    @State var interruptedWorkoutId: UUID?
    /// Why the recovered-workout card's last Save or Discard stored nothing;
    /// shown on the card, cleared by the next tap.
    @State var recoveredWorkoutFailure: String?
    @State var breathingAudio: BreathingAudioManager

    /// Captures session + result at presentation time so the fullScreenCover content
    /// never reads a stale/nil sessionState.currentSession. Eliminates the race condition
    /// where currentSession becomes nil between trigger and SwiftUI content evaluation.
    ///
    /// `linkedSegments` is read once, off the main actor, before the report is
    /// presented: reading it retrieves (reads, decrypts, decodes) every linked
    /// session, which the cover's content would otherwise repeat on the main
    /// thread each time this view re-renders.
    ///
    /// The session and result are kept on the heap (`HeapValue`): a cover's
    /// `Binding` holds a copy of its item, and inline they would make this view
    /// several kilobytes larger in every stack copy of it (see `HeapState`).
    struct ResultsPresentation: Identifiable {
        let id: UUID
        private let storage: HeapValue<(session: HRVSession, result: HRVAnalysisResult)>
        let linkedSegments: [LinkedSegmentInfo]?
        var session: HRVSession { storage.value.session }
        var result: HRVAnalysisResult { storage.value.result }
        init(session: HRVSession, result: HRVAnalysisResult, linkedSegments: [LinkedSegmentInfo]? = nil) {
            id = session.id
            storage = HeapValue((session, result))
            self.linkedSegments = linkedSegments
        }
    }

    enum ExtendedCaptureMode: String, CaseIterable, Identifiable {
        case streaming
        case internalCapture
        case both

        var id: String {
            rawValue
        }

        var title: String {
            switch self {
            case .streaming: String(localized: "Streaming", bundle: LanguageManager.appBundle)
            case .internalCapture: String(localized: "Internal", bundle: LanguageManager.appBundle)
            case .both: String(localized: "Both", bundle: LanguageManager.appBundle)
            }
        }
    }

    @State var extendedCaptureMode: ExtendedCaptureMode = .both

    var body: some View {
        recordSurface
            // SessionState is @Observable, so there is no `$lastError`. Key the
            // change on a String projection because `Error?` is not Equatable.
            .onChange(of: sessionState.lastError.map { String(describing: $0) }) { _, newError in
                presentErrorIfActionable(newError)
            }
            .onChange(of: sessionState.needsAcceptance, initial: true) { _, needsAcceptance in
                routeOvernightAcceptance(needsAcceptance)
            }
            .onChange(of: morningFeeling != nil, initial: true) { _, pending in
                sessionState.morningFeelingPending = pending
            }
            .onAppear { restoreCaptureMode() }
            // A Verity Sense can't do `.both`; if it connects while that mode is
            // selected (e.g. carried over from an H10 default), fall back to a
            // valid choice so the segmented picker doesn't render with no selection.
            .onChange(of: deviceStatus.connectedDeviceType) { _, _ in coerceCaptureModeForDevice() }
    }

    /// The scroll surface plus everything it can present over itself. The
    /// tag-save failure and error alerts show here only while no cover is up
    /// (an alert cannot appear over a full-screen cover); each cover carries
    /// its own.
    private var recordSurface: some View {
        // Sections and cards are held in AnyView so the body stays small; see `HeapState`.
        withErrorAlert(withTagSaveFailureAlert(AnyView(recordScroll), shown: !isResultsCoverPresented), shown: !isResultsCoverPresented)
            .navigationTitle(String(localized: "Record", bundle: LanguageManager.appBundle))
            .background(AppTheme.background)
            .sheet(isPresented: $showingTagPicker) { tagPickerSheet }
            .fullScreenCover(item: $pendingMorningPresentation) { preScoreCover($0) }
            .fullScreenCover(isPresented: askingMorningFeeling) { morningFeelingCover }
            .fullScreenCover(item: $morningPresentation) { morningCover($0) }
            .fullScreenCover(item: $quickPresentation) { quickCover($0) }
    }

    private var isResultsCoverPresented: Bool {
        pendingMorningPresentation != nil || morningFeeling?.isAsking == true || morningPresentation != nil || quickPresentation != nil
    }

    // MARK: - Body structure
    //
    // `body` is split into the scroll container, the stack of sections, and
    // one property per section. Every section is a computed property on this
    // same struct, so view identity and @State ownership are unaffected — no
    // child structs, no state held elsewhere.

    private var recordScroll: some View {
        ScrollViewReader { scrollProxy in
            ScrollView { recordStack }
                .onChange(of: scrollToTopToken) { scrollToTop(scrollProxy) }
                .task { await resolveInterruptedWorkout() }
        }
    }

    private var recordStack: some View {
        // Each section is held in an AnyView: thirteen sections nested in one
        // VStack make a view type deep enough that resolving it takes a large
        // share of an iPhone's main-thread stack in Debug builds.
        VStack(spacing: 20) {
            AnyView(sessionTypeSection)
            AnyView(selectedSessionSection)
            AnyView(preSessionTagSection)
            AnyView(connectionSection)
            AnyView(recoverableDataSection)
            AnyView(workoutRecoverySection)
            AnyView(activeSessionSection)
            AnyView(morningProcessingSection)
            AnyView(liveDataSection)
            AnyView(verificationSectionIfPending)
            AnyView(morningResultsPreviewSection)
            AnyView(quickResultsSection)
            AnyView(acceptanceSectionIfNeeded)
        }
        .padding()
        .id("recordTop")
    }

    /// Resolve an interrupted workout once on appear.
    private func resolveInterruptedWorkout() async {
        // Flag OR newest un-archived workout backup, so the recovery card shows
        // even when the crash flag did not persist. Off-main: the scan
        // does per-backup disk I/O and would block the main thread here.
        interruptedWorkoutId = await collector.recovery.findInterruptedWorkoutSessionId()
    }

    // MARK: - Sheets and covers

    private var tagPickerSheet: some View {
        TagPickerSheet(
            selectedTags: $selectedTags,
            availableTags: settingsManager.settings.allTags
        )
    }

    /// The pre-score subjective prompt fires BEFORE the
    /// morning-results sheet. Captures feeling / soreness / motivation and gates
    /// the score reveal. Skipping still gates the reveal — there is no bypass.
    private func preScoreCover(_ pending: ResultsPresentation) -> some View {
        withErrorAlert(PreScorePromptView { answers, _ in
            // Persist answers as morning-feeling tags on the session. Even on skip
            // we hand off to the score reveal — the prompt is mandatory to appear,
            // never mandatory to answer.
            applyMorningFeelingAnswers(answers, to: pending.session)
            pendingMorningPresentation = nil
            morningPresentation = pending
        }, shown: true)
    }

    /// Shown while the morning feeling is asked. Dismissed only by the
    /// prompt's own answer or skip.
    private var askingMorningFeeling: Binding<Bool> {
        Binding(get: { morningFeeling?.isAsking == true }, set: { _ in })
    }

    /// Answered or skipped, the answer is kept for the night it was asked
    /// for, and the night goes on to its score if it is ready; if not, the
    /// processing card shows until it is.
    private var morningFeelingCover: some View {
        withErrorAlert(PreScorePromptView { answers, _ in
            guard case let .asking(nightId) = morningFeeling else { return }
            guard sessionState.currentSession?.id == nightId else {
                // The night was accepted another way while the question was
                // open: the answer goes onto the archived night.
                storeMorningFeeling(answers, onArchivedNight: nightId)
                morningFeeling = nil
                selectedTab = .dashboard
                return
            }
            morningFeeling = .answered(answers, nightId: nightId)
            routeOvernightAcceptance(sessionState.needsAcceptance)
        }, shown: true)
    }

    /// The strap / session error alert, presented where the user is: on the
    /// screen while no report cover is up, on the cover while one is.
    /// Dismissing it in either place clears `showingError`.
    func withErrorAlert(_ content: some View, shown: Bool) -> some View {
        content.alert(
            String(localized: "Error", bundle: LanguageManager.appBundle),
            isPresented: Binding(get: { shown && showingError }, set: { showingError = $0 })
        ) {
            errorAlertActions
        } message: {
            errorAlertMessage
        }
    }

    @ViewBuilder
    private var errorAlertActions: some View {
        Button(String(localized: "OK", bundle: LanguageManager.appBundle), action: acknowledgeError)
    }

    /// A failed download keeps its Retry card, the error it names as the
    /// reason, and the session the card retries; the card's own Dismiss
    /// resets them. Otherwise a stale failed session is reset to idle, and
    /// the error is cleared so the same error raised again re-presents.
    private func acknowledgeError() {
        guard !fetchFailed else { return }
        if sessionState.currentSession?.state == .failed {
            collector.control.resetSession()
        }
        sessionState.lastError = nil
    }

    /// Humanise Polar SDK errors. Raw `PolarErrors` enum text
    /// ("PolarBleSdk.PolarErrors error 3.") gives the user no idea whether
    /// to retry or give up.
    @ViewBuilder
    private var errorAlertMessage: some View {
        if let error = sessionState.lastError {
            Text(PolarErrorMessages.humanize(error))
        } else {
            Text(String(localized: "Unknown error", bundle: LanguageManager.appBundle))
        }
    }

    // MARK: - Body event handlers

    private func presentErrorIfActionable(_ newError: String?) {
        // Don't show error popup during overnight streaming - user is asleep and can't act on it
        // Error will be visible when they wake up and try to get morning reading
        if newError != nil, !streamingLifecycle.isOvernightStreaming {
            showingError = true
        }
    }

    /// Also run when the view is first built (`initial: true`): a night
    /// finalised while this tab was never built (a paused session finalised
    /// at low battery) is already waiting for acceptance.
    ///
    /// The user is asked how they feel before the score is first shown, so
    /// the answer is not anchored to the number (`morningFeeling`): asked at
    /// the Stop, or here for a night with no feeling and no answer yet. The
    /// night is accepted and shown once it is answered or skipped, with the
    /// answer given for it stored on it.
    func routeOvernightAcceptance(_ needsAcceptance: Bool) {
        // Overnight/nap: go to Dashboard and auto-accept immediately.
        // Device fetch is inline (completed before score is shown),
        // so the score is final — no background refinement to wait for.
        guard let session = sessionState.currentSession else { return }
        switch Self.morningRoute(needsAcceptance: needsAcceptance, session: session, ask: morningFeeling) {
        case .none: return
        case .askFeelingFirst:
            // Asked from the Record tab, whatever tab the night ended on,
            // so the question is on screen before anything shows the score.
            selectedTab = .record
            morningFeeling = .asking(nightId: session.id)
        case .acceptAndShow:
            if case let .answered(answers, nightId) = morningFeeling, nightId == session.id {
                applyMorningFeelingAnswers(answers, to: session)
            }
            morningFeeling = nil
            selectedTab = .dashboard
            autoAcceptOvernight()
        }
    }

    /// The morning feeling question for one night.
    enum MorningFeelingAsk: Equatable {
        /// On screen.
        case asking(nightId: UUID)
        /// Answered or skipped (a nil feeling), not yet stored on the night.
        case answered(PreScorePromptView.Answers, nightId: UUID)

        var isAsking: Bool {
            if case .asking = self { true } else { false }
        }
    }

    /// What a finished reading awaiting acceptance leads to.
    enum MorningRoute: Equatable {
        /// Not a scored night or nap waiting for acceptance, or its feeling
        /// is on screen now.
        case none
        /// No feeling yet: ask it before the score is shown.
        case askFeelingFirst
        /// Accept the night and open the Dashboard on its score.
        case acceptAndShow
    }

    /// The feeling counts as given when the night holds one or the question
    /// asked for this night was answered or skipped; an answer given for
    /// another night does not count.
    nonisolated static func morningRoute(needsAcceptance: Bool, session: HRVSession, ask: MorningFeelingAsk?) -> MorningRoute {
        guard needsAcceptance, session.analysisResult != nil,
              session.sessionType == .overnight || session.sessionType == .nap else { return .none }
        switch ask {
        case .asking?: return .none
        case let .answered(_, nightId)? where nightId == session.id: return .acceptAndShow
        default: return session.morningFeeling == nil ? .askFeelingFirst : .acceptAndShow
        }
    }

    private func restoreCaptureMode() {
        // Restore capture mode from persisted state when returning to a paused session.
        if streamingLifecycle.isPaused, let useBackup = collector.recordingStore.captureMode() {
            extendedCaptureMode = useBackup ? .both : .streaming
        } else if !streamingLifecycle.isOvernightStreaming {
            // Load user's saved default capture mode preference
            extendedCaptureMode = ExtendedCaptureMode(rawValue: settingsManager.settings.defaultCaptureMode) ?? .both
        }
        coerceCaptureModeForDevice()
    }

    /// Snap `.both` to `.streaming` when a Verity Sense is connected — that strap
    /// can't stream and record internally at once, so `.both` isn't a real option
    /// for it (see `availableCaptureModes`). No-op for the H10.
    func coerceCaptureModeForDevice() {
        if deviceStatus.connectedDeviceType == .veritySense, extendedCaptureMode == .both {
            extendedCaptureMode = .streaming
        }
    }

    /// One-tap recovery of a crashed workout straight from the strap's
    /// on-device recording — no Lost Sessions disk-list, no junk.
    @ViewBuilder
    func workoutStrapRecoveryCard(sessionId _: UUID) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            workoutRecoverHeader
            Text(String(localized: "A workout was recording when the app closed. Connect the strap if you wore one — it may hold the full session — then recover here. (No need to dig through Lost Sessions.)", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            workoutRecoverError
            Button(action: startWorkoutRecovery) { workoutRecoverButtonLabel }
                .buttonStyle(.plain)
                .disabled(isRecoveringWorkout)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.terracotta.opacity(0.08))
        .overlay(workoutRecoverBorder)
        .cornerRadius(12)
    }

    private var workoutRecoverHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.heart.fill")
                .foregroundColor(AppTheme.terracotta)
            Text(String(localized: "Unfinished workout", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundColor(AppTheme.textPrimary)
        }
    }

    private var workoutRecoverBorder: some View {
        RoundedRectangle(cornerRadius: 12)
            .strokeBorder(AppTheme.terracotta.opacity(0.3), lineWidth: 1)
    }

    @ViewBuilder
    private var workoutRecoverError: some View {
        if let msg = workoutRecoverMessage {
            Text(msg)
                .font(.caption2)
                .foregroundColor(AppTheme.terracottaText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var workoutRecoverButtonLabel: some View {
        HStack(spacing: 6) {
            if isRecoveringWorkout { ProgressView().scaleEffect(0.7) }
            Text(isRecoveringWorkout
                ? String(localized: "Recovering\u{2026}", bundle: LanguageManager.appBundle)
                : String(localized: "Recover workout from strap", bundle: LanguageManager.appBundle))
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(AppTheme.primary)
        .foregroundColor(.white)
        .cornerRadius(8)
    }

    /// On success we stay on Record — the review/trim card then appears so the
    /// user can confirm/trim before keeping it, instead of jumping away to a
    /// silent archive.
    private func startWorkoutRecovery() {
        Task {
            isRecoveringWorkout = true
            workoutRecoverMessage = nil
            let recovered = await collector.recovery.recoverInterruptedWorkoutFromStrap()
            isRecoveringWorkout = false
            if recovered != nil {
                interruptedWorkoutId = nil
            } else {
                workoutRecoverMessage = String(localized: "Couldn't recover — make sure the strap is connected, then try again.", bundle: LanguageManager.appBundle)
            }
        }
    }

    /// Auto-accept overnight/nap session and clear UI state. The tags and
    /// notes picked before the night go onto the session the re-score
    /// archives (`scoreLatestVersion`), and only reach the archive that way;
    /// when that re-archive is not stored the user is told (`finishAutoAccept`).
    /// The selection is cleared either way, so it never lands on another night.
    ///
    /// The recorder is claimed from the tap until the review is cleared
    /// (`SessionState.RecorderClaim`): a night started while the archive
    /// read, the Health fetches and the re-archive run would otherwise be the
    /// session the review clears.
    func autoAcceptOvernight() {
        debugLog("[AutoAccept] autoAcceptOvernight called")
        let claim = sessionState.claimRecorder()
        Task {
            defer { sessionState.releaseRecorder(claim) }
            await autoAccept(sessionState.currentSession)
        }
    }

    /// The night on the review card is accepted against its own id: what is
    /// cleared at the end is that night's review only.
    private func autoAccept(_ session: HRVSession?) async {
        guard let session else {
            debugLog("[AutoAccept] currentSession is nil — skipping")
            return finishAutoAccept(of: nil, tagsStored: true)
        }
        guard isInArchive(session) else { return await acceptUnsavedNight(session) }
        let tagsStored = await scoreLatestVersion(of: session)
        finishAutoAccept(of: session.id, tagsStored: tagsStored)
    }

    /// Whether the night on the review card is in the archive: under its own
    /// id, or folded into a night the archive already held.
    private func isInArchive(_ session: HRVSession) -> Bool {
        collector.archive.store.exists(session.id) || sessionState.reviewFoldedIntoSessionId != nil
    }

    /// The save before review failed, so there is no archived night to
    /// re-score: the full acceptance archives it, with the tags and notes
    /// picked before the night. If that fails too, the night stays awaiting
    /// acceptance on the Record tab with the error shown (`acceptSession`
    /// sets `lastError`), and Save tries again; nothing is cleared.
    private func acceptUnsavedNight(_ session: HRVSession) async {
        debugLog("[AutoAccept] Night \(session.id.uuidString.prefix(8)) is not in the archive — running the full acceptance", level: .warning)
        await persistTagsAndNotes(for: session)
        do {
            try await collector.morning.acceptSession()
        } catch {
            debugLog("[AutoAccept] Acceptance failed — the night stays on the review card: \(error)", level: .error)
            selectedTab = .record
            return
        }
        selectedTags.removeAll()
        sessionNotes = ""
    }

    /// Leaves review and clears the pre-night selection: it belongs to this
    /// night only, so it must never carry over onto the next one. When the
    /// re-archive carrying the tags and notes the user picked was not stored,
    /// the tag-save failure alert says so first.
    private func finishAutoAccept(of sessionId: UUID?, tagsStored: Bool) {
        collector.morning.clearAcceptanceState(of: sessionId)
        if !tagsStored, !selectedTags.isEmpty || !sessionNotes.isEmpty {
            debugLog("[AutoAccept] Re-archive not stored — the pre-night tags and notes were not saved", level: .warning)
            tagSaveFailureMessage = String(localized: "The tags and notes you picked for this reading couldn't be saved. Add them again from History.", bundle: LanguageManager.appBundle)
        }
        selectedTags.removeAll()
        sessionNotes = ""
        debugLog("[AutoAccept] clearAcceptanceState done")
    }

    /// Read from the archive to get the latest version — background
    /// refinement may have archived a composite/device session under the same
    /// ID, superseding the streaming-only one. A night the archive folded into
    /// one it already held lives under that night's id, so that is the one
    /// re-scored and given the pre-night tags and notes.
    ///
    /// Off-main decode. `archive.retrieve` does a synchronous
    /// disk read + decrypt + full rrSeries JSON decode; this Task inherits the
    /// @MainActor view isolation, so a sync call would freeze the UI for the
    /// whole-night payload at wake time. `retrieveFullSessionAsync` runs it on
    /// a detached task.
    ///
    /// True when the re-scored session, carrying the pre-night tags and
    /// notes, was re-archived.
    private func scoreLatestVersion(of session: HRVSession) async -> Bool {
        debugLog("[AutoAccept] currentSession=\(session.id.uuidString.prefix(8)), source=\(session.dataSourceSummary?.selectedSource ?? "nil")")
        let archivedId = MorningSessionPipeline.archivedId(of: session, foldedInto: sessionState.reviewFoldedIntoSessionId)
        let retrieved = await collector.retrieveFullSessionAsync(archivedId)
        let latestSession = preSessionTagged(retrieved ?? session)
        debugLog("[AutoAccept] archive.retrieve(\(archivedId.uuidString.prefix(8))): \(retrieved == nil ? "FAILED — using in-memory session" : "OK"), source=\(latestSession.dataSourceSummary?.selectedSource ?? "nil")")
        return await collector.morning.updateCompositeRecoveryScore(for: latestSession, exportMetrics: true)
    }

}

extension RecordView {
    func scrollToTop(_ proxy: ScrollViewProxy) {
        withAnimation { proxy.scrollTo("recordTop", anchor: .top) }
    }
}

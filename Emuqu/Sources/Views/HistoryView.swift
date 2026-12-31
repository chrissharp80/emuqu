import QuickLook
import SwiftUI

/// History view showing all recorded sessions with filtering and delete
struct HistoryView: View {
    @Environment(\.dependencies) var dependencies
    @Environment(RRCollector.self) private var collector
    @Environment(ArchiveSignal.self) private var archiveSignal

    /// Not called: History deletes and saves tags itself
    /// (`SessionDeletion`, `saveTags`) so it can tell the user when either
    /// fails, which a `Void` closure cannot report.
    let onDelete: (HRVSession) -> Void
    let onUpdateTags: (HRVSession, [ReadingTag], String?) -> Void
    var onReanalyze: ((HRVSession, WindowSelectionMethod) async -> HRVSession?)?
    var scrollToTopToken: UUID = .init()

    @State private var viewModel: HistoryViewModel

    /// `archive` and `settingsManager` feed the list's view model, which
    /// is built once for the view's lifetime.
    init(
        archive: SessionArchive,
        settingsManager: SettingsManager,
        onDelete: @escaping (HRVSession) -> Void,
        onUpdateTags: @escaping (HRVSession, [ReadingTag], String?) -> Void,
        onReanalyze: ((HRVSession, WindowSelectionMethod) async -> HRVSession?)? = nil,
        scrollToTopToken: UUID = .init()
    ) {
        self.onDelete = onDelete
        self.onUpdateTags = onUpdateTags
        self.onReanalyze = onReanalyze
        self.scrollToTopToken = scrollToTopToken
        _viewModel = State(wrappedValue: HistoryViewModel(archive: archive, settingsProvider: { settingsManager.settingsSnapshot }))
    }

    @State private var deleteSessionId: UUID?
    @State private var showingDeleteAlert = false
    /// What went wrong with the user's last action (delete, tag save, sleep
    /// edit, opening a reading), shown over whichever surface is on top.
    @State private var failureMessage: String?
    @HeapState private var selectedSession: HRVSession?
    /// Set by the Edit Tags swipe: the night opens straight on its tools
    /// screen, where tags are edited. Cleared when the detail closes.
    @State private var openAtTools = false
    @State private var selectedLinkedSegments: [LinkedSegmentInfo]?
    /// The overnight sessions before the selected one, loaded with it.
    @State private var cachedRecentSessions: [HRVSession] = []
    /// Handle for the in-flight session-load Task.
    /// `loadAndSelect` is async (no disk I/O on the main
    /// thread), so there is a Task to track. We
    /// cancel it on `.onDisappear` so a user who taps a row, immediately
    /// pops back, and taps another row doesn't have a stale background
    /// load racing the new selection. Also prevents the old session
    /// from briefly flashing in if its decode finishes first.
    @State private var selectionTask: Task<Void, Never>?
    /// The last tag save started; the next one waits for it (`saveTags`).
    @State private var pendingTagSave: Task<Void, Never>?

    /// Entries currently visible (paginated slice of filteredEntries)
    private var visibleEntries: [SessionArchiveEntry] {
        Array(viewModel.filteredEntries.prefix(viewModel.displayLimit))
    }

    /// Whether there are more entries to load beyond the current page
    private var hasMore: Bool {
        viewModel.displayLimit < viewModel.filteredEntries.count
    }

    private static let monthYearStyle: Date.FormatStyle = .dateTime.month(.wide).year()

    /// Sections in reading order. Each carries its newest entry's date (the
    /// first one placed in it, as `filteredEntries` is newest first), which
    /// orders the month sections.
    private var groupedEntries: [(String, [SessionArchiveEntry])] {
        let sections = visibleEntries.reduce(into: [String: HistorySection]()) { sections, entry in
            let key = Self.sectionKey(for: entry.displayDate)
            sections[key, default: HistorySection(newest: entry.displayDate, entries: [])].entries.append(entry)
        }
        return sections.sorted(by: Self.sectionsInReadingOrder).map { ($0.key, $0.value.entries) }
    }

    private struct HistorySection {
        let newest: Date
        var entries: [SessionArchiveEntry]
    }

    /// The bucket an entry falls into. Named, not formatted, for the four recent
    /// buckets; anything older groups by month.
    private static func sectionKey(for date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) { return "This Week" }
        if let weekAgo = calendar.date(byAdding: .weekOfYear, value: -1, to: now),
           calendar.isDate(date, equalTo: weekAgo, toGranularity: .weekOfYear) {
            return "Last Week"
        }
        return date.formatted(Self.monthYearStyle.locale(LanguageManager.appLocale))
    }

    /// Named buckets first in their fixed order, then months newest-first.
    private static func sectionsInReadingOrder(
        _ first: (key: String, value: HistorySection),
        _ second: (key: String, value: HistorySection)
    ) -> Bool {
        let order = ["Today", "Yesterday", "This Week", "Last Week"]
        let idx1 = order.firstIndex(of: first.key) ?? Int.max
        let idx2 = order.firstIndex(of: second.key) ?? Int.max
        if idx1 != idx2 { return idx1 < idx2 }
        // Months, newest first.
        return first.value.newest > second.value.newest
    }

    /// Maps a grouping key (a stable English identifier also used as the
    /// section `id` and for order lookup) to a localized display title.
    /// Month-year keys (the fallback) are already locale-formatted, so
    /// they pass through unchanged.
    private func localizedSectionTitle(_ key: String) -> String {
        switch key {
        case "Today": return String(localized: "Today", bundle: LanguageManager.appBundle)
        case "Yesterday": return String(localized: "Yesterday", bundle: LanguageManager.appBundle)
        case "This Week": return String(localized: "This Week", bundle: LanguageManager.appBundle)
        case "Last Week": return String(localized: "Last Week", bundle: LanguageManager.appBundle)
        default: return key
        }
    }

    var body: some View {
        withHistoryLifecycle(historyStack)
    }

    private var historyStack: some View {
        VStack(spacing: 0) {
            filterHeader
            if viewModel.filteredEntries.isEmpty {
                emptyState
            } else {
                historyList
            }
        }
        .background(AppTheme.background.ignoresSafeArea())
        .navigationTitle(String(localized: "History", bundle: LanguageManager.appBundle))
    }

    /// Session-type filter, tag filter and the search field.
    private var filterHeader: some View {
        VStack(spacing: 0) {
            SessionTypeFilterBar(selection: $viewModel.selectedSessionType)
                .padding(.horizontal)
                .padding(.top, 8)
            tagFilterBar
                .padding(.horizontal)
                .padding(.vertical, 8)
            searchBar
                .padding(.horizontal)
                .padding(.bottom, 8)
        }
    }

    /// An explicit field rather than `.searchable`: this screen is pushed from
    /// the Dashboard's stack, and the system placement renders no field
    /// there, which would leave no way to search. A plain field in the header is
    /// visible on every iOS version and reachable by the UI suite.
    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(AppTheme.textTertiary)
            TextField(
                String(localized: "Search readings", bundle: LanguageManager.appBundle),
                text: $viewModel.searchText
            )
            .textFieldStyle(.plain)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .accessibilityIdentifier("history.search")
            if !viewModel.searchText.isEmpty { clearSearchButton }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(AppTheme.cardBackground))
    }

    private var clearSearchButton: some View {
        Button { viewModel.searchText = "" } label: {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(AppTheme.textTertiary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Clear search", bundle: LanguageManager.appBundle))
    }

    private var historyList: some View {
        ScrollViewReader { scrollProxy in
            historyEntryList
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .onChange(of: scrollToTopToken) { scrollToTop(scrollProxy) }
        }
    }

    /// Scrolls to the first section's header. The header carries the id, so
    /// the list needs no anchor row (an inset grouped list draws even a
    /// zero-height row as an empty capsule).
    private func scrollToTop(_ proxy: ScrollViewProxy) {
        guard let first = groupedEntries.first?.0 else { return }
        withAnimation { proxy.scrollTo(Self.sectionHeaderID(first), anchor: .top) }
    }

    private static func sectionHeaderID(_ section: String) -> String { "history.section.\(section)" }

    private var historyEntryList: some View {
        List {
            historyFromAnotherPhoneNotice
            entrySections
            loadMoreTrigger
        }
    }

    private var entrySections: some View {
        ForEach(groupedEntries, id: \.0) { section, sectionEntries in
            entrySection(section, entries: sectionEntries)
        }
    }

    private func entrySection(_ section: String, entries: [SessionArchiveEntry]) -> some View {
        Section {
            entryRows(entries)
        } header: {
            Text(localizedSectionTitle(section)).id(Self.sectionHeaderID(section))
        }
    }

    private func entryRows(_ entries: [SessionArchiveEntry]) -> some View {
        ForEach(entries, id: \.sessionId) { entry in
            entryRow(entry)
        }
    }

    private func entryRow(_ entry: SessionArchiveEntry) -> some View {
        withEntryActions(entryRowContent(entry), entry: entry)
    }

    private func entryRowContent(_ entry: SessionArchiveEntry) -> some View {
        EntryHistoryRow(
            entry: entry,
            linkedSegmentCount: viewModel.linkedSegmentCounts[entry.sessionId] ?? 0
        )
        .contentShape(Rectangle())
        .onTapGesture {
            openAtTools = false
            loadAndSelect(entry)
        }
        // The only route to a past reading's full detail. Rows carry one
        // shared identifier rather than a per-session one: a UI test knows it
        // seeded a reading, not which UUID the archive gave it.
        .accessibilityIdentifier("history.entryRow")
    }

    private func withEntryActions(_ content: some View, entry: SessionArchiveEntry) -> some View {
        content
            .swipeActions(edge: .trailing, allowsFullSwipe: false) { deleteEntryButton(entry) }
            .swipeActions(edge: .leading) { editTagsButton(entry) }
            .contextMenu { askFloButton(entry) }
    }

    /// Whether a tap on this row opens a night's report, whose tools screen
    /// edits tags — the same routing as `sessionDetail`: not a workout
    /// (fitness summary), and analysed (the index's RMSSD comes from the
    /// analysis result, so it is nil exactly when there is none).
    private static func opensTagEditor(_ entry: SessionArchiveEntry) -> Bool {
        entry.sessionType != .workout && entry.meanRMSSD != nil
    }

    private func deleteEntryButton(_ entry: SessionArchiveEntry) -> some View {
        Button(role: .destructive) {
            deleteSessionId = entry.sessionId
            showingDeleteAlert = true
        } label: {
            Label(String(localized: "Delete", bundle: LanguageManager.appBundle), systemImage: "trash")
        }
    }

    /// Offered only on rows whose detail view has the tag editor.
    @ViewBuilder
    private func editTagsButton(_ entry: SessionArchiveEntry) -> some View {
        if Self.opensTagEditor(entry) {
            Button {
                openAtTools = true
                loadAndSelect(entry)
            } label: {
                Label(String(localized: "Edit Tags", bundle: LanguageManager.appBundle), systemImage: "tag")
            }
            .tint(.blue)
        }
    }

    /// Hidden when the AI Assistant is off: the Flo tab doesn't exist then.
    @ViewBuilder
    private func askFloButton(_ entry: SessionArchiveEntry) -> some View {
        if dependencies.app.settingsManager.settings.enableAIAssistant {
            Button {
                askAssistantAbout(entry: entry)
            } label: {
                Label(String(localized: "Ask Flo about this session", bundle: LanguageManager.appBundle), systemImage: "sparkles")
            }
        }
    }

    /// Load-more trigger: appearing at the bottom pulls the next page.
    @ViewBuilder
    private var loadMoreTrigger: some View {
        // Load more trigger
        if hasMore {
            loadMoreSection
        }
    }

    private var loadMoreSection: some View {
        Section {
            loadMoreRow
        }
    }

    @ViewBuilder
    private var loadMoreRow: some View {
        HStack {
            Spacer()
            loadMoreProgress
            Spacer()
        }
        .padding(.vertical, 4)
        .onAppear {
            viewModel.loadMore()
        }
    }

    private var loadMoreProgress: some View {
        VStack(spacing: 6) {
            ProgressView()
            Text(String(localized: "\(visibleEntries.count) of \(viewModel.filteredEntries.count) readings", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.textTertiary)
        }
    }

    /// Delete confirmation, the archive refresh, cancelling the selection load
    /// on the way out, and the session detail, pushed onto the same stack.
    private func withHistoryLifecycle(_ content: some View) -> some View {
        withFailureAlert(withDeleteAlert(content), shown: selectedSession == nil)
            .onAppear { viewModel.refreshIfNeeded(archiveVersion: archiveSignal.version) }
            .onChange(of: archiveSignal.version) { viewModel.refreshIfNeeded(archiveVersion: archiveSignal.version) }
            .onDisappear { if selectedSession == nil { cancelInFlightWork() } }
            // Held in AnyView so the destination's type does not grow this
            // body past `ViewSizeTests`' limit.
            .navigationDestination(isPresented: detailShown) { AnyView(detailDestination) }
    }

    @ViewBuilder
    private var detailDestination: some View {
        if let session = selectedSession {
            withFailureAlert(sessionDetail(for: session), shown: true)
        }
    }

    /// Whether a session's detail is pushed; popping it clears the selection.
    private var detailShown: Binding<Bool> {
        Binding(get: { selectedSession != nil }, set: { if !$0 { selectedSession = nil; openAtTools = false } })
    }

    /// The failure alert, attached both to the list and to the pushed detail:
    /// an alert on the list cannot show while the detail covers it, so `shown`
    /// lets exactly one of the two present it.
    private func withFailureAlert(_ content: some View, shown: Bool) -> some View {
        content.alert(
            failureMessage ?? "",
            isPresented: Binding(get: { shown && failureMessage != nil }, set: { if !$0 { failureMessage = nil } })
        ) {
            Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) {}
        }
    }

    private func withDeleteAlert(_ content: some View) -> some View {
        content
            .alert(String(localized: "Delete Reading", bundle: LanguageManager.appBundle), isPresented: $showingDeleteAlert) {
                deleteAlertActions
            } message: {
                Text(String(localized: "This moves the reading to the Trash. You can restore it from Settings → More settings → iCloud & Data → Trash.", bundle: LanguageManager.appBundle))
            }
    }

    @ViewBuilder
    private var deleteAlertActions: some View {
        Button(String(localized: "Delete", bundle: LanguageManager.appBundle), role: .destructive) {
            confirmDelete()
        }
        Button(String(localized: "Cancel", bundle: LanguageManager.appBundle), role: .cancel) {
            deleteSessionId = nil
        }
    }

    private func confirmDelete() {
        guard let sessionId = deleteSessionId else { return }
        deleteSessionId = nil
        Task { await moveToTrash(sessionId) }
    }

    /// Moves the reading to Trash; tells the user when it could not be moved.
    @discardableResult
    private func moveToTrash(_ sessionId: UUID) async -> Bool {
        do {
            try await dependencies.storage.sessionDeletion.moveToTrash(sessionId)
            return true
        } catch {
            debugLog("[HistoryView] Failed to delete session \(sessionId.uuidString.prefix(8)): \(error)")
            failureMessage = String(localized: "Couldn't delete this reading. Try again.", bundle: LanguageManager.appBundle)
            return false
        }
    }

    /// Cancel an in-flight selection load so a user who navigates away
    /// mid-decode does not waste CPU or get a stale assignment.
    private func cancelInFlightWork() {
        selectionTask?.cancel()
        selectionTask = nil
    }

    // MARK: - Load Session On Demand

    /// Pre-fill the AI Assistant with a question about a specific historical
    /// session and switch tabs. The Assistant's context already includes the
    /// last 14 days lite + the diagnostic for any session opened in
    /// MorningResultsView, so questions about recent sessions get rich answers.
    private func askAssistantAbout(entry: SessionArchiveEntry) {
        let dateString = entry.displayDate.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(LanguageManager.appLocale))
        var bits: [String] = []
        if let score = entry.recoveryScore, let composite = historyDisplayScore(score).composite { // the 0-100 number the row shows
            bits.append(String(localized: "recovery score \(composite)/100", bundle: LanguageManager.appBundle))
        }
        if let rmssd = entry.meanRMSSD {
            bits.append(String(localized: "RMSSD \(String(format: "%.1f", locale: LanguageManager.appLocale, rmssd))ms", bundle: LanguageManager.appBundle))
        }
        let summary = bits.isEmpty ? "" : " (\(bits.joined(separator: ", ")))"
        let question = String(localized: "Tell me about my session from \(dateString)\(summary). What was notable about it, what likely caused that result, and how does it compare to my baseline and to surrounding days?", bundle: LanguageManager.appBundle)
        dependencies.assistant.assistantInbox.pendingDraft = question
        dependencies.assistant.assistantInbox.requestOpen()
    }

    /// Not synchronous disk I/O on @MainActor:
    /// `archive.retrieve` decodes a full HRVSession including the
    /// rrSeries, which could be 50+KB JSON parse on the main thread.
    /// So it runs off-main via `retrieveFullSessionAsync`, with task
    /// cancellation tied to view lifecycle so navigating away
    /// mid-decode doesn't waste cycles or fight a newer selection.
    /// A reading that cannot be read says so instead of leaving the tap
    /// looking ignored.
    private func loadAndSelect(_ entry: SessionArchiveEntry) {
        // Cancel any prior in-flight selection — only the latest tap
        // matters. Without this, a tap-tap-tap on different rows
        // races to assign `selectedSession` and the user sees the
        // wrong session pop up.
        selectionTask?.cancel()
        selectionTask = Task {
            guard let session = await collector.retrieveFullSessionAsync(entry.sessionId) else {
                reportLoadFailure(entry.sessionId)
                return
            }
            await select(session)
        }
    }

    /// Logs the failed read and, unless a newer tap cancelled this one, tells
    /// the user the reading could not be opened.
    private func reportLoadFailure(_ sessionId: UUID) {
        debugLog("[HistoryView] Failed to load session \(sessionId)")
        if !Task.isCancelled {
            failureMessage = String(localized: "Couldn't open this reading. Try again.", bundle: LanguageManager.appBundle)
        }
    }

    /// An old night is judged against the nights before it, not the newest
    /// ones in the archive, so those load with it. Its linked segments are
    /// read off the main actor too: `linkedSegments` retrieves (reads,
    /// decrypts, decodes) every linked session.
    private func select(_ session: HRVSession) async {
        let before = await collector.recentSessionsAsync(
            limit: MorningResultsView.recentSessionsContextLimit, before: session.startDate)
        if Task.isCancelled { return }
        let archive = collector.archive
        let segments = await Task.detached(priority: .userInitiated) { archive.linkedSegments(for: session) }.value
        if Task.isCancelled { return }
        cachedRecentSessions = before.filter { $0.state == .complete }
        // The BFS dedup in filteredEntries already picks the
        // winner from each linked chain, so the tapped entry IS
        // the best session. No need to load the rest of the night.
        selectedLinkedSegments = segments
        selectedSession = session
    }

    // MARK: - Session Detail

    /// Workouts get the fitness summary view — map, TRIMP, splits, GPX
    /// export. A night gets the report the Dashboard opens; short workouts
    /// have no analysis result, so they never reach it.
    @ViewBuilder
    private func sessionDetail(for session: HRVSession) -> some View {
        if session.sessionType == .workout {
            FitnessPostSummaryView(session: session) { selectedSession = nil }
        } else if let result = session.analysisResult {
            nightReport(session: session, result: result)
        } else {
            noAnalysisPlaceholder
        }
    }

    private var noAnalysisPlaceholder: some View {
        Text(String(localized: "No analysis data available", bundle: LanguageManager.appBundle))
            .foregroundColor(AppTheme.textSecondary)
            .padding()
    }

    /// A past night opens the same report the Dashboard shows for today,
    /// judged against the nights before it. Re-analysis writes the new
    /// session back so the report redraws with it. Delete and the morning
    /// tools screen ride along as `NightReportTools`.
    private func nightReport(session: HRVSession, result: HRVAnalysisResult) -> some View {
        let reanalysis = dependencies.collection.reanalysisService
        return RecoveryScoreDetailView(
            session: session,
            result: result,
            recentSessions: cachedRecentSessions,
            baselineStats: collector.scoring.scoringBaselineStats(for: session),
            totalSessionCount: collector.baselineTracker.daysCollected,
            onReanalyze: { method in await showReanalyzed(onReanalyze?(session, method)) },
            onReanalyzeAt: { target in
                guard let manual = await reanalysis.reanalyzeAtPosition(session, targetMs: target) else { return false }
                return await showReanalyzed(reanalysis.applyManualAnalysis(session, result: manual))
            },
            nightTools: NightReportTools(
                onDelete: { deleteAndDismiss(session) },
                toolsScreen: AnyView(DismissingHost { dismiss in morningTools(session: session, result: result, close: dismiss) }),
                opensAtTools: openAtTools
            )
        )
    }

    /// Puts a re-analysed session on screen; false when nothing was stored.
    private func showReanalyzed(_ updated: HRVSession?) -> Bool {
        guard let updated else { return false }
        selectedSession = updated
        return true
    }

    /// The full morning screen, reached from the report's tools link: tags
    /// and notes, sleep timeline editing, re-analysis, data sources, linked
    /// segments and export. `MorningResultsView` treats a non-today session
    /// as frozen and never re-archives it on open.
    private func morningTools(session: HRVSession, result: HRVAnalysisResult, close: @escaping () -> Void) -> some View {
        MorningResultsView(
            session: session,
            result: result,
            recentSessions: cachedRecentSessions,
            onDiscard: close,
            onDelete: { deleteAndDismiss(session) },
            onReanalyze: { s, method in await onReanalyze?(s, method) },
            onUpdateTags: { tags, notes in saveTags(session, tags: tags, notes: notes) },
            onReanalyzeAt: { await dependencies.collection.reanalysisService.reanalyzeAtPosition(session, targetMs: $0) },
            onApplyManualResult: { await dependencies.collection.reanalysisService.applyManualAnalysis(session, result: $0) },
            onUpdateSleep: { saveSleep(session, sleepData: $0, isUserAdjustment: false) },
            onAdjustSleep: { saveSleep(session, sleepData: $0, isUserAdjustment: true) },
            onUnlinkSegment: { await dependencies.collection.reanalysisService.unlinkSegment(segmentId: $0, fromSession: session.id) },
            linkedSegments: selectedLinkedSegments
        )
    }

    private func deleteAndDismiss(_ session: HRVSession) {
        Task {
            guard await moveToTrash(session.id), selectedSession?.id == session.id else { return }
            selectedSession = nil
        }
    }

    /// The archive rewrite runs off the main actor. Saves run one after
    /// another in the order they were made (each waits for the one before),
    /// so a slow earlier write never lands over a later edit.
    private func saveTags(_ session: HRVSession, tags: [ReadingTag], notes: String?) {
        let archive = collector.archive
        let id = session.id
        let previous = pendingTagSave
        pendingTagSave = Task {
            await previous?.value
            await writeTags(id, tags: tags, notes: notes, to: archive)
        }
    }

    /// One tag save: the rewrite on a detached task, then the archive signal,
    /// or the failure shown to the user. Written to the session that holds
    /// the reading now (`SessionArchive.archivedId(of:)`): a copy the
    /// duplicate cleanup retired while it was open gave its content to the
    /// copy kept, which takes the edit too.
    private func writeTags(_ id: UUID, tags: [ReadingTag], notes: String?, to archive: SessionArchive) async {
        do {
            try await Task.detached(priority: .userInitiated) { try archive.updateTags(archive.archivedId(of: id), tags: tags, notes: notes) }.value
            collector.archiveSignal.notifyChanged()
        } catch {
            debugLog("[HistoryView] Failed to update tags: \(error)")
            failureMessage = String(localized: "Couldn't save: \(error.localizedDescription)", bundle: LanguageManager.appBundle)
        }
    }

    /// The save runs off the main actor; the failure shows once it reports
    /// that nothing was stored.
    /// Only the user's own timeline edit reports a failure. An automatic
    /// update (fresher Apple Health sleep) is declined whenever the stored
    /// timeline should be kept, which is not a failure the user caused or
    /// can retry, so its result is not shown, as on the sleep detail screen.
    private func saveSleep(_ session: HRVSession, sleepData: SleepData, isUserAdjustment: Bool) {
        let save = dependencies.collection.reanalysisService.updateSessionSleepBoundaries(
            sessionId: session.id, sleepData: sleepData, isUserAdjustment: isUserAdjustment
        )
        guard isUserAdjustment else { return }
        Task {
            guard await !save.value else { return }
            failureMessage = String(localized: "Your timeline change couldn't be stored. Please try again.", bundle: LanguageManager.appBundle)
        }
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer()

            Image(systemName: "list.bullet.rectangle")
                .scaledFont(size: 48)
                .foregroundColor(AppTheme.textSecondary)

            noReadingsYetSection

            Spacer()
        }
    }

    /// Said for as long as sessions on this iPhone are sealed with a key it
    /// does not hold (`SessionArchive.sealedWithAnotherKeyCount`), so a
    /// history restored without the previous phone's Keychain is not simply
    /// missing.
    @ViewBuilder
    private var historyFromAnotherPhoneNotice: some View {
        if collector.archive.sealedWithAnotherKeyCount > 0 {
            Text(CloudSyncMessages.historyFromAnotherPhone)
                .font(.subheadline)
                .foregroundColor(AppTheme.softGoldText)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var noReadingsYetSection: some View {
        historyFromAnotherPhoneNotice
        if collector.archive.store.entries.isEmpty {
            Text(String(localized: "No Readings Yet", bundle: LanguageManager.appBundle))
                .font(.headline)
            Text(String(localized: "Your HRV readings will appear here", bundle: LanguageManager.appBundle))
                .font(.subheadline)
                .foregroundColor(AppTheme.textSecondary)
        } else {
            Text(String(localized: "No Matching Readings", bundle: LanguageManager.appBundle))
                .font(.headline)
            Text(String(localized: "Try adjusting your filters", bundle: LanguageManager.appBundle))
                .font(.subheadline)
                .foregroundColor(AppTheme.textSecondary)

            clearFiltersButton
        }
    }

    private var clearFiltersButton: some View {
        Button(String(localized: "Clear Filters", bundle: LanguageManager.appBundle)) {
            viewModel.selectedTags.removeAll()
            viewModel.searchText = ""
            // sessionType too: otherwise a user who filtered to e.g. Naps and
            // got no results would still see the empty state after Clear
            // Filters, because the session-type chip stayed selected.
            viewModel.selectedSessionType = nil
        }
        .buttonStyle(.bordered)
    }
}

// The tag filter row, kept out of the main type body (type-body limit).
extension HistoryView {
    // MARK: - Tag Filter Bar

    private var tagFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                // All filter
                allTagsButton

                tagButtons
            }
        }
    }

    private var tagButtons: some View {
        ForEach(ReadingTag.systemTags) { tag in
            tagButton(tag)
        }
    }

    private func tagButton(_ tag: ReadingTag) -> some View {
        Button {
            toggleTag(tag)
        } label: {
            tagButtonLabel(tag)
        }
        .accessibilityAddTraits(viewModel.selectedTags.contains(tag) ? .isSelected : [])
    }

    private func toggleTag(_ tag: ReadingTag) {
        if viewModel.selectedTags.contains(tag) {
            viewModel.selectedTags.remove(tag)
        } else {
            viewModel.selectedTags.insert(tag)
        }
    }

    private func tagButtonLabel(_ tag: ReadingTag) -> some View {
        Text(tag.displayName)
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(viewModel.selectedTags.contains(tag) ? tag.color : tag.color.opacity(0.15))
            .foregroundColor(viewModel.selectedTags.contains(tag) ? .white : tag.color)
            .cornerRadius(16)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }

    private var allTagsButton: some View {
        Button {
            viewModel.selectedTags.removeAll()
        } label: {
            Text(String(localized: "All", bundle: LanguageManager.appBundle))
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(viewModel.selectedTags.isEmpty ? AppTheme.primary : AppTheme.primary.opacity(0.15))
                .foregroundColor(viewModel.selectedTags.isEmpty ? .white : AppTheme.primary)
                .cornerRadius(16)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityAddTraits(viewModel.selectedTags.isEmpty ? .isSelected : [])
    }
}

/// Readiness (0-10) and the 0-100 composite the row shows. Legacy ms-scale
/// imports (RMSSD × stability) are scaled and clamped into 0-10. The one
/// conversion of a stored score for display in History.
/// The composite is nil when the stored score is not a finite number.
func historyDisplayScore(_ rawScore: Double) -> (readiness: Double, composite: Int?) {
    let readiness = rawScore > 10 ? min(10, rawScore / 5.0) : rawScore
    return (readiness, ScoreVerdict.shownScore(readiness * 10))
}

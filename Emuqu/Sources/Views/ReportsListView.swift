import SwiftUI

// MARK: - Reports List View
//
// The one Reports screen. Three reports, one list each, picked at the top:
//
//   • Recovery — every overnight HRV session (the morning-after analysis).
//   • Workout — every workout session.
//   • Daily — every day with a workout: the morning's recovery, sleep,
//     training load and readiness, and each workout's summary page.
//
// A row opens its report's page (`ReportDetailView`), where the PDF is
// previewed, emailed or copied as text. Every other place that offers a
// report (the Morning report, the Dashboard's report menu, the workout
// summary, Flo) opens this screen on that report (`ReportRequest`).
//
// Section headers ("Today" / "Last 7 days" / "Earlier") give the
// chronological framing without losing per-session granularity.

struct ReportsListView: View {
    @Environment(\.dependencies) var dependencies
    @Environment(ArchiveSignal.self) private var archiveSignal
    @State private var rows: [ReportRow] = []
    /// Archived sessions the last load could not read; their reports are
    /// missing from the list, and the list says so.
    @State private var unreadableCount = 0
    @State private var loading = true
    /// In-flight decode; cancelled + replaced on re-appear.
    @State private var loadTask: Task<Void, Never>?
    @State private var selectedKind: ReportKind
    /// The report whose page is open.
    @State private var openedRow: ReportRow.Key?
    /// The report another screen asked for, opened once the list has loaded.
    @State private var pendingRequest: ReportRequest?
    /// The asked-for report is not in the list; the alert says so.
    @State private var requestNotFound = false

    /// Opens on `request`'s kind and, once the list has loaded, on its
    /// report; without one, on the Recovery list.
    init(request: ReportRequest? = nil) {
        _selectedKind = State(initialValue: request?.kind ?? .recovery)
        _pendingRequest = State(initialValue: request)
    }

    var body: some View {
        Group { content }
            .navigationTitle(String(localized: "Reports", bundle: LanguageManager.appBundle))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear(perform: load)
            .onChange(of: archiveSignal.version) { load() }
            .navigationDestination(item: $openedRow) { reportPage($0) }
            .alert(String(localized: "Report not found", bundle: LanguageManager.appBundle), isPresented: $requestNotFound) {
                Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) {}
            } message: {
                Text(String(localized: "Reports cover saved readings and workouts from the last 90 days. A reading that isn't saved yet has no report.", bundle: LanguageManager.appBundle))
            }
    }

    @ViewBuilder
    private var content: some View {
        if loading {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if rows.isEmpty, unreadableCount == 0 {
            emptyState
        } else {
            reportsList
        }
    }

    private var reportsList: some View {
        List {
            kindPicker
            partialListNotice
            ForEach(sectionedRows, id: \.section) { group in
                reportSection(group)
            }
            noReportsOfKindNotice
        }
        .listStyle(.insetGrouped)
    }

    private var kindPicker: some View {
        Picker(String(localized: "Reports", bundle: LanguageManager.appBundle), selection: $selectedKind) {
            ForEach(ReportKind.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .listRowBackground(Color.clear)
        .accessibilityIdentifier("reports.kind")
    }

    /// Shown while some archived sessions could not be read, so a missing
    /// report is not taken for a missing recording.
    @ViewBuilder
    private var partialListNotice: some View {
        if unreadableCount > 0 {
            Label {
                Text(String(localized: "Some recordings couldn't be read, so their reports are left out of this list.", bundle: LanguageManager.appBundle))
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("reports.partialList")
        }
    }

    @ViewBuilder
    private var noReportsOfKindNotice: some View {
        if shownRows.isEmpty {
            Text(String(localized: "No reports of this kind yet.", bundle: LanguageManager.appBundle))
                .font(.footnote)
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    private func reportSection(_ group: SectionedGroup) -> some View {
        Section(group.section) {
            ForEach(group.rows) { row in
                rowView(row)
            }
        }
    }

    /// The open report's page; a report that left the list (its session was
    /// deleted) shows nothing.
    @ViewBuilder
    private func reportPage(_ id: ReportRow.Key) -> some View {
        if let row = rows.first(where: { $0.id == id }) {
            ReportDetailView(row: HeapValue(row))
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.largeTitle)
                .foregroundStyle(AppTheme.textTertiary)
            Text(String(localized: "No reports yet", bundle: LanguageManager.appBundle))
                .font(.headline)
                .foregroundStyle(AppTheme.textPrimary)
            Text(String(localized: "Finish a workout or an overnight recording to generate your first report. Reports stay here so you can revisit them later.", bundle: LanguageManager.appBundle))
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(AppTheme.textSecondary)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Row

    private func rowView(_ row: ReportRow) -> some View {
        Button {
            openedRow = row.id
        } label: {
            HStack(spacing: 12) {
                Image(systemName: row.kind.iconName)
                    .font(.title3)
                    .foregroundStyle(row.iconTint)
                    .frame(width: 30)
                rowCaption(row)
                Spacer()
                Image(systemName: "chevron.forward")
                    .accessibilityHidden(true)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(AppTheme.textTertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func rowCaption(_ row: ReportRow) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Text(row.subtitle)
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
                .lineLimit(2)
        }
    }

    // MARK: - Sectioning

    private struct SectionedGroup {
        let section: String
        let rows: [ReportRow]
    }

    /// The rows of the kind picked at the top.
    private var shownRows: [ReportRow] {
        rows.filter { $0.kind == selectedKind }
    }

    private var sectionedRows: [SectionedGroup] {
        let now = Date()
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: now)
        let weekAgo = cal.date(byAdding: .day, value: -7, to: todayStart) ?? todayStart

        var today: [ReportRow] = []
        var lastWeek: [ReportRow] = []
        var earlier: [ReportRow] = []
        for r in shownRows {
            if r.date >= todayStart { today.append(r) } else if r.date >= weekAgo { lastWeek.append(r) } else { earlier.append(r) }
        }
        var groups: [SectionedGroup] = []
        if !today.isEmpty { groups.append(.init(section: String(localized: "Today", bundle: LanguageManager.appBundle), rows: today)) }
        if !lastWeek.isEmpty { groups.append(.init(section: String(localized: "Last 7 days", bundle: LanguageManager.appBundle), rows: lastWeek)) }
        if !earlier.isEmpty { groups.append(.init(section: String(localized: "Earlier", bundle: LanguageManager.appBundle), rows: earlier)) }
        return groups
    }

    // MARK: - Data load

    /// Decodes up to 90 days of workout + overnight sessions (file read +
    /// JSON decode + decrypt), off the main thread: on it, opening Reports
    /// freezes the UI for anyone with real history. SessionArchive reads are
    /// lock-safe.
    /// Runs on appear and on every archive change while the list is up; a
    /// newer load cancels the older one's decode too, which stops between
    /// sessions.
    private func load() {
        loadTask?.cancel()
        let archive = dependencies.storage.sessionArchive
        let keeping = pendingRequest?.sessionID
        loadTask = Task {
            let build = Self.buildRowsDetached(archive: archive, keeping: keeping)
            let built = await withTaskCancellationHandler { await build.value } onCancel: { build.cancel() }
            guard !Task.isCancelled else { return }
            await MainActor.run { publishRows(built) }
        }
    }

    nonisolated private static func buildRowsDetached(archive: SessionArchive, keeping: UUID?) -> Task<ReportList, Never> {
        Task.detached {
            buildRows(entries: archive.store.entries, now: Date(), keeping: keeping) { archive.retrieveLightweightOrLog($0) }
        }
    }

    @MainActor
    private func publishRows(_ built: ReportList) {
        guard !Task.isCancelled else { return }
        rows = built.rows
        unreadableCount = built.unreadableCount
        loading = false
        openPendingRequest()
    }

    /// Opens the report another screen asked for, once; says so when the
    /// list does not hold it.
    private func openPendingRequest() {
        guard let request = pendingRequest else { return }
        pendingRequest = nil
        guard let row = Self.row(for: request, in: rows) else {
            requestNotFound = true
            return
        }
        openedRow = row.id
    }

    /// The row `request` asks for: its kind's row covering its session
    /// (`ReportRow.covers`), or the kind's newest row when it names none.
    nonisolated static func row(for request: ReportRequest, in rows: [ReportRow]) -> ReportRow? {
        let ofKind = rows.filter { $0.kind == request.kind }.sorted { $0.date > $1.date }
        guard let sessionID = request.sessionID else { return ofKind.first }
        return ofKind.first { $0.covers(sessionID) }
    }
}

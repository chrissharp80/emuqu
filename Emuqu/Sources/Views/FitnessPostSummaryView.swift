import Charts
import CoreLocation
import MapKit
import MessageUI
import SwiftUI

// MARK: - Post-summary Sheet

struct FitnessPostSummaryView: View {
    @Environment(\.dependencies) var dependencies
    /// Initial session as passed in from the parent. Kept as the identity
    /// of this sheet (its id drives the `.onChange` observer). For actual
    /// rendering we compute `session` (below) which prefers the refreshed
    /// archive copy — so Re-analyze α1 / Look up real elevation rewrites
    /// land immediately in the open sheet without a reopen. Kept on the
    /// heap (`HeapValue`) so the view stays small; see `HeapState`.
    private let initialSessionStorage: HeapValue<HRVSession>
    var initialSession: HRVSession { initialSessionStorage.value }
    @HeapState var refreshedSession: HRVSession?

    /// The session the view actually renders from. Reloaded from the
    /// archive on every `collector.archiveVersion` bump so elevation /
    /// α1 rewrites propagate everywhere (hero, headline, charts, PDF
    /// export) without relying on snapshot-at-sheet-open state.
    /// `internal` so the `+EpicReport` extension can reach it.
    var session: HRVSession {
        refreshedSession ?? initialSession
    }

    init(
        session: HRVSession, onDone: @escaping () -> Void, onDelete: (() -> Void)? = nil,
        saveRetry: SaveRetry? = nil
    ) {
        self.initialSessionStorage = HeapValue(session)
        self.onDone = onDone
        self.onDelete = onDelete
        self.saveRetry = saveRetry
    }
    let onDone: () -> Void
    /// Optional delete hook — wired by parents that can perform the deletion
    /// (the Fitness tab; History opens the sheet without one). When nil the
    /// delete option is hidden.
    var onDelete: (() -> Void)?

    /// For a just-finished workout: the recorder's lifecycle, which says
    /// whether its save failed and is being retried or it was not saved as
    /// an accidental start, the retry to run from the summary, and the save
    /// of an accidental start the user wants kept. Nil when the summary was
    /// opened from history.
    struct SaveRetry {
        let lifecycle: WorkoutLifecycle
        let retry: () -> Void
        let save: () -> Void
    }
    let saveRetry: SaveRetry?

    /// True while this workout is not in the archive yet. Read from the
    /// observed lifecycle, so the banner goes when a retry saves it.
    var isNotSavedYet: Bool {
        saveRetry?.lifecycle.isUnsaved(initialSession.id) ?? false
    }

    /// True while this workout is an accidental start that was not saved
    /// (`WorkoutSaveOutcome.notArchived`), so the summary says so rather than
    /// reading like a saved workout. Goes once the user saves it.
    var isNotArchived: Bool {
        guard let lifecycle = saveRetry?.lifecycle else { return false }
        return lifecycle.saveOutcome == .notArchived && lifecycle.finishedSession?.id == initialSession.id
    }

    @Environment(SettingsManager.self) var settingsManager
    /// Needed so Re-smooth Elevation / Re-analyze α1 can bump the
    /// archive change signal — the fitness tab's hero card reacts to
    /// that bump, refreshing without the user reopening the tab.
    @Environment(RRCollector.self) var collector
    @Environment(ArchiveSignal.self) var archiveSignal
    @State var showDeleteConfirm = false

    // Exports are pre-built in memory once the archived copy of the session
    // has loaded on first appear (`reloadFromArchive`). Two reasons:
    //
    //   1. Decoding the GPS polyline is non-trivial for long tracks. A
    //      computed property would re-decode on EVERY SwiftUI body pass
    //      (the `if !track.isEmpty` check alone triggers it in mapCard,
    //      elevationCard, and all three export handlers), decoding a
    //      500-point track 5–10× per render.
    //   2. The GPX / CSV / TCX rows have their bytes ready ahead of time, so
    //      a tap only writes the file and opens the share sheet, which
    //      deletes it when it closes (`FileShareButton`).
    //      The PDF report and the recap card are rendered on an explicit tap
    //      and then present `ShareSheet` (UIActivityViewController) in a
    //      `.sheet`; the render is the wait the user sees there.
    //
    // Track is cached too. Generated once off the main thread.
    @State var cachedTrack: [CLLocation] = []
    @State var gpxExport: ExportFile.Pending?
    @State var csvExport: ExportFile.Pending?
    @State var tcxExport: ExportFile.Pending?
    @State var exportsReady = false
    /// Bumped by every export generation; a generation that finishes after a
    /// newer one started is dropped, so stale files never overwrite fresh ones.
    @State var exportGeneration = 0
    @State var exportError: String?
    /// True once a track decode has landed, so an empty decode shows no map
    /// instead of a "Loading route…" placeholder forever.
    @State var trackDecoded = false
    /// Bumped by every archive reload; a reload that lands after a newer one
    /// started is dropped, so an older read never overwrites a newer one.
    @State var reloadGeneration = 0
    /// The archive index's file hash of the copy last applied, so a reload of
    /// an unchanged file does not rebuild every export.
    @State var loadedFileHash: String?
    /// True once the first reload has built the exports (from the archived
    /// copy, or from `initialSession` when the archive read failed).
    @State var summaryPrepared = false
    @State var pdfURL: URL?
    @State var pdfGenerating = false
    /// Recap Card image, generated lazily on
    /// tap. We render to PNG (1080×1920) including the route map snapshot,
    /// then hand to ShareLink for the system share sheet. Generation is
    /// off-main; presentation is a Bool gate so we can show progress.
    @State var recapImage: UIImage?
    /// Write the rendered recap PNG to a temp file with a
    /// meaningful name so the share-sheet attachment doesn't show up
    /// as "Image" in Photos / Mail / Strava. Set in `generateRecapCard`.
    @State var recapImageURL: URL?
    @State var recapGenerating = false
    @State var recapSharePresented = false

    /// State for the "Save to my route library" prompt. Free-form name
    /// the user types ("Daily 1", "Long loop"); the store keys by ID so
    /// duplicates are allowed and overwrite isn't an issue.
    @State var showSaveRouteSheet = false
    @State var newRouteName = ""
    @State var savedRouteIDForThisSession: UUID?
    @State var routeSaveFailed = false
    var savedRouteStore: SavedRouteStore { dependencies.location.savedRouteStore }
    /// Drives the share-sheet presentation right after PDF generation
    /// succeeds, so the user gets a single-tap flow instead of the
    /// previous "generate, then tap ShareLink" two-step.
    @State var pdfSharePresented = false
    /// Drives the direct mail-composer sheet (separate from
    /// `pdfSharePresented` which goes through the system share sheet).
    /// Pre-fills To / Cc from the user's training-email defaults so
    /// "Email this report" is a single tap when defaults are set.
    @State var pdfMailPresented = false
    /// Set to a non-nil error string when generating-for-mail fails so
    /// the same alert path used for share errors can surface it.
    @State var pdfMailError: String?
    /// The PDF/recap share state the cards keep beyond the cached PDF.
    @State var reportShare = FitnessSummaryCards.ReportShareState()
    @State var reanalyzing = false
    @State var reanalyzeError: String?
    @State var elevResmoothing = false
    @State var elevResmoothPreview: (gain: Double, loss: Double)?
    @State var elevResmoothError: String?
    /// Route-history baseline summary, loaded async by
    /// `loadRouteHistorySummary()` (FitnessPostSummaryView+Parts.swift).
    /// The summary walk does synchronous archive disk reads
    /// (`retrieveLightweight` per prior workout entry), so it must not run
    /// inside `routeHistoryBaselineCard`'s body path on every SwiftUI
    /// render. nil while loading, which renders the same as a nil summary
    /// (no card), so there is no separate loading state.
    @State var routeHistory: FitnessSummaryCards.RouteHistorySummary?
    /// Bumped by every route-history load; only the newest load's result lands.
    @State var routeHistoryGeneration = 0
    /// For a session saved before analysis snapshots existed: the snapshot
    /// built off the main actor by `backfillAnalysisSnapshotIfNeeded`, shown
    /// until (or instead of, when the write is declined) the stored one, so
    /// no render iterates the samples. Nil until it lands.
    @State var builtAnalysis: WorkoutAnalysisSnapshot?
    /// Bumped by every backfill; only the newest build lands in `builtAnalysis`.
    @State var analysisGeneration = 0

    var track: [CLLocation] { cachedTrack }
    /// The splits card's rows and unit, resolved with the track.
    @State var cachedSplits: FitnessSummaryCards.ResolvedSplits?

    var body: some View {
        summaryScroll
            .navigationTitle(String(localized: "Workout Summary", bundle: LanguageManager.appBundle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { summaryToolbar }
            .confirmationDialog(
                String(localized: "Delete this workout?", bundle: LanguageManager.appBundle),
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible
            ) { deleteWorkoutActions } message: { deleteWorkoutMessage }
            // Pull the latest version of this session from the archive every
            // time the archive-change signal fires. This is what lets
            // Re-analyze α1 / Look up real elevation take effect *immediately*
            // in the open sheet — the hero number, the headline stats, the
            // charts, and the PDF export all read through `session` (which
            // resolves to `refreshedSession` when available), so a single
            // refresh here propagates everywhere.
            .onChange(of: archiveSignal.version) { _, _ in reloadFromArchive() }
            .onAppear(perform: summaryAppeared)
            .onDisappear { removeTemporaryExports() }
    }

    /// Marks the summary on screen (renders that land now keep their files)
    /// and loads the archive's copy.
    private func summaryAppeared() {
        reportShare.summaryOnScreen = true
        primeSummary()
    }

    /// The PDF / recap files are plaintext health data (GPS and heart rate)
    /// in tmp. They go when the summary closes, and the state that pointed
    /// at them, and the in-memory GPX / CSV / TCX exports, are reset, so a
    /// summary shown again rebuilds them (`applyReload` treats it as a first
    /// build). Both generations are bumped and the summary is marked off
    /// screen, so a PDF render still running deletes what it wrote when it
    /// lands, and an export build is dropped, instead of being published.
    private func removeTemporaryExports() {
        reportShare.summaryOnScreen = false
        exportGeneration += 1
        reportShare.cacheGeneration += 1
        Self.removeTemporaryFiles([pdfURL, recapImageURL])
        gpxExport = nil
        csvExport = nil
        tcxExport = nil
        pdfURL = nil
        recapImageURL = nil
        exportsReady = false
        summaryPrepared = false
    }

    private static func removeTemporaryFiles(_ urls: [URL?]) {
        for url in urls.compactMap({ $0 }) {
            attempt("FitnessPostSummaryView.removeTemporaryExport") { try FileManager.default.removeItem(at: url) }
        }
    }

    /// Each group and each card is held in AnyView, which keeps its content on
    /// the heap. Composed, the page is one large value holding every card, and
    /// each unoptimized generic frame that builds or updates the screen (Debug
    /// builds) reserves stack the size of that value, enough to exhaust the
    /// main thread's stack while the sheet presents. `ViewSizeTests` bounds
    /// the body's size.
    private var summaryScroll: some View {
        ScrollView {
            // Wider inter-card spacing (20pt) to match the Morning Results
            // cadence. Previous layout used 16pt which made cards feel
            // crammed; morning uses 20pt between major cards.
            VStack(alignment: .leading, spacing: 20) {
                AnyView(summaryTopCards)
                AnyView(summaryChartCards)
                AnyView(summaryDetailCards)
                AnyView(summaryFooter)
            }
            .padding()
        }
        .alert(String(localized: "Couldn't save how you felt. Try again.", bundle: LanguageManager.appBundle), isPresented: $feelingSaveFailed) {
            Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) {}
        }
    }

    @ViewBuilder
    private var summaryTopCards: some View {
        AnyView(summaryBanners)
        AnyView(summaryHeroCards)
        AnyView(summaryMapCard)
        AnyView(summaryFeelingAndAlpha1)
    }

    /// Hero card
    /// Single focal point at the top: sport, distance, duration,
    /// α1 band pill, route trace, plain-English narrative.
    /// Replaces the previous sportHeader + 15-row headlineCard
    /// combo, which front-loaded users with a dense table
    /// before any story.
    /// "How you did" — session analysis narrative
    /// Synthesizes α1 band distribution, HR zones, TRIMP,
    /// HRR, decoupling, and elevation into 2-3 sentences a
    /// coach would write. Tells the user HOW this session
    /// compares to what they were going for, not just what
    /// the numbers were. Mirrors Morning Results'
    /// physician-language analysis block.
    /// Key stats grid
    /// Six curated tiles.
    /// Secondary metrics (normalized power, peak power, max
    /// speed, RMSSD, METs, calories) live in the detailed
    /// cards further down.
    @ViewBuilder
    private var summaryHeroCards: some View {
        AnyView(heroCard.padding(.top, 4))
        AnyView(sessionAnalysisCard)
        AnyView(keyStatsCard)
    }

    /// Reserve the map slot immediately when the session has
    /// a polyline stored — prevents layout shift when the
    /// async polyline decode finishes and the real map
    /// appears. Without it the α1 card loads, then gets
    /// shoved down when the map pops in.
    /// "How did that feel?" 5-emoji rater
    /// (also at top below verdict pill; user fills once,
    /// both sync). Same `feelingSection` view rendered twice
    /// (top + bottom) — they share `feelingEditing` @State
    /// and read/write the same `session.workoutMetadata`
    /// backing field, so a tap on either site updates both
    /// immediately. The bottom rendering stays in place
    /// below as the "data-first flow" anchor; the top one
    /// is the spec-mandated near-the-verdict position.
    @ViewBuilder
    private var summaryMapCard: some View {
        if session.workoutMetadata?.gpsPolyline != nil {
            if !track.isEmpty {
                mapCard
            } else if !trackDecoded {
                mapPlaceholder
            }
        }

    }

    /// Banners that must sit above the hero: the HRR capture prompt and the
    /// recovered / partial-data notice.
    @ViewBuilder
    private var summaryBanners: some View {
        // MARK: - HRR capture banner (top of sheet, ABOVE hero)
        // Surfaces the "keep your strap on for the next 2 minutes
        // — capturing HRR" prompt as a prominent, hard-to-miss
        // banner at the very top of the post-summary. The HRR
        // card lower down already has the same message but it's
        // easy to scroll past; people walked away before the
        // capture window finished. Auto-dismisses when capture
        // completes (samples present) or fails (samples == []).
        stats.hrrCaptureBanner
        notSavedYetBannerIfNeeded
        // Recovered / partial-data banner. Sits above the hero so
        // the user can't miss it — every metric below is being
        // shown with that context. nil for clean live workouts;
        // populated by the launch-time `WorkoutRecoveryService`
        // and by the live finalize when HR data fell below the
        // 60-beat usefulness floor.
        if let partial = session.workoutMetadata?.partialDataReason {
            partialDataBanner(reason: partial)
        }
    }

    /// Above the hero, so the user knows the workout is not in history yet.
    @ViewBuilder
    private var notSavedYetBannerIfNeeded: some View {
        if let saveRetry, isNotSavedYet {
            notSavedYetBanner(retry: saveRetry.retry)
        } else if let saveRetry, isNotArchived {
            notArchivedBanner(save: saveRetry.save)
        }
    }

    /// The subjective rater and the α1 block below it.
    @ViewBuilder
    private var summaryFeelingAndAlpha1: some View {
        AnyView(feelingSection)
        AnyView(effortTagsSection)

        // α1 — the physiological centerpiece below the hero.
        AnyView(alpha1Report.alpha1ReportCard)
        AnyView(thresholds.alpha1LT1EstimateCard)
        if !track.isEmpty { AnyView(alpha1Report.alpha1RouteColoredCard(track: track)) }
        AnyView(thresholds.alpha1CrossingsCard)

        // HRR (autonomic recovery rate).
        AnyView(stats.hrrCard)
    }

    /// Time-series charts, each rendered only when the recording actually
    /// carries that channel.
    @ViewBuilder
    private var summaryChartCards: some View {
        if let samples = session.workoutMetadata?.samples, !samples.isEmpty {
            if samples.contains(where: { $0.heartRate != nil }) {
                AnyView(stats.hrChartCard(samples: samples))
            }
            if samples.contains(where: { $0.paceSecPerKm != nil }) {
                AnyView(stats.paceChartCard(samples: samples))
            }
            if samples.contains(where: { $0.cadenceStepsPerMin != nil && ($0.cadenceStepsPerMin ?? 0) > 0 }) {
                AnyView(stats.cadenceChartCard(samples: samples))
            }
            if samples.contains(where: { ($0.powerWatts ?? 0) > 0 }) {
                AnyView(stats.powerChartCard(samples: samples))
            }
        }
        if !track.isEmpty { AnyView(stats.elevationCard) }
    }

    @ViewBuilder
    private var summaryDetailCards: some View {
        // HR zone distribution and derived metrics.
        AnyView(thresholds.hrZoneDistributionCard)
        AnyView(thresholds.derivedMetricsCard)
        AnyView(summary.physiologyCard)
        AnyView(VO2WorkoutSummaryCard(sessionID: session.id))
        AnyView(summary.environmentCard)
        AnyView(summarySplitsAndActions)
    }

    @ViewBuilder
    private var summarySplitsAndActions: some View {
        // Splits, in the user's unit: resolved once per load alongside the
        // track (`FitnessSummaryCards.resolveSplits`), re-bucketed from the
        // GPS track when the stored splits are in the other unit.
        if let cachedSplits {
            AnyView(summary.splitsCard(cachedSplits))
        }
        // Route history baseline. Only renders
        // when this workout was bound to a saved-library route
        // AND there are prior sessions on the same route to
        // compare against. First-time runs of a route get
        // nothing — we don't fabricate a baseline from one
        // datapoint.
        AnyView(summary.routeHistoryBaselineCard)
        AnyView(summaryActionCards)
    }

    @ViewBuilder
    private var summaryActionCards: some View {
        AnyView(summary.coachReportCard)
        AnyView(summary.reanalyzeAlpha1Card)
        AnyView(summary.resmoothElevationCard)
        AnyView(summary.saveRouteCard)
        AnyView(recoverWorkoutSection)
        AnyView(summary.exportCard)
    }

    @ViewBuilder
    private var summaryFooter: some View {
        // MARK: - "How did that feel?" subjective prompt
        // Parallel to the morning report's pre-score feeling
        // question — captures the user's own perception
        // *separately* from the objective TRIMP / HRR / α1
        // numbers (Saw et al. 2016 — subjective and objective
        // measures capture different constructs, should be
        // tracked in parallel, not blended). Appears last so
        // it doesn't interrupt the data-first flow above.
        AnyView(feelingSection)

        Text(String(localized: "Tomorrow's overnight recovery will show how you recovered from this session.", bundle: LanguageManager.appBundle))
            .font(.caption)
            .foregroundStyle(AppTheme.textTertiary)
            .padding(.top, 4)
    }

    @ToolbarContentBuilder
    private var summaryToolbar: some ToolbarContent {
        deleteWorkoutToolbarItem
        ToolbarItem(placement: .navigationBarTrailing) {
            Button(String(localized: "Done", bundle: LanguageManager.appBundle), action: onDone)
        }
    }

    @ToolbarContentBuilder
    private var deleteWorkoutToolbarItem: some ToolbarContent {
        // A workout not saved yet has nothing in the archive to move to the
        // Trash.
        if onDelete != nil, !isNotSavedYet {
            ToolbarItem(placement: .navigationBarLeading) { deleteWorkoutButton }
        }
    }

    private var deleteWorkoutButton: some View {
        Button {
            showDeleteConfirm = true
        } label: {
            Image(systemName: "trash")
                .foregroundStyle(.red)
        }
        .accessibilityLabel(String(localized: "Delete Workout", bundle: LanguageManager.appBundle))
    }

    @ViewBuilder
    private var deleteWorkoutActions: some View {
        Button(String(localized: "Delete Workout", bundle: LanguageManager.appBundle), role: .destructive) {
            onDelete?()
        }
        Button(String(localized: "Cancel", bundle: LanguageManager.appBundle), role: .cancel) {}
    }

    private var deleteWorkoutMessage: some View {
        Text(String(localized: "This moves the reading to the Trash. You can restore it from Settings → iCloud & Data → Trash.", bundle: LanguageManager.appBundle))
    }

    /// Prime the refresh so any saved-while-open changes from a previous open
    /// of this session take effect immediately — its first landing also
    /// builds the exports and route-history baseline, once. The legacy
    /// snapshot backfill runs from `invalidateCachedExports`, against the
    /// copy that reload applied.
    private func primeSummary() {
        reloadFromArchive()
    }

    /// Fired both from `.onAppear` and from every
    /// `.onChange(of: archiveSignal.version)` bump. With the archive
    /// cascade-coalescing that's once per logical
    /// morning event, but each `retrieve(...)` still SHA256s the whole file and
    /// decodes rrSeries. Detached so it runs off the main
    /// thread; `refreshedSession` lands on the next render. Only the newest
    /// reload is applied (`reloadGeneration`).
    func reloadFromArchive() {
        let archive = collector.archive
        let id = initialSession.id
        reloadGeneration += 1
        let generation = reloadGeneration
        let fileHash = archive.store.entries.first { $0.sessionId == id }?.fileHash
        Task { @MainActor in
            let latest = await Task.detached(priority: .userInitiated) {
                archive.retrieveOrLog(id, caller: "FitnessPostSummary.reload")
            }.value
            guard generation == reloadGeneration else { return }
            applyReload(latest, fileHash: fileHash)
        }
    }

    /// Applies a landed reload. An unchanged file (same index hash) after the
    /// first build changes nothing; a failed read keeps what is shown, except
    /// on the first reload, where the exports are built from `initialSession`.
    @MainActor
    private func applyReload(_ latest: HRVSession?, fileHash: String?) {
        if let latest {
            guard !summaryPrepared || fileHash != loadedFileHash else { return }
            refreshedSession = latest
            loadedFileHash = fileHash
        } else if summaryPrepared {
            return
        }
        summaryPrepared = true
        invalidateCachedExports()
    }

    /// Critical: invalidate every cached export URL. Without this, tapping
    /// "PDF Report" after Re-smooth Elevation / Re-analyze α1 reshares the OLD
    /// PDF because `pdfURL` still points to the pre-update file. The same
    /// problem applies to GPX / CSV / TCX, which were written before the
    /// archive rewrite. Clearing forces a regenerate on the next tap; the
    /// PDF cache generation is bumped so a PDF still rendering from the old
    /// copy is not cached when it lands.
    ///
    /// The route-history baseline is refreshed here too: the card loads
    /// async rather than recomputing on the body eval this archive refresh
    /// triggers, so reloading here keeps that freshness.
    @MainActor
    private func invalidateCachedExports() {
        pdfURL = nil
        reportShare.cacheGeneration += 1
        gpxExport = nil
        csvExport = nil
        tcxExport = nil
        exportsReady = false
        Task { await generateExportsInBackground() }
        Task { await loadRouteHistorySummary() }
        // A new copy may carry other samples: the analysis built for the old
        // one no longer applies, and is rebuilt off the main actor.
        builtAnalysis = nil
        Task { await backfillAnalysisSnapshotIfNeeded() }
    }

    /// Decode the track once and build GPX/CSV/TCX in memory on a
    /// utility-priority detached task. State publishes when all three are
    /// ready so the export rows switch from disabled → active. A generation
    /// that lands after a newer one started, or after the summary closed, is
    /// dropped.
    func generateExportsInBackground() async {
        exportGeneration += 1
        let generation = exportGeneration
        let session = self.session
        let wantsMile = units.resolved == .imperial
        let result = await Task.detached(priority: .utility) {
            Self.buildExports(session: session, wantsMile: wantsMile)
        }.value
        landExports(result, generation: generation)
    }

    /// Publishes a landed export build; drops one a newer build superseded
    /// or one that landed after the summary closed.
    private func landExports(_ result: ExportOutcome, generation: Int) {
        guard reportShare.summaryOnScreen, generation == exportGeneration else { return }
        cachedTrack = result.track
        trackDecoded = true
        cachedSplits = result.splits
        gpxExport = result.gpx
        csvExport = result.csv
        tcxExport = result.tcx
        exportError = result.error
        exportsReady = (result.gpx != nil || result.csv != nil || result.tcx != nil)
    }

    /// The track decode, the three in-memory exports and the splits, off the
    /// main thread in one pass.
    nonisolated private static func buildExports(session: HRVSession, wantsMile: Bool) -> ExportOutcome {
        let track: [CLLocation] = session.workoutMetadata?.gpsPolyline.map {
            GPXExporter.decode(polyline: $0, startDate: session.startDate, duration: session.duration)
        } ?? []
        var out = pendingExports(session: session, track: track)
        out.splits = FitnessSummaryCards.resolveSplits(
            stored: session.workoutMetadata?.splits, track: track,
            rrPoints: session.rrSeries?.points ?? [], startDate: session.startDate, wantsMile: wantsMile
        )
        return out
    }

    /// Each format is built independently — one failing format must not
    /// deny the user the other two, so failures accumulate into one message.
    nonisolated private static func pendingExports(session: HRVSession, track: [CLLocation]) -> ExportOutcome {
        let bundle = LanguageManager.appBundle
        var out = ExportOutcome(track: track)
        var failures: [String] = []
        do {
            out.gpx = try GPXExporter.pendingFile(session: session, track: track)
        } catch { failures.append(String(localized: "GPX failed: \(error.localizedDescription)", bundle: bundle)) }
        do {
            out.csv = try CSVExporter.pendingFile(session: session, track: track)
        } catch { failures.append(String(localized: "CSV failed: \(error.localizedDescription)", bundle: bundle)) }
        do {
            out.tcx = try TCXExporter.pendingFile(session: session, track: track)
        } catch { failures.append(String(localized: "TCX failed: \(error.localizedDescription)", bundle: bundle)) }
        out.error = failures.isEmpty ? nil : failures.joined(separator: " ")
        return out
    }

    struct ExportOutcome {
        let track: [CLLocation]
        var splits: FitnessSummaryCards.ResolvedSplits?
        var gpx: ExportFile.Pending?
        var csv: ExportFile.Pending?
        var tcx: ExportFile.Pending?
        var error: String?
    }

    @State var feelingEditing = false
    /// Skip was tapped on an unrated workout: both feeling prompts hide for
    /// this visit (`feelingSection`).
    @State var feelingSkipped = false
    /// A feeling rating couldn't be stored; drives the save-failure alert.
    @State var feelingSaveFailed = false
}

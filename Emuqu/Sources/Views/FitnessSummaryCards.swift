import CoreLocation
import SwiftUI

/// The post-workout summary cards and share surfaces: exports, the recap
/// image, route saving, reanalysis, elevation re-smoothing, and the PDF report.
///
///
/// Wide initialiser, honestly: these surfaces drive two dozen pieces of view
/// state between them — the refreshed session, the in-memory exports and
/// their readiness, the recap image and its share sheet, the route-save sheet and
/// route history, reanalysis and elevation re-smoothing, and the PDF report's
/// file, sheets and errors. Every one travels back through a binding rather
/// than being duplicated here.
///
/// Deliberately NOT a `View`: it returns view trees into the host view's
/// body, so SwiftUI identity, animation and `@State` stay the host's; the
/// snapshot suite pins that.
@MainActor
struct FitnessSummaryCards {
    /// The session, kept on the heap: held inline it is several kilobytes,
    /// copied into every Debug frame that builds one of these, and a screen
    /// that builds several at once can run out the main-thread stack
    /// (`ViewSizeTests`).
    let sessionBox: HeapValue<HRVSession>
    var session: HRVSession { sessionBox.value }
    let track: [CLLocation]
    let units: UnitsPreference
    let collector: RRCollector
    let savedRouteStore: SavedRouteStore
    let roadGeocoder: RoadGeocodingService
    let archive: SessionArchive
    let alpha1StatsCache: Alpha1StatsCache

    let settingsManager: SettingsManager

    /// Shows the session a rewrite stored. A setter rather than a
    /// `Binding`, which would carry a copy of the session inline.
    let showRefreshedSession: (HRVSession) -> Void
    @Binding var gpxExport: ExportFile.Pending?
    @Binding var csvExport: ExportFile.Pending?
    @Binding var tcxExport: ExportFile.Pending?
    @Binding var exportsReady: Bool
    @Binding var exportError: String?
    @Binding var recapImage: UIImage?
    @Binding var recapImageURL: URL?
    @Binding var recapGenerating: Bool
    @Binding var recapSharePresented: Bool
    @Binding var showSaveRouteSheet: Bool
    @Binding var newRouteName: String
    @Binding var savedRouteIDForThisSession: UUID?
    /// The last Add to my route library could not be written.
    @Binding var routeSaveFailed: Bool
    @Binding var reanalyzing: Bool
    @Binding var reanalyzeError: String?
    @Binding var elevResmoothing: Bool
    @Binding var elevResmoothPreview: (gain: Double, loss: Double)?
    @Binding var elevResmoothError: String?
    @Binding var routeHistory: FitnessSummaryCards.RouteHistorySummary?
    @Binding var pdfURL: URL?
    @Binding var pdfGenerating: Bool
    @Binding var pdfSharePresented: Bool
    @Binding var pdfMailPresented: Bool
    @Binding var pdfMailError: String?
    @Binding var reportShare: ReportShareState

    /// Share state for the PDF report and recap card beyond the cached PDF.
    struct ReportShareState {
        /// The file the open PDF share sheet or mail composer shows. Kept
        /// apart from the cache (`pdfURL`), which an archive refresh clears
        /// while a sheet may be up.
        var presentedURL: URL?
        /// Bumped whenever the cached exports are invalidated; a PDF render
        /// that started under an older value is not cached.
        var cacheGeneration = 0
        /// A failed PDF or recap-card render, shown in its own alert so an
        /// export-file rebuild (which rewrites `exportError`) cannot erase it.
        var error: String?
        /// True while the summary is on screen. A PDF or recap render that
        /// lands after it closed deletes its file instead of keeping it.
        var summaryOnScreen = false
        /// Where the coach report the button asked for is. While it is being
        /// prepared the button shows that and does nothing more, so repeated
        /// taps cannot stage several email drafts; once the draft is staged
        /// the button works again and says how it went.
        var coachReport = CoachReportProgress.idle
    }
}

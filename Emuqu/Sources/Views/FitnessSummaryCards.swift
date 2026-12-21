import CoreLocation
import MapKit
import SwiftUI
import UIKit

/// The post-workout summary cards and share surfaces: exports, the recap
/// image, route saving, reanalysis, elevation re-smoothing, and the way into
/// the workout's PDF report.
///
///
/// Wide initialiser, honestly: these surfaces drive two dozen pieces of view
/// state between them — the refreshed session, the in-memory exports and
/// their readiness, the recap image and its share sheet, the route-save sheet and
/// route history, reanalysis and elevation re-smoothing, and the Reports
/// screen the PDF report row opens. Every one travels back through a binding rather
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
    /// The Reports screen, open on this workout's report.
    @Binding var reportRequest: ReportRequest?
    @Binding var reportShare: ReportShareState

    /// Share state for the recap card and the coach report.
    struct ReportShareState {
        /// A failed recap-card render, shown in its own alert so an
        /// export-file rebuild (which rewrites `exportError`) cannot erase it.
        var error: String?
        /// True while the summary is on screen. A recap render that lands
        /// after it closed writes no file.
        var summaryOnScreen = false
        /// Where the coach report the button asked for is. While it is being
        /// prepared the button shows that and does nothing more, so repeated
        /// taps cannot stage several email drafts; once the draft is staged
        /// the button works again and says how it went.
        var coachReport = CoachReportProgress.idle
    }
}

// Pieces the cards share, and that the summary's map and elevation chart read.
extension FitnessSummaryCards {
    func headlineRow(_ label: String, value: String, caption: String? = nil) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(AppTheme.textSecondary)
            Spacer()
            trailingValue(value, caption: caption)
        }
        .padding(.vertical, 4)
    }

    func regionForTrack(_ coords: [CLLocationCoordinate2D]) -> MKCoordinateRegion {
        MapBoundsHelper.region(for: coords)
    }

    struct ElevationPoint {
        let distance: Double  // km from start
        let altitude: Double  // meters
        /// The recorded segment of the track the point is on; the chart
        /// draws no line from one segment into the next (`TrackSegments`).
        var segment = 0
    }

    /// The right-hand column of a metric row: the value, optionally captioned.
    @ViewBuilder
    func trailingValue(_ value: String, caption: String?) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(value)
                .font(.headline)
            if let caption {
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textTertiary)
            }
        }
    }
}

// The summary screen's card builders. Each is a value rebuilt on every access
// from the view's live state, and every mutation travels back through a
// binding, so the view keeps all the state and the builders hold none:
// `FitnessSummaryCards` (summary and share surfaces), `WorkoutStatsCards`,
// `ThresholdCards` and `Alpha1ReportCards`.

import CoreLocation
import MapKit
import SwiftUI

extension FitnessPostSummaryView {
    /// Rebuilt on each access so the cards always render from live state.
    /// Grouped onto fewer lines than one-argument-per-line purely to stay
    /// inside the 20-line declaration limit; the
    /// call is a single expression either way.
    var summary: FitnessSummaryCards {
        FitnessSummaryCards(
            sessionBox: HeapValue(session), track: track, units: units,
            collector: collector, savedRouteStore: savedRouteStore, roadGeocoder: dependencies.location.roadGeocodingService,
            archive: dependencies.storage.sessionArchive, alpha1StatsCache: dependencies.app.alpha1StatsCache,
            settingsManager: settingsManager, showRefreshedSession: { refreshedSession = $0 },
            gpxExport: $gpxExport, csvExport: $csvExport, tcxExport: $tcxExport,
            exportsReady: $exportsReady, exportError: $exportError,
            recapImage: $recapImage, recapImageURL: $recapImageURL,
            recapGenerating: $recapGenerating, recapSharePresented: $recapSharePresented,
            showSaveRouteSheet: $showSaveRouteSheet, newRouteName: $newRouteName,
            savedRouteIDForThisSession: $savedRouteIDForThisSession, routeSaveFailed: $routeSaveFailed,
            reanalyzing: $reanalyzing, reanalyzeError: $reanalyzeError,
            elevResmoothing: $elevResmoothing, elevResmoothPreview: $elevResmoothPreview,
            elevResmoothError: $elevResmoothError, routeHistory: $routeHistory,
            reportRequest: $reportRequest, reportShare: $reportShare
        )
    }

    /// The statistics-card builders for the session currently rendered.
    var stats: WorkoutStatsCards {
        WorkoutStatsCards(
            session: session, settingsManager: settingsManager, track: track,
            hrrCapture: dependencies.app.recorderBox.recorder?.lifecycle.hrrCaptures[session.id]
        )
    }

    /// The threshold-card builders for the session currently rendered.
    var thresholds: ThresholdCards {
        ThresholdCards(session: session, settings: .snapshot(of: settingsManager))
    }

    typealias Alpha1Stats = Alpha1ReportCards.Alpha1Stats

    /// The α1 report builders for the session currently rendered.
    var alpha1Report: Alpha1ReportCards {
        Alpha1ReportCards(session: session, statsCache: dependencies.app.alpha1StatsCache)
    }
}

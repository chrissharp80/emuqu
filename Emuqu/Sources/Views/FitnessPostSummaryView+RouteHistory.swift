// Loading the route-history baseline for the rendered session.

import CoreLocation
import MapKit
import SwiftUI

extension FitnessPostSummaryView {
    /// The route-history baseline for the rendered session, walked off the
    /// main actor. Several loads can overlap (one per archive change); only
    /// the newest one's result is kept (`routeHistoryGeneration`), so an
    /// older walk landing last cannot overwrite a newer baseline.
    func loadRouteHistorySummary() async {
        routeHistoryGeneration += 1
        let generation = routeHistoryGeneration
        guard let routeName = session.workoutMetadata?.recognizedRouteName, !routeName.isEmpty else {
            routeHistory = nil
            return
        }
        let (sessionSnapshot, archive) = (session, dependencies.storage.sessionArchive)
        let unitsResolved = units.resolved
        let baseline = await Task.detached(priority: .userInitiated) {
            FitnessSummaryCards.routeHistorySummary(
                routeName: routeName, session: sessionSnapshot, unitsResolved: unitsResolved, archive: archive
            )
        }.value
        guard generation == routeHistoryGeneration else { return }
        routeHistory = baseline
    }
}

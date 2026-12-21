// The route-library card: naming and saving the workout's GPS route so the
// coach recognises it, then enriching it with road names.

import Charts
import CoreLocation
import MapKit
import MessageUI
import SwiftUI

extension FitnessSummaryCards {
    /// "Add this walk to my route library" card. Shown only when the
    /// session has a GPS polyline (saving an indoor session as a route
    /// is meaningless) and the route hasn't already been saved this
    /// session. After save, swap to a "Saved as "Run 3"…" confirmation row
    /// so the user knows it stuck.
    @ViewBuilder
    var saveRouteCard: some View {
        if session.workoutMetadata?.gpsPolyline != nil {
            saveRouteBody
        }
    }

    @ViewBuilder
    private var saveRouteBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            saveRouteHeader
            saveRouteState
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .alert(String(localized: "Name this route", bundle: LanguageManager.appBundle), isPresented: $showSaveRouteSheet) {
            TextField(String(localized: "Route name", bundle: LanguageManager.appBundle), text: $newRouteName)
            Button(String(localized: "Save", bundle: LanguageManager.appBundle)) { commitSavedRoute() }
            Button(String(localized: "Cancel", bundle: LanguageManager.appBundle), role: .cancel) {}
        } message: {
            Text(String(localized: "This name is what the coach will say when it recognises the route — \"Following Daily 1\".", bundle: LanguageManager.appBundle))
        }
    }

    @ViewBuilder
    private var saveRouteState: some View {
        if let savedID = savedRouteIDForThisSession,
           let saved = savedRouteStore.routes.first(where: { $0.id == savedID }) {
            Text(String(localized: "Saved as \"\(saved.name)\". The coach will recognise this on future workouts — same direction or reversed.", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(String(localized: "Save this walk so the coach recognises it next time. The whole route — including any out-and-back you did mid-walk — is saved verbatim. Match is direction-agnostic.", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if routeSaveFailed {
                Text(String(localized: "Your change couldn't be saved. Try again.", bundle: LanguageManager.appBundle))
                    .font(.caption2)
                    .foregroundStyle(AppTheme.alert)
            }
            addToLibraryButton
        }
    }

    private var addToLibraryButton: some View {
        Button {
            // Pre-fill a sensible default ("<sport> N", e.g. "Run 3")
            // so the common case is one tap. User can edit before
            // confirming.
            newRouteName = defaultSavedRouteName()
            showSaveRouteSheet = true
        } label: {
            HStack {
                Image(systemName: "plus.circle.fill")
                Text(String(localized: "Add to my route library", bundle: LanguageManager.appBundle))
                    .font(.subheadline.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(AppTheme.fitnessAccent)
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var saveRouteHeader: some View {
        HStack {
            Image(systemName: "map.circle.fill")
                .foregroundStyle(AppTheme.fitnessAccent)
            Text(String(localized: "Route library", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Spacer()
        }
    }

    func defaultSavedRouteName() -> String {
        let sportName = session.workoutMetadata?.sport.localizedName ?? String(localized: "Workout", bundle: LanguageManager.appBundle)
        // Count how many already-saved routes for this sport exist; new
        // route gets the next ordinal as a placeholder. User can edit.
        let existingForSport = savedRouteStore.routes.filter {
            $0.sport == session.workoutMetadata?.sport
        }.count
        return "\(sportName) \(existingForSport + 1)"
    }

    /// A name left blank saves under the default "<sport> N" name rather than
    /// closing the alert with nothing saved. A library that cannot be written
    /// keeps the Add button, with the failure said under it.
    func commitSavedRoute() {
        let trimmed = newRouteName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? defaultSavedRouteName() : trimmed
        guard let saved = SavedRoute.from(session: session, name: name) else { return }
        routeSaveFailed = !savedRouteStore.add(saved)
        guard !routeSaveFailed else { return }
        savedRouteIDForThisSession = saved.id
        // Kick off the road-name enrichment in the background. The user
        // doesn't wait on this — the route is immediately usable; road
        // names will appear within ~5–15 s as CLGeocoder responds. Once
        // enriched, the AI coach will say "the climb on Elm Street" on
        // the next workout, without any extra tap.
        savedRouteStore.enrichWithRoadNames(routeID: saved.id, geocoder: roadGeocoder)
    }
}

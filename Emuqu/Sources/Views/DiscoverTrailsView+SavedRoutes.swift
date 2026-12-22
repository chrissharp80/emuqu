// The Saved tab: the saved routes filtered by length, ascent and search text,
// their rows, the empty note, and picking one.

@preconcurrency import CoreLocation
import MapKit
import SwiftUI

extension DiscoverTrailsView {
    /// Saved routes filtered by length, ascent, and free-text search.
    /// Same filter UX across both tabs so the user only learns one set
    /// of controls.
    /// The bounds are ordered first, so an inverted min/max (min dragged past
    /// max) filters the same range as the search (`serviceFilters`) instead
    /// of emptying the list.
    private var filteredSavedRoutes: [SavedRoute] {
        let lengths = lengthBounds
        let ascents = ascentBounds
        let q = savedSearchText.trimmingCharacters(in: .whitespaces)
        return savedRouteStore.routes.filter { route in
            Self.contains(lengths, route.totalDistanceMeters / 1_000)
                && Self.contains(ascents, route.totalAscentMeters)
                && (q.isEmpty || route.name.localizedCaseInsensitiveContains(q))
        }.sorted { $0.createdAt > $1.createdAt }
    }

    @ViewBuilder
    var savedRoutesList: some View {
        savedRoutesStack
    }

    private var savedRoutesStack: some View {
        VStack(alignment: .leading, spacing: 8) {
            savedRouteSearchField
            savedRouteRows
        }
    }

    private var savedRouteSearchField: some View {
        HStack {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(AppTheme.textSecondary)
            TextField(String(localized: "Search by name", bundle: LanguageManager.appBundle), text: $savedSearchText)
                .font(.caption)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(AppTheme.cardBackground))
    }

    private func savedRouteRow(_ saved: SavedRoute) -> some View {
        SavedRouteRow(saved: saved) { pickSavedRoute(saved) }
    }

    @ViewBuilder
    private var savedRouteRows: some View {
        let routes = filteredSavedRoutes
        if routes.isEmpty {
            emptySavedRoutesNote
        } else {
            ForEach(routes) { saved in
                savedRouteRow(saved)
            }
        }
    }

    /// Two different empties: nothing saved at all, versus nothing matching the
    /// current filters — the fix differs, so the copy does too.
    @ViewBuilder
    private var emptySavedRoutesNote: some View {
        if savedRouteStore.routes.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "tray")
                    .foregroundStyle(AppTheme.textSecondary)
                Text(String(localized: "Nothing saved yet. Run a workout, then tap \"Add to my route library\" on the post-workout summary — or pick a discovered trail (it gets auto-saved).", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            .padding(12)
            .background(AppTheme.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
            Text(String(localized: "No saved routes match the current filters. Widen the length / ascent range above.", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
                .padding(12)
                .background(AppTheme.cardBackground)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    private func pickSavedRoute(_ saved: SavedRoute) {
        let route = saved.toRoute()
        onTrailPicked(route)
        dismiss()
    }
}

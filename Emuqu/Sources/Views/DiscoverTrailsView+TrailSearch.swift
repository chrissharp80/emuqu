// Running a trail search: the one location fix it needs and the hint when
// none arrives, the service query, and publishing its results.

@preconcurrency import CoreLocation
import MapKit
import SwiftUI

extension DiscoverTrailsView {
    /// Waiting-for-fix hint, or — when location access is denied — the
    /// reason plus a way to Settings, since no fix will ever arrive.
    var locationHint: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "location.slash.fill")
                    .foregroundStyle(AppTheme.textSecondary)
                Text(locationHintText)
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
            }
            if locationDenied { openLocationSettingsButton }
            if locationGaveUp, !locationDenied { retryLocationButton }
        }
        .padding(12)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var locationHintText: String {
        if locationDenied {
            return String(localized: "Location access is off. Trail search needs your current location to know where to look — turn on location access for Emuqu in Settings.", bundle: LanguageManager.appBundle)
        }
        if locationGaveUp {
            return String(localized: "Couldn't get a GPS fix. Trail search needs your current location to know where to look. Step outdoors or near a window, then try again.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Waiting for a GPS fix. Trail search needs your current location to know where to look. Step outdoors or near a window.", bundle: LanguageManager.appBundle)
    }

    private var retryLocationButton: some View {
        Button(String(localized: "Try again", bundle: LanguageManager.appBundle)) { locationAttempt += 1 }
            .font(.caption.weight(.semibold))
            .frame(minHeight: 44)
    }

    private var openLocationSettingsButton: some View {
        Button {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        } label: {
            Label(String(localized: "Open Settings", bundle: LanguageManager.appBundle), systemImage: "gear")
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
    }

    /// One fix for trail search (`LocationFinder`): it asks for permission
    /// when never asked, and gives up after its timeout, when the sheet
    /// offers "Try again". Cancelled with the sheet.
    func findLocation() async {
        locationGaveUp = false
        do {
            currentLocation = try await LocationFinder.detachedFirstUsableLocation()
            locationDenied = false
        } catch {
            switch TrailSearchLocationFailure.of(error) {
            case .denied: locationDenied = true
            case .gaveUp:
                debugLog("[DiscoverTrails] location failed: \(error)")
                locationGaveUp = true
            case .cancelled: return
            }
        }
    }

    func runSearch() {
        guard let loc = currentLocation else {
            errorText = String(localized: "Need a GPS fix to search.", bundle: LanguageManager.appBundle)
            return
        }
        let f = serviceFilters()
        errorText = nil
        results = []
        isSearching = true
        searchTask?.cancel()
        searchTask = Task { await searchAndPublish(near: loc, filters: f) }
    }

    /// A child of `searchTask`, so cancelling it cancels the request; a
    /// cancelled search publishes nothing.
    private func searchAndPublish(near loc: CLLocation, filters: TrailDiscoveryService.SearchFilters) async {
        let service = dependencies.location.trailDiscoveryService
        do {
            let trails = try await service.search(near: loc, filters: filters)
            guard !Task.isCancelled else { return }
            finishSearch(trails: trails, error: nil)
        } catch {
            guard !Task.isCancelled else { return }
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            finishSearch(trails: nil, error: message)
        }
    }

    @MainActor
    private func finishSearch(trails: [TrailDiscoveryService.DiscoveredTrail]?, error: String?) {
        if let trails { results = trails }
        errorText = error
        isSearching = false
    }

    /// Translate UI sliders into service-shape filters.
    private func serviceFilters() -> TrailDiscoveryService.SearchFilters {
        var f = filters
        f.radiusMeters = radiusKm * 1000
        // Ordered like `filteredSavedRoutes`, so min dragged past max searches
        // the range between them rather than only trails of exactly min.
        let lengths = lengthBounds
        f.minLengthMeters = max(0, lengths.lo) * 1000
        f.maxLengthMeters = lengths.hi.map { $0 * 1000 }
        return f
    }
}

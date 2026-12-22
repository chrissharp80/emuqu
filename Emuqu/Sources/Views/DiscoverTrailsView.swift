// `@preconcurrency`: CLLocationManager and CLHeading predate Sendable.
@preconcurrency import CoreLocation
import MapKit
import SwiftUI

// MARK: - DiscoverTrailsView
//
// Searches OpenStreetMap (via TrailDiscoveryService) for hiking, MTB,
// and road-cycling trails near the user. Surfaced from the Fitness
// tab's route picker — when the user is already in the "what should
// I run today?" mindset, the entry point is contextually right there
// next to "Load GPX" and "Saved routes".
//
// Two-phase UX:
//   1. Filters sheet — sport, radius, length range, difficulty
//   2. Results list — name + length + difficulty + distance from you
//      (OSM carries no elevation, so no ascent), with map preview on tap
//      and "Use this trail" button
//
// Picking a trail does TWO things:
//   • Binds the parsed trail as `pickedRoute` on the Start flow so the
//     workout starts with the route already attached
//   • Saves it to the user's library (`SavedRouteStore`) so it can be
//     picked again and recognised later — a user who searched for trails
//     is presumably going to want them next time too.
struct DiscoverTrailsView: View {
    @Environment(\.dependencies) var dependencies
    @Environment(\.dismiss) var dismiss
    @Environment(\.openURL) var openURL
    /// Returning from Settings with location turned on runs the lookup again.
    @Environment(\.scenePhase) private var scenePhase
    /// The fix trail search looks around (`findLocation`).
    @State var currentLocation: CLLocation?
    @State var locationDenied = false
    @State var locationGaveUp = false
    /// Bumped by "Try again" to run the lookup again.
    @State var locationAttempt = 0
    var savedRouteStore: SavedRouteStore { dependencies.location.savedRouteStore }
    /// Called when the user picks a trail and confirms. Receives a
    /// `Route` ready to bind as the workout's planned route.
    let onTrailPicked: (Route) -> Void

    /// Order matters — `saved` appears first so the default tab on open
    /// is the user's own library. The user pointed out: "discover isn't
    /// my daily walk. very misleading to put something i do every day in
    /// a 'discover' tab." Their saved routes get top billing; finding
    /// new trails is the secondary action.
    enum Tab: String, CaseIterable, Identifiable {
        case saved, findNew
        var id: String { rawValue }
        var title: String {
            switch self {
            case .saved: return String(localized: "My routes", bundle: LanguageManager.appBundle)
            case .findNew: return String(localized: "Find new", bundle: LanguageManager.appBundle)
            }
        }
    }

    @State var tab: Tab = .saved
    @State var filters = TrailDiscoveryService.SearchFilters(activity: .hiking)
    @State var results: [TrailDiscoveryService.DiscoveredTrail] = []
    @State var isSearching = false
    @State var errorText: String?
    /// The running trail search; cancelled by a new search and when the sheet
    /// closes, so no request outlives the screen.
    @State var searchTask: Task<Void, Never>?
    @State var radiusKm: Double = 10
    @State var minLengthKm: Double = 0
    /// Max length stepper (km). At the stepper's top (`lengthStepperMaxKm`,
    /// the default) it means "no max", so a long saved route is never hidden
    /// by a cap the user did not set.
    @State var maxLengthKm: Double = Self.lengthStepperMaxKm
    /// Min ascent slider (meters). 0 = no min. Filters the saved-routes
    /// list only: discovered trails carry no elevation data.
    @State var minAscentMeters: Double = 0
    /// Max ascent slider (meters). Capped at 2000 m which covers most
    /// non-alpine hike/bike routes; alpine users can pick "no max" by
    /// leaving the slider at the right edge (`ascentSliderMaxMeters`).
    @State var maxAscentMeters: Double = Self.ascentSliderMaxMeters
    /// Top of the max-length stepper; that value reads as "no max".
    static let lengthStepperMaxKm = 100.0
    /// Right edge of the max-ascent slider; that value reads as "no max".
    static let ascentSliderMaxMeters = 2_000.0
    @State var savedSearchText: String = ""

    var body: some View {
        NavigationStack {
            trailsScroll
        }
    }

    private var trailsScroll: some View {
        ScrollView {
            trailsStack
        }
        .background(AppTheme.background)
        .navigationTitle(String(localized: "Pick a route", bundle: LanguageManager.appBundle))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            trailsToolbar
        }
        .task(id: locationAttempt) { await findLocation() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, locationDenied { locationAttempt += 1 }
        }
        .onDisappear {
            searchTask?.cancel()
            searchTask = nil
        }
    }

    @ToolbarContentBuilder
    private var trailsToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Cancel", bundle: LanguageManager.appBundle)) { dismiss() }
        }
    }

    private var trailsStack: some View {
        VStack(alignment: .leading, spacing: 14) {
            sourcePicker
                .pickerStyle(.segmented)

            locationPrompt
            filtersCard
            searchButton

            errorNotice

            discoverResults
            osmAttribution
        }
        .padding(16)
    }

    /// ODbL attribution for the OpenStreetMap data on this sheet: the search
    /// results, and saved routes that came from a search. Saved routes carry
    /// no record of where they came from, so the saved tab credits the trails
    /// saved from Find new as a group.
    @ViewBuilder
    private var osmAttribution: some View {
        if tab == .findNew {
            OpenStreetMapAttribution(
                text: String(localized: "Trail data © OpenStreetMap contributors", bundle: LanguageManager.appBundle)
            )
        } else if !savedRouteStore.routes.isEmpty {
            OpenStreetMapAttribution(
                text: String(localized: "Trails saved from Find new: © OpenStreetMap contributors", bundle: LanguageManager.appBundle)
            )
        }
    }

    private var sourcePicker: some View {
        Picker(String(localized: "Source", bundle: LanguageManager.appBundle), selection: $tab) {
            ForEach(Tab.allCases) { t in
                Text(t.title).tag(t)
            }
        }
    }

    // MARK: - Subviews

    var discoverIntro: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Find a new route", bundle: LanguageManager.appBundle))
                .font(.headline)
                .foregroundStyle(AppTheme.textPrimary)
            Text(String(localized: "Searches OpenStreetMap for named trails near your current location. Pick one and it loads as today's route — and saves to your library so you can pick it again next time.", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    var savedIntro: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Your saved routes", bundle: LanguageManager.appBundle))
                .font(.headline)
                .foregroundStyle(AppTheme.textPrimary)
            Text(String(localized: "Routes you've saved to your library. Tap one to bind as today's route — the coach will recognise the same loop in either direction.", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

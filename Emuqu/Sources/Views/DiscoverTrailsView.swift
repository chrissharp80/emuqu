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
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var location = SearchLocationProbe()
    private var savedRouteStore: SavedRouteStore { dependencies.location.savedRouteStore }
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
    @State private var results: [TrailDiscoveryService.DiscoveredTrail] = []
    @State private var isSearching = false
    @State private var errorText: String?
    /// The running trail search; cancelled by a new search and when the sheet
    /// closes, so no request outlives the screen.
    @State private var searchTask: Task<Void, Never>?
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
    @State private var savedSearchText: String = ""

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
        .onAppear {
            location.start()
        }
        .onDisappear {
            location.stop()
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

    @ViewBuilder
    private var locationPrompt: some View {
        if tab == .findNew {
            discoverIntro
        } else {
            savedIntro
        }
    }

    @ViewBuilder
    private var searchButton: some View {
        if tab == .findNew {
            Button {
                runSearch()
            } label: {
                bodyLabel
            }
            .buttonStyle(.plain)
            .disabled(isSearching || location.currentLocation == nil)
        }
    }

    @ViewBuilder
    private var errorNotice: some View {
        if let err = errorText {
            errorBanner(err)
        }
    }

    @ViewBuilder
    private var discoverResults: some View {
        if tab == .findNew {
            discoverResultRows
            if location.currentLocation == nil {
                locationHint
            }
        } else {
            savedRoutesList
        }
    }

    @ViewBuilder
    private var discoverResultRows: some View {
        if !results.isEmpty {
            Text(String(localized: "Results", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
                .padding(.top, 4)
            ForEach(filteredDiscoverResults) { trail in
                discoverRow(trail)
            }
        }
    }

    private func discoverRow(_ trail: TrailDiscoveryService.DiscoveredTrail) -> some View {
        TrailRow(
            trail: trail,
            userLocation: location.currentLocation,
            onPick: { pickTrail(trail) }
        )
    }

    private var sourcePicker: some View {
        Picker(String(localized: "Source", bundle: LanguageManager.appBundle), selection: $tab) {
            ForEach(Tab.allCases) { t in
                Text(t.title).tag(t)
            }
        }
    }

    private var bodyLabel: some View {
        HStack {
            if isSearching {
                ProgressView().tint(.white)
                Text(String(localized: "Searching…", bundle: LanguageManager.appBundle))
            } else {
                Image(systemName: "magnifyingglass")
                Text(String(localized: "Search trails near me", bundle: LanguageManager.appBundle))
            }
        }
        .font(.subheadline.weight(.medium))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(AppTheme.terracotta)
        .foregroundStyle(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Subviews

    private var discoverIntro: some View {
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

    private var savedIntro: some View {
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

    /// Discover results filtered by length only. The Overpass query
    /// carries no elevation (that would need a separate DEM lookup per
    /// trail), so the ascent sliders don't apply to discovered trails.
    private var filteredDiscoverResults: [TrailDiscoveryService.DiscoveredTrail] {
        let lengths = lengthBounds
        return results.filter { Self.contains(lengths, $0.lengthMeters / 1_000) }
    }

    /// The length range in km, ordered (a min stepped past max still filters
    /// the range between them); `hi` is nil for "no max" (max stepper at its top).
    var lengthBounds: (lo: Double, hi: Double?) {
        let lo = min(minLengthKm, maxLengthKm)
        let hi = max(minLengthKm, maxLengthKm)
        return (lo, hi >= Self.lengthStepperMaxKm ? nil : hi)
    }

    /// The ascent range in meters, ordered like `lengthBounds`; `hi` is nil
    /// for "no max" (max slider at its right edge).
    var ascentBounds: (lo: Double, hi: Double?) {
        let lo = min(minAscentMeters, maxAscentMeters)
        let hi = max(minAscentMeters, maxAscentMeters)
        return (lo, hi >= Self.ascentSliderMaxMeters ? nil : hi)
    }

    private static func contains(_ bounds: (lo: Double, hi: Double?), _ value: Double) -> Bool {
        value >= bounds.lo && (bounds.hi.map { value <= $0 } ?? true)
    }

    @ViewBuilder
    private var savedRoutesList: some View {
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

    /// With nothing selected, a tap selects that one difficulty (min = max).
    /// Then a tap on either end of the range clears it; a tap above the min
    /// moves max there (extending the range, or narrowing it from the top when
    /// inside); a tap below the min moves min there. A simple two-tap UX for
    /// "show easy through moderate" without making the user manage two
    /// separate pickers.
    ///
    /// No force-unwrap of `filters.minDifficulty` inside the
    /// second branch. The outer `nil` check would guard it in practice, but the
    /// spec forbids force-unwrap. Bound with `if let` for clarity and
    /// future-proofing.
    func cycleDifficulty(_ d: TrailDiscoveryService.Difficulty) {
        guard let minDifficulty = filters.minDifficulty else {
            filters.minDifficulty = d
            filters.maxDifficulty = d
            return
        }
        let alreadyAnEndpoint = filters.minDifficulty == d || filters.maxDifficulty == d
        if alreadyAnEndpoint {
            filters.minDifficulty = nil
            filters.maxDifficulty = nil
        } else if d > minDifficulty {
            filters.maxDifficulty = d
        } else {
            filters.minDifficulty = d
        }
    }

    static func difficultyColor(_ d: TrailDiscoveryService.Difficulty) -> Color {
        switch d {
        case .easy: return .green
        case .moderate: return AppTheme.warning
        case .hard: return .orange
        case .expert: return .red
        case .unknown: return AppTheme.textTertiary
        }
    }

    /// The range the saved-routes filter applies: ordered, so crossed sliders
    /// read low–high, and "no max" at the max slider's right edge.
    var ascentRangeLabel: String {
        Self.rangeLabel(ascentBounds, from: .meters, to: unitsAreImperial ? .feet : .meters)
    }

    /// "lo–hi unit", or "lo unit–no max" when the range has no upper bound.
    static func rangeLabel(_ bounds: (lo: Double, hi: Double?), from stored: UnitLength, to unit: UnitLength) -> String {
        let lo = Measurement(value: bounds.lo, unit: stored).converted(to: unit).value
        guard let storedHi = bounds.hi else {
            return "\(lengthText(lo, unit))–\(String(localized: "no max", bundle: LanguageManager.appBundle))"
        }
        let hi = Measurement(value: storedHi, unit: stored).converted(to: unit).value
        return "\(wholeNumber(lo))–\(lengthText(hi, unit))"
    }

    /// "12 km" / "40 ft" in the app language, rounded to a whole number.
    static func lengthText(_ value: Double, _ unit: UnitLength) -> String {
        let style = Measurement<UnitLength>.FormatStyle(
            width: .abbreviated,
            locale: LanguageManager.appLocale,
            usage: .asProvided,
            numberFormatStyle: FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0))
        )
        return Measurement(value: value, unit: unit).formatted(style)
    }

    static func wholeNumber(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)).locale(LanguageManager.appLocale))
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(text)
                .font(.caption)
                .foregroundStyle(AppTheme.textPrimary)
            Spacer()
        }
        .padding(12)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    /// Waiting-for-fix hint, or — when location access is denied — the
    /// reason plus a way to Settings, since no fix will ever arrive.
    private var locationHint: some View {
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
            if location.isDenied { openLocationSettingsButton }
            if location.gaveUp, !location.isDenied { retryLocationButton }
        }
        .padding(12)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var locationHintText: String {
        if location.isDenied {
            return String(localized: "Location access is off. Trail search needs your current location to know where to look — turn on location access for Emuqu in Settings.", bundle: LanguageManager.appBundle)
        }
        if location.gaveUp {
            return String(localized: "Couldn't get a GPS fix. Trail search needs your current location to know where to look. Step outdoors or near a window, then try again.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Waiting for a GPS fix. Trail search needs your current location to know where to look. Step outdoors or near a window.", bundle: LanguageManager.appBundle)
    }

    private var retryLocationButton: some View {
        Button(String(localized: "Try again", bundle: LanguageManager.appBundle)) { location.start() }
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

    // MARK: - Logic

    var unitsAreImperial: Bool {
        UnitsPreferenceStore.current.resolved == .imperial
    }

    /// The range both tabs filter by: ordered, with "no max" at the max
    /// stepper's top.
    var lengthRangeLabel: String {
        Self.rangeLabel(lengthBounds, from: .kilometers, to: unitsAreImperial ? .miles : .kilometers)
    }

    /// Single value label for the length steppers, in the
    /// user's units. The stepper still stores/steps in km (the trail
    /// search filter is metric); this only formats the displayed number.
    func stepperLengthLabel(_ km: Double) -> String {
        let unit: UnitLength = unitsAreImperial ? .miles : .kilometers
        return Self.lengthText(Measurement(value: km, unit: UnitLength.kilometers).converted(to: unit).value, unit)
    }

    /// The max stepper's value, or "no max" at the stepper's top.
    var maxStepperLengthLabel: String {
        maxLengthKm >= Self.lengthStepperMaxKm
            ? String(localized: "no max", bundle: LanguageManager.appBundle)
            : stepperLengthLabel(maxLengthKm)
    }

    private func runSearch() {
        guard let loc = location.currentLocation else {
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

    private func pickTrail(_ trail: TrailDiscoveryService.DiscoveredTrail) {
        // Convert OSM coords → CLLocation track → Route. Use the trail's
        // workout-side sport so SavedRoute matching scopes correctly.
        let track = trail.trackpoints.map {
            CLLocation(latitude: $0.latitude, longitude: $0.longitude)
        }
        let route = Route.fromGPX(name: trail.name, track: track)
        saveToLibrary(trail, track: track, route: route)
        onTrailPicked(route)
        dismiss()
    }

    /// Save to library FIRST so road-name enrichment fires before the user
    /// has even started the workout. The recogniser's bidirectional matching
    /// will then pick this trail up automatically on future runs. A trail
    /// already in the library — the same OSM way picked on an earlier search,
    /// so the same encoded polyline — is not added again.
    private func saveToLibrary(_ trail: TrailDiscoveryService.DiscoveredTrail, track: [CLLocation], route: Route) {
        guard let polyline = WorkoutAnalyzer.encodePolyline(track: track),
              !savedRouteStore.routes.contains(where: { $0.encodedPolyline == polyline }),
              let saved = makeSavedRoute(name: trail.name, sport: trail.activity.workoutSport, polyline: polyline, route: route)
        else { return }
        guard savedRouteStore.add(saved) else {
            debugLog("[DiscoverTrails] Trail not added to the route library: the library can't be read right now", level: .warning)
            return
        }
        savedRouteStore.enrichWithRoadNames(routeID: saved.id, geocoder: dependencies.location.roadGeocodingService)
    }

    private func makeSavedRoute(name: String, sport: Sport, polyline: Data, route: Route) -> SavedRoute? {
        SavedRoute(
            id: UUID(),
            name: name,
            createdAt: Date(),
            sport: sport,
            encodedPolyline: polyline,
            totalDistanceMeters: route.totalDistanceMeters,
            totalAscentMeters: route.totalAscentMeters,
            totalDescentMeters: route.totalDescentMeters,
            climbCount: route.climbs.count,
            enrichedClimbs: nil  // populated by enrichWithRoadNames after add()
        )
    }
}

// MARK: - OpenStreetMap attribution

/// The credit the OpenStreetMap licence (ODbL) asks for wherever its data is
/// shown, linked to openstreetmap.org/copyright.
struct OpenStreetMapAttribution: View {
    let text: String

    var body: some View {
        if let url = URL(string: "https://www.openstreetmap.org/copyright") {
            Link(destination: url) {
                Text(text)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.sageText)
                    .underline()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        }
    }
}

// MARK: - Trail row

// MARK: - Saved-route row
//
// Same visual rhythm as TrailRow so the two tabs read like the same
// surface with different sources. Distance + ascent + climb count
// instead of difficulty (saved routes don't carry an OSM difficulty
// rating). Tap-anywhere binds the route as today's pick.
private struct SavedRouteRow: View {
    let saved: SavedRoute
    let onPick: () -> Void

    var body: some View {
        Button(action: onPick) { savedRouteCard }
            .buttonStyle(.plain)
    }

    private var savedRouteCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            savedRouteTitleRow
            savedRouteStatsRow
            Text(String(localized: "Saved \(relativeSavedAt)", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var savedRouteTitleRow: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(saved.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                Text(saved.sport.localizedName)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            Spacer()
            namedClimbsBadge
        }
    }

    /// Shown when at least one climb on the route resolved to a road name.
    @ViewBuilder
    private var namedClimbsBadge: some View {
        if saved.enrichedClimbs?.contains(where: { $0.roadName != nil }) ?? false {
            Image(systemName: "signpost.right.fill")
                .font(.caption)
                .foregroundStyle(AppTheme.terracotta)
        }
    }

    private var savedRouteStatsRow: some View {
        HStack(spacing: 14) {
            Label(distanceLabel, systemImage: "ruler")
            Label(ascentLabel, systemImage: "mountain.2.fill")
            Label(String(localized: "\(saved.climbCount) climbs", bundle: LanguageManager.appBundle), systemImage: "arrow.up.right")
        }
        .font(.caption2)
        .foregroundStyle(AppTheme.textSecondary)
    }

    private var distanceLabel: String {
        UnitsPreferenceStore.current.resolved.formatDistance(meters: saved.totalDistanceMeters)
    }

    private var ascentLabel: String {
        let unit: UnitLength = UnitsPreferenceStore.current.resolved == .imperial ? .feet : .meters
        let value = Measurement(value: saved.totalAscentMeters, unit: UnitLength.meters).converted(to: unit).value
        return "↑" + DiscoverTrailsView.lengthText(value, unit)
    }

    private var relativeSavedAt: String {
        let f = RelativeDateTimeFormatter()
        f.locale = LanguageManager.appLocale
        f.unitsStyle = .abbreviated
        return f.localizedString(for: saved.createdAt, relativeTo: Date())
    }
}

private struct TrailRow: View {
    let trail: TrailDiscoveryService.DiscoveredTrail
    let userLocation: CLLocation?
    let onPick: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            trailTitleRow
            trailStatsRow
            mapPreview
                .frame(height: 110)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            useThisTrailButton
        }
        .padding(12)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var trailTitleRow: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(trail.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                trailDescriptor
            }
            Spacer()
            difficultyBadge
        }
    }

    @ViewBuilder
    private var trailDescriptor: some View {
        if let descriptor = trail.descriptor {
            Text(descriptor)
                .font(.caption2)
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    private var trailStatsRow: some View {
        HStack(spacing: 14) {
            Label(lengthLabel, systemImage: "ruler")
            distanceFromUserLabel
        }
        .font(.caption2)
        .foregroundStyle(AppTheme.textSecondary)
    }

    @ViewBuilder
    private var distanceFromUserLabel: some View {
        if let userLocation {
            Label(distanceLabel(from: userLocation), systemImage: "location")
        }
    }

    private var useThisTrailButton: some View {
        Button(action: onPick) {
            HStack {
                Image(systemName: "arrow.forward.circle.fill")
                Text(String(localized: "Use this trail", bundle: LanguageManager.appBundle))
                    .font(.caption.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(AppTheme.terracotta.opacity(0.12))
            .foregroundStyle(AppTheme.terracotta)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private var lengthLabel: String {
        let units = UnitsPreferenceStore.current.resolved
        return units.formatDistance(meters: trail.lengthMeters)
    }

    private func distanceLabel(from loc: CLLocation) -> String {
        let units = UnitsPreferenceStore.current.resolved
        let dist = trail.distanceFrom(loc)
        return String(localized: "\(units.formatDistance(meters: dist)) away", bundle: LanguageManager.appBundle)
    }

    private var difficultyBadge: some View {
        let color = DiscoverTrailsView.difficultyColor(trail.difficulty)
        return Text(trail.difficulty.displayName)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.18))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    @ViewBuilder
    private var mapPreview: some View {
        // SwiftUI Map with the trail polyline overlaid. Camera fits
        // automatically via `bounds(for:)` on the coordinate set.
        let region = mapRegion()
        Map(initialPosition: .region(region), interactionModes: []) {
            MapPolyline(coordinates: trail.trackpoints)
                .stroke(AppTheme.terracotta, lineWidth: 3)
        }
        .allowsHitTesting(false)
    }

    private func mapRegion() -> MKCoordinateRegion {
        let lats = trail.trackpoints.map(\.latitude)
        let lons = trail.trackpoints.map(\.longitude)
        guard let minLat = lats.min(), let maxLat = lats.max(),
              let minLon = lons.min(), let maxLon = lons.max()
        else {
            return MKCoordinateRegion(
                center: trail.centerCoord,
                span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
            )
        }
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(
                latitudeDelta: max((maxLat - minLat) * 1.4, 0.005),
                longitudeDelta: max((maxLon - minLon) * 1.4, 0.005)
            )
        )
    }
}

// MARK: - SearchLocationProbe
//
// Lightweight CoreLocation wrapper just for the discover sheet: it keeps
// location updates running until the first fix, then stops them, and drops
// the request when the sheet closes. Trail search needs one location, not
// continuous tracking.
@MainActor
@Observable
final class SearchLocationProbe: NSObject, CLLocationManagerDelegate {
    /// What a location failure means for the wait.
    enum FailureOutcome: Equatable {
        /// No fix yet; Core Location keeps trying (`kCLErrorLocationUnknown`).
        case keepWaiting
        /// Location access is denied, so no fix will arrive.
        case denied
        /// Any other failure: updates stop and the sheet offers "Try again".
        case gaveUp
    }

    var currentLocation: CLLocation?
    /// Location access is denied or restricted, so no fix will arrive.
    var isDenied = false
    /// Core Location failed for a reason other than no fix yet; the sheet
    /// offers "Try again" instead of waiting.
    var gaveUp = false
    /// Built on first use: the view constructs this probe as `@State`, and
    /// SwiftUI evaluates that initial value on every parent render.
    @ObservationIgnored private lazy var manager: CLLocationManager = {
        let manager = CLLocationManager()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        return manager
    }()

    func start() {
        let status = manager.authorizationStatus
        isDenied = Self.isDenied(status)
        gaveUp = false
        if status == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        manager.startUpdatingLocation()
    }

    func stop() {
        manager.stopUpdatingLocation()
    }

    /// `kCLErrorLocationUnknown` is the "no fix yet, still trying" error of
    /// continuous updates (`CLError.h`); denied access ends the wait; any
    /// other failure gives up.
    nonisolated static func outcome(for code: CLError.Code?) -> FailureOutcome {
        switch code {
        case .locationUnknown?: .keepWaiting
        case .denied?: .denied
        default: .gaveUp
        }
    }

    nonisolated private static func isDenied(_ status: CLAuthorizationStatus) -> Bool {
        status == .denied || status == .restricted
    }

    private func handleFailure(_ outcome: FailureOutcome) {
        switch outcome {
        case .keepWaiting:
            return
        case .denied:
            isDenied = true
        case .gaveUp:
            gaveUp = true
            manager.stopUpdatingLocation()
        }
    }

    /// The first fix is all trail search needs, so updates stop with it.
    private func receive(_ location: CLLocation) {
        currentLocation = location
        manager.stopUpdatingLocation()
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in
            self.receive(loc)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let outcome = Self.outcome(for: (error as? CLError)?.code)
        debugLog("[DiscoverTrails] location failed (\(outcome)): \(error.localizedDescription)")
        Task { @MainActor in
            self.handleFailure(outcome)
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        let denied = Self.isDenied(status)
        let authorized = status == .authorizedWhenInUse || status == .authorizedAlways
        Task { @MainActor in
            self.isDenied = denied
            if authorized { self.manager.startUpdatingLocation() }
        }
    }
}

// The pre-flight route choice when no route is bound: saved routes lead (per research: "saved
// routes lead, discover follows"), with GPX import and "Find a trail", the dominant CTA when none is saved.

import CoreLocation
import MapKit
import SwiftUI

struct RoutePicker: View {
    @Environment(\.dependencies) var dependencies
    let plan: WorkoutPlanModel
    private var savedStore: SavedRouteStore { dependencies.location.savedRouteStore }
    @State var showingDiscoverSheet = false
    @State var showingGPXImporter = false
    @State var gpxImportError: String?

    var body: some View {
        withRouteImporters(pickerStack)
    }

    private var pickerStack: some View {
        VStack(alignment: .leading, spacing: 10) {
            let saved = savedStore.routes(for: plan.selectedSport)
            savedRoutesSection(saved)
            routeActionButtons
            Text(String(localized: "Or just go — record now, save the path as a route at the end.", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    // The two ways a route can arrive from outside the picker: the trail
    // discovery sheet and a GPX file. Both land on `plan.selectedRoute`.
    private func withRouteImporters(_ content: some View) -> some View {
        content
            .sheet(isPresented: $showingDiscoverSheet) {
                DiscoverTrailsView { route in
                    plan.selectedRoute = route
                }
            }
            .fileImporter(
                isPresented: $showingGPXImporter,
                allowedContentTypes: [.init(filenameExtension: "gpx") ?? .data, .xml, .data],
                allowsMultipleSelection: false
            ) { result in
                importGPX(result)
            }
            .alert(
                String(localized: "Import failed", bundle: LanguageManager.appBundle),
                isPresented: Binding(get: { gpxImportError != nil }, set: { if !$0 { gpxImportError = nil } })
            ) { gpxErrorDismiss } message: { Text(gpxImportError ?? "") }
    }

    private var gpxErrorDismiss: some View {
        Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) { gpxImportError = nil }
    }

    /// A file the importer could not hand over is reported like one that
    /// could not be read, not dropped.
    private func importGPX(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            debugLog("[Preflight] GPX file picker failed: \(ImportErrorLog.describe(error))")
            gpxImportError = String(localized: "Couldn't read that GPX file. Check that it contains a track and try again.", bundle: LanguageManager.appBundle)
        case .success(let urls):
            if let url = urls.first { readGPX(at: url) }
        }
    }

    /// The file is read and parsed off the main actor; a long track would
    /// otherwise hold the screen.
    private func readGPX(at url: URL) {
        let sport = plan.selectedSport
        Task {
            let parsed = await Task.detached(priority: .userInitiated) { Self.parsedRoute(at: url, sport: sport) }.value
            switch parsed {
            case .success(let track):
                plan.selectedRoute = Route.fromGPX(
                    name: url.deletingPathExtension().lastPathComponent, track: track.track, segmentStarts: track.segmentStarts
                )
            case .failure(let error):
                debugLog("[Preflight] GPX import failed: \(ImportErrorLog.describe(error))")
                gpxImportError = (error as? GPXImporter.ImportError) == .tooLarge
                    ? error.localizedDescription
                    : String(localized: "Couldn't read that GPX file. Check that it contains a track and try again.", bundle: LanguageManager.appBundle)
            }
        }
    }

    /// GPX arrives as a security-scoped URL; the access has to be released on
    /// every path out, which is why the `defer` sits beside the open.
    nonisolated private static func parsedRoute(at url: URL, sport: Sport) -> Result<ImportedWorkoutTrack, Error> {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        return Result { try GPXImporter.parse(data: try GPXImporter.readFile(at: url), defaultSport: sport) }
    }

    private var routeActionButtons: some View {
        HStack(spacing: 8) {
            findTrailButton
                // The trail search. UI tests find it by this identifier, not
                // by its label, which is copy and changes.
                .accessibilityIdentifier("fitness.findTrail")
            gpxImportButton
        }
    }

    private var gpxImportButton: some View {
        Button {
            showingGPXImporter = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "doc.fill")
                Text(String(localized: "GPX", bundle: LanguageManager.appBundle))
                    .font(.caption.weight(.medium))
            }
            .frame(maxWidth: 80)
            .padding(.vertical, 8)
            .background(AppTheme.background.opacity(0.5))
            .foregroundStyle(AppTheme.textSecondary)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private var findTrailButton: some View {
        Button {
            showingDiscoverSheet = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "binoculars.fill")
                Text(String(localized: "Find a trail", bundle: LanguageManager.appBundle))
                    .font(.caption.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(AppTheme.fitnessAccent.opacity(0.12))
            .foregroundStyle(AppTheme.fitnessAccent)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func savedRoutesSection(_ saved: [SavedRoute]) -> some View {
        if !saved.isEmpty {
            Text(String(localized: "My routes for \(plan.selectedSport.localizedName)", bundle: LanguageManager.appBundle))
                .font(.caption2.weight(.medium))
                .foregroundStyle(AppTheme.textSecondary)
            savedRouteCarousel(saved)
        } else {
            Text(String(localized: "No saved routes for \(plan.selectedSport.localizedName) yet. Save a route at the end of a workout and it appears here.", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func savedRouteCarousel(_ saved: [SavedRoute]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            savedRouteRow(saved)
        }
    }

    private func savedRouteRow(_ saved: [SavedRoute]) -> some View {
        LazyHStack(spacing: 8) {
            savedRouteCards(saved)
        }
    }

    private func savedRouteCards(_ saved: [SavedRoute]) -> some View {
        ForEach(saved.prefix(8)) { savedRoute in
            savedRouteCard(savedRoute)
        }
    }

    private func savedRouteCard(_ savedRoute: SavedRoute) -> some View {
        SavedRouteCarouselCard(saved: savedRoute) {
            plan.selectedRoute = savedRoute.toRoute()
        }
    }
}

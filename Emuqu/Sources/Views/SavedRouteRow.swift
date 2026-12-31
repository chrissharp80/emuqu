// One saved route in the trail sheet's Saved tab.

@preconcurrency import CoreLocation
import MapKit
import SwiftUI

// MARK: - Saved-route row
//
// Same visual rhythm as TrailRow so the two tabs read like the same
// surface with different sources. Distance + ascent + climb count
// instead of difficulty (saved routes don't carry an OSM difficulty
// rating). Tap-anywhere binds the route as today's pick.
struct SavedRouteRow: View {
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

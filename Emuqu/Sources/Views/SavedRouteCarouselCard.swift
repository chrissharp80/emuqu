// One saved route in the pre-flight route picker's carousel.

import CoreLocation
import MapKit
import SwiftUI

struct SavedRouteCarouselCard: View {
    let saved: SavedRoute
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            cardBody
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var cardBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(saved.name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
                .lineLimit(1)
            metricsLine
        }
        .padding(8)
        .frame(width: 140, alignment: .leading)
        .background(AppTheme.background.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(AppTheme.fitnessAccent.opacity(0.3), lineWidth: 1)
        )
    }

    private var metricsLine: some View {
        HStack(spacing: 6) {
            Text(distanceLabel)
            Text(String(localized: "·", bundle: LanguageManager.appBundle))
            Text(ascentLabel)
        }
        .font(.caption2)
        .foregroundStyle(AppTheme.textSecondary)
    }

    private var distanceLabel: String {
        UnitsPreferenceStore.current.resolved.formatDistance(meters: saved.totalDistanceMeters)
    }

    private var ascentLabel: String {
        "↑" + UnitsPreferenceStore.current.resolved.formatElevation(meters: saved.totalAscentMeters)
    }
}

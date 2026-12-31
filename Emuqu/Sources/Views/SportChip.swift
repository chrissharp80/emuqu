// One sport chip in the workout pre-flight sport row.

import CoreLocation
import MapKit
import SwiftUI

struct SportChip: View {
    let sport: Sport
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            chipLabel
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        // Keyed to the sport, not its display name. A UI
        // test selected these chips with `label CONTAINS "Run"`, which is both
        // localized and ambiguous ("Run" also matches "Trail Run").
        .accessibilityIdentifier("fitness.sport.\(sport.rawValue)")
    }

    @ViewBuilder
    private var chipLabel: some View {
        HStack(spacing: 5) {
            Image(systemName: sport.icon)
                .font(.caption)
            Text(sport.localizedName)
                .font(.subheadline.weight(.medium))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isSelected ? AppTheme.fitnessAccent : AppTheme.cardBackground)
        .foregroundStyle(isSelected ? .white : AppTheme.textPrimary)
        .clipShape(Capsule())
        .overlay(
            Capsule().strokeBorder(
                isSelected ? .clear : AppTheme.fitnessAccent.opacity(0.3),
                lineWidth: 1
            )
        )
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

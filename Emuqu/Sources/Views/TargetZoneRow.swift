// The pre-flight coaching row for the target heart-rate zone.

import CoreLocation
import MapKit
import SwiftUI

struct TargetZoneRow: View {
    let plan: WorkoutPlanModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Target HR zone", bundle: LanguageManager.appBundle))
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.textSecondary)
            zoneChipRow
        }
    }

    private var zoneChipRow: some View {
        HStack(spacing: 6) {
            chip(label: String(localized: "Off", bundle: LanguageManager.appBundle), zone: nil)
            ForEach(1 ... 5, id: \.self) { z in
                chip(label: "Z\(z)", zone: z)
            }
        }
    }

    private func chip(label: String, zone: Int?) -> some View {
        let isSelected = plan.selectedTargetZone == zone
        return Button {
            plan.selectedTargetZone = zone
        } label: {
            Text(label)
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isSelected ? AppTheme.fitnessAccent : AppTheme.background.opacity(0.5))
                .foregroundStyle(isSelected ? .white : AppTheme.textSecondary)
                .clipShape(Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

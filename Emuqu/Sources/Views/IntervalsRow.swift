// The pre-flight coaching row for interval presets.

import CoreLocation
import MapKit
import SwiftUI

struct IntervalsRow: View {
    let plan: WorkoutPlanModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Structured intervals", bundle: LanguageManager.appBundle))
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.textSecondary)
            intervalChips
        }
    }

    private var intervalChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            intervalChipRow
        }
    }

    private var intervalChipRow: some View {
        HStack(spacing: 6) {
            chip(label: String(localized: "Free-form", bundle: LanguageManager.appBundle), isSelected: plan.selectedPlan == nil) {
                plan.selectedPlan = nil
            }
            intervalPresetChips
        }
    }

    private var intervalPresetChips: some View {
        ForEach(IntervalPlan.presets) { preset in
            chip(label: preset.displayName, isSelected: plan.selectedPlan?.id == preset.id) {
                plan.selectedPlan = preset
            }
        }
    }

    private func chip(label: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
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

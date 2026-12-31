import SwiftUI

/// One compact row for the effort tags of a walk, hike or run: the surface,
/// a pack and its weight, and trekking poles. Tapping a chosen surface again
/// clears it; the pack menu offers No pack and weights in the user's units.
/// Nothing is chosen until tapped, so an untouched row leaves every tag nil.
struct WorkoutEffortTagsPicker: View {
    @Binding var tags: WorkoutEffortTags
    let isImperial: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                surfaceChips
                packMenu
                polesChip
            }
        }
    }

    private var surfaceChips: some View {
        ForEach(WorkoutSurface.allCases, id: \.self) { surface in
            EffortTagChip(label: surface.localizedName, isSelected: tags.surface == surface) {
                tags.surface = tags.surface == surface ? nil : surface
            }
            .accessibilityIdentifier("fitness.effort.surface.\(surface.rawValue)")
        }
    }

    private var packMenu: some View {
        Menu {
            Button(String(localized: "No pack", bundle: LanguageManager.appBundle)) { tags.packKg = 0 }
            packWeightChoices
        } label: {
            EffortTagChip.capsule(packTitle, isSelected: (tags.packKg ?? 0) > 0)
        }
        .accessibilityIdentifier("fitness.effort.pack")
    }

    private var packWeightChoices: some View {
        ForEach(PackWeight.choices(isImperial: isImperial, keeping: tags.packKg), id: \.self) { kg in
            Button(PackWeight.label(kg, isImperial: isImperial)) { tags.packKg = kg }
        }
    }

    /// "Pack" until answered, "No pack", or the weight carried.
    private var packTitle: String {
        guard let kg = tags.packKg else { return String(localized: "Pack", bundle: LanguageManager.appBundle) }
        guard kg > 0 else { return String(localized: "No pack", bundle: LanguageManager.appBundle) }
        let weight = PackWeight.label(kg, isImperial: isImperial)
        return String(localized: "Pack \(weight)", bundle: LanguageManager.appBundle)
    }

    private var polesChip: some View {
        EffortTagChip(label: String(localized: "Poles", bundle: LanguageManager.appBundle), isSelected: tags.usedPoles == true) {
            tags.usedPoles = !(tags.usedPoles ?? false)
        }
        .accessibilityIdentifier("fitness.effort.poles")
    }
}

/// The pack weights offered, stored in kilograms whatever the units shown.
enum PackWeight {
    static let kilogramsPerPound = 0.45359237
    private static let metricChoices: [Double] = [5, 10, 15, 20, 25]
    private static let imperialChoicesLb: [Double] = [10, 20, 30, 40, 50]

    /// The weights offered in the user's units, plus `current` when it is
    /// none of them (chosen in the other units, or edited elsewhere).
    static func choices(isImperial: Bool, keeping current: Double?) -> [Double] {
        let offered = isImperial ? imperialChoicesLb.map { $0 * kilogramsPerPound } : metricChoices
        guard let current, current.isFinite, current > 0, !offered.contains(where: { abs($0 - current) < 0.01 }) else { return offered }
        return (offered + [current]).sorted()
    }

    /// The weight in whole kilograms or pounds. A stored weight that is not
    /// a sensible number (bytes from elsewhere) is shown within 0…500 kg
    /// rather than trapping the conversion to an integer.
    static func label(_ kg: Double, isImperial: Bool) -> String {
        let shown = kg.isFinite ? min(max(kg, 0), heaviestKg) : 0
        guard isImperial else { return String(localized: "\(Int(shown.rounded())) kg", bundle: LanguageManager.appBundle) }
        return String(localized: "\(Int((shown / kilogramsPerPound).rounded())) lb", bundle: LanguageManager.appBundle)
    }

    private static let heaviestKg = 500.0
}

/// A capsule chip, as the start screen's other chips are drawn.
struct EffortTagChip: View {
    let label: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Self.capsule(label, isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    static func capsule(_ text: String, isSelected: Bool) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(isSelected ? AppTheme.fitnessAccent : AppTheme.background.opacity(0.5))
            .foregroundStyle(isSelected ? .white : AppTheme.textSecondary)
            .clipShape(Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

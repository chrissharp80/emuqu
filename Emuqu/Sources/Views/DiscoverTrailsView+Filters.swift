@preconcurrency import CoreLocation
import MapKit
import SwiftUI

// The filter card — activity, radius, length, ascent, difficulty — of
// `DiscoverTrailsView`, and the ordered length and ascent ranges both tabs
// filter by, with their labels.

extension DiscoverTrailsView {
    var filtersCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            activityPicker
            searchRadiusFilter
            lengthRangeFilter
            elevationGainFilter
            difficultyFilter
        }
        .padding(14)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
    /// Elevation gain range. Filters saved routes only (ascent was
    /// computed at save time). The Overpass response carries no
    /// elevation, so discovered trails are filtered by length only and
    /// the caveat below says so on the Discover tab.
    var elevationGainFilter: some View {
        elevationGainStack
    }
    var elevationGainStack: some View {
        VStack(alignment: .leading, spacing: 4) {
            filterHeader(String(localized: "Ascent", bundle: LanguageManager.appBundle), value: ascentRangeLabel)
            HStack(spacing: 8) {
                Slider(value: $minAscentMeters, in: 0 ... 1_500, step: 50)
                    .tint(AppTheme.terracotta)
            }
            HStack(spacing: 8) {
                Slider(value: $maxAscentMeters, in: 100 ... Self.ascentSliderMaxMeters, step: 50)
                    .tint(AppTheme.terracotta)
            }
            ascentFilterCaveat
        }
    }
    func filterHeader(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.textSecondary)
            Spacer()
            Text(value)
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.textPrimary)
        }
    }
    @ViewBuilder
    var ascentFilterCaveat: some View {
        if tab == .findNew {
            Text(String(localized: "Note: ascent filter applies to saved routes only — OSM doesn't include elevation per-trail. Discover-tab results filter by length above.", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    /// Difficulty filter (discover only — saved routes don't carry
    /// a formal difficulty rating; their ascent + length are the
    /// proxy). Two-bucket inclusive selector.
    @ViewBuilder
    var difficultyFilter: some View {
        if tab == .findNew {
            difficultyStack
        }
    }
    var difficultyStack: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(localized: "Difficulty", bundle: LanguageManager.appBundle))
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.textSecondary)
            difficultyChips
            Text(String(localized: "Unrated trails (no sac_scale / mtb:scale tag) are included regardless of these filters — most OSM ways don't carry a difficulty rating.", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    var activitySegments: some View {
        Picker(String(localized: "Activity", bundle: LanguageManager.appBundle), selection: $filters.activity) {
            ForEach(TrailDiscoveryService.Activity.allCases) { a in
                Text(a.displayName).tag(a)
            }
        }
        .pickerStyle(.segmented)
    }
    var difficultyChips: some View {
        HStack(spacing: 6) {
            ForEach([TrailDiscoveryService.Difficulty.easy,
                     .moderate, .hard, .expert], id: \.self) { difficultyChip($0) }
        }
    }
    /// Activity picker — discover-only, like the radius: it picks what the
    /// OSM search looks for, and the saved-routes list is not filtered by it.
    @ViewBuilder
    var activityPicker: some View {
        if tab == .findNew {
            activityStack
        }
    }
    var activityStack: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(localized: "Activity", bundle: LanguageManager.appBundle))
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.textSecondary)
            activitySegments
        }
    }
    /// Search radius — discover-only (saved routes are already
    /// local). Hidden in the saved tab to keep the filter card
    /// focused on what actually filters the visible list.
    @ViewBuilder
    var searchRadiusFilter: some View {
        if tab == .findNew {
            searchRadiusStack
        }
    }
    var searchRadiusStack: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(String(localized: "Within", bundle: LanguageManager.appBundle))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.textSecondary)
                Spacer()
                Text(unitsAreImperial
                    ? Self.lengthText(radiusKm * 0.6214, .miles)
                    : Self.lengthText(radiusKm, .kilometers))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.textPrimary)
            }
            Slider(value: $radiusKm, in: 2 ... 50, step: 1)
                .tint(AppTheme.terracotta)
        }
    }
    /// Length range — applies to both tabs. Stepper-driven for
    /// precision (a slider is finicky for "8 to 12 km"). The max
    /// stepper's top (`lengthStepperMaxKm`, the default) means "no max".
    var lengthRangeFilter: some View {
        lengthRangeStack
    }
    var lengthRangeStack: some View {
        VStack(alignment: .leading, spacing: 4) {
            filterHeader(String(localized: "Length", bundle: LanguageManager.appBundle), value: lengthRangeLabel)
            lengthSteppers
        }
    }
    /// Show the length in the user's units. The stored value stays
    /// in km (the search filter is metric); only the displayed number/label
    /// converts. `%@` keeps the placeholder localizable.
    var lengthSteppers: some View {
        HStack(spacing: 8) {
            Stepper(value: $minLengthKm, in: 0 ... Self.lengthStepperMaxKm, step: 1) {
                Text(String(localized: "Min: \(stepperLengthLabel(minLengthKm))", bundle: LanguageManager.appBundle))
                    .font(.caption2)
            }
            Stepper(value: $maxLengthKm, in: 1 ... Self.lengthStepperMaxKm, step: 1) {
                Text(String(localized: "Max: \(maxStepperLengthLabel)", bundle: LanguageManager.appBundle))
                    .font(.caption2)
            }
        }
    }
    @ViewBuilder
    func difficultyChip(_ d: TrailDiscoveryService.Difficulty) -> some View {
        Button {
            cycleDifficulty(d)
        } label: {
            difficultyChipLabel(d)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(difficultyIsActive(d) ? .isSelected : [])
    }
    /// The chip is in the chosen difficulty range (no range = none selected).
    func difficultyIsActive(_ d: TrailDiscoveryService.Difficulty) -> Bool {
        let isInRange = (filters.minDifficulty.map { $0 <= d } ?? true)
            && (filters.maxDifficulty.map { d <= $0 } ?? true)
        return isInRange && filters.minDifficulty != nil
    }
    func difficultyChipLabel(_ d: TrailDiscoveryService.Difficulty) -> some View {
        let active = difficultyIsActive(d)
        let color = Self.difficultyColor(d)
        return Text(d.displayName)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(active ? color.opacity(0.25) : AppTheme.background.opacity(0.5))
            .foregroundStyle(active ? color : AppTheme.textSecondary)
            .clipShape(Capsule())
            .overlay(
                Capsule().strokeBorder(active ? color.opacity(0.6) : .clear, lineWidth: 1)
            )
            .frame(minHeight: 44)
            .contentShape(Rectangle())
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

    static func contains(_ bounds: (lo: Double, hi: Double?), _ value: Double) -> Bool {
        value >= bounds.lo && (bounds.hi.map { value <= $0 } ?? true)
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
}

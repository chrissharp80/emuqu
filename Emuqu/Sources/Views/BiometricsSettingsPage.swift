import HealthKit
import SwiftUI

// MARK: - Biometrics Settings Page
//
// Covers the biometric values the analysis engine depends on: VO2max, body
// weight, max HR, resting HR, and LTHR. Everything here accepts a manual
// override; the `effective*` properties on `UserSettings` fall back to
// age-adjusted / formula-based defaults when a field is left blank.
//
// Each numeric field is bounds-clamped so a typo like "2000 bpm" Max HR
// can't silently poison every downstream zone / TRIMP / HRR calculation.

struct BiometricsSettingsPage: View {
    @Environment(\.dependencies) var dependencies
    @Environment(SettingsManager.self) var settingsManager
    /// Two-way access to the settings for controls. An `@Environment` value has
    /// no projected `$` binding, so this stands in for `$settingsManager.settings`.
    var settingsBinding: Binding<UserSettings> {
        Binding(get: { settingsManager.settings }, set: { settingsManager.settings = $0 })
    }
    @Environment(LanguageManager.self) var languageManager
    @FocusState var isNumericFieldFocused: Bool

    /// "Fill from Apple Health" button state.
    @State var isFillingFromHealthKit = false
    @State var fillFeedback: String?
    /// The best 1-, 5- and 20-minute running power of the last 90 days,
    /// read from the archive when the page opens.
    @State var recentBestPower: BestPowerEfforts?

    var body: some View {
        ZStack {
            keyboardDismissOverlay
            biometricsForm
        }
        .navigationTitle(String(localized: "Biometrics", bundle: LanguageManager.appBundle))
        .onChange(of: isNumericFieldFocused) { _, focused in
            if !focused { dropValuesBelowMinimum() }
        }
        .onDisappear { dropValuesBelowMinimum() }
    }

    /// A transparent tap target above the form that dismisses the number pad.
    @ViewBuilder
    private var keyboardDismissOverlay: some View {
        if isNumericFieldFocused {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { isNumericFieldFocused = false }
                .zIndex(1)
        }
    }

    // MARK: - Bounds-clamping helpers
    //
    // TextFields backed by `UserSettings` values still need bounds-checking —
    // a typo like "2000 bpm" Max HR silently poisons every downstream zone /
    // TRIMP / HRR calculation. The clamp ONLY applies to the upper bound on
    // every keystroke, NOT the lower bound. Why: clamping the lower bound
    // mid-typing rewrites the user's input ("1" intended for "180" gets
    // clamped to 80, then "18" stays at 80, then "180" finally lands, and the
    // field looks broken in the meantime).
    //
    // The lower bound is applied once editing ends (`dropValuesBelowMinimum`,
    // when focus leaves the number fields or the page closes): a value below
    // its minimum is cleared, so the formula default applies, which is what
    // the user wants if they stopped partway through typing.

    static let maxHRRange = 80 ... 230
    static let restingHRRange = 30 ... 110
    static let lthrRange = 80 ... 220
    static let ftpRange = 50 ... 600
    /// Body weight in kg: the minimum applied when editing ends, and the
    /// ceiling `bodyWeightDisplayBinding` clamps each keystroke to.
    static let minimumBodyWeightKg = 30.0
    static let maximumBodyWeightKg = 250.0

    /// Clear every value below its field's minimum — a typo such as "4.5" for
    /// a VO2max of 45, or "5" W of FTP — instead of feeding it to the stress
    /// baseline, zones and calorie maths.
    func dropValuesBelowMinimum() {
        var s = settingsManager.settings
        s.maxHR = Self.atLeast(Self.maxHRRange.lowerBound, s.maxHR)
        s.userRestingHR = Self.atLeast(Self.restingHRRange.lowerBound, s.userRestingHR)
        s.lactateThresholdHR = Self.atLeast(Self.lthrRange.lowerBound, s.lactateThresholdHR)
        s.cyclingFTPWatts = Self.atLeast(Self.ftpRange.lowerBound, s.cyclingFTPWatts)
        s.runningFTPWatts = Self.atLeast(Self.ftpRange.lowerBound, s.runningFTPWatts)
        s.bodyWeightKg = s.bodyWeightKg.flatMap { $0 >= Self.minimumBodyWeightKg ? $0 : nil }
        guard s != settingsManager.settings else { return }
        settingsManager.settings = s
    }

    private static func atLeast(_ minimum: Int, _ value: Int?) -> Int? {
        value.flatMap { $0 >= minimum ? $0 : nil }
    }
    func clampedIntBinding(
        _ keyPath: WritableKeyPath<UserSettings, Int?>,
        range: ClosedRange<Int>
    ) -> Binding<Int?> {
        Binding(
            get: { settingsManager.settings[keyPath: keyPath] },
            set: { newValue in
                guard let v = newValue else {
                    settingsManager.settings[keyPath: keyPath] = nil
                    return
                }
                // Only clamp the UPPER bound on each keystroke. Lower
                // bound is informational — see comment above.
                settingsManager.settings[keyPath: keyPath] = min(v, range.upperBound)
            }
        )
    }

    func clampedDoubleBinding(
        _ keyPath: WritableKeyPath<UserSettings, Double?>,
        range: ClosedRange<Double>
    ) -> Binding<Double?> {
        Binding(
            get: { settingsManager.settings[keyPath: keyPath] },
            set: { newValue in
                guard let v = newValue else {
                    settingsManager.settings[keyPath: keyPath] = nil
                    return
                }
                settingsManager.settings[keyPath: keyPath] = min(v, range.upperBound)
            }
        )
    }

    /// Pulls body mass, biological sex, and date of birth from Apple
    /// Health and writes them into UserSettings ONLY where the user
    /// hasn't already set an explicit value. Idempotent: rerunning is
    /// safe and won't clobber overrides. Permission-denied reads come
    /// back as nil and don't fail the whole operation — partial fills
    /// are honest about what landed, and a field Apple Health did not answer
    /// (the read failed or timed out) is named as not read.
    ///
    /// Authorization is request-once-per-app; the existing app-level request
    /// covers these types, so this never re-prompts.
    func fillFromAppleHealth() async {
        isFillingFromHealthKit = true
        defer { isFillingFromHealthKit = false }
        let read = await dependencies.collection.healthKitManager.profile.fetchBiometricProfileRead()
        var settings = settingsManager.settings
        let filled = Self.fill(&settings, from: read.profile)
        if !filled.isEmpty { settingsManager.settings = settings }
        fillFeedback = Self.fillFeedback(filled: filled, unanswered: read.unanswered)
    }

    /// What the fill reports: the fields it filled (or that there was
    /// nothing new), then the fields Apple Health did not answer.
    static func fillFeedback(filled: [String], unanswered: Set<BiometricField>) -> String {
        let outcome = filled.isEmpty
            ? String(localized: "Nothing to fill — Apple Health had nothing new.", bundle: LanguageManager.appBundle)
            : String(localized: "Filled: \(filled.joined(separator: ", ")).", bundle: LanguageManager.appBundle)
        let unread = BiometricField.allCases.filter(unanswered.contains).map(fieldName)
        guard !unread.isEmpty else { return outcome }
        let notRead = String(localized: "Couldn't read \(unread.joined(separator: ", ")) from Apple Health just now.", bundle: LanguageManager.appBundle)
        return outcome + " " + notRead
    }

    private static func fieldName(_ field: BiometricField) -> String {
        switch field {
        case .weight: String(localized: "weight", bundle: LanguageManager.appBundle)
        case .sex: String(localized: "biological sex", bundle: LanguageManager.appBundle)
        case .dateOfBirth: String(localized: "birthday", bundle: LanguageManager.appBundle)
        }
    }

    /// Fills the empty profile fields from Apple Health and marks each one it
    /// fills as Health-sourced, so the iCloud backup leaves it out. Returns a
    /// label per filled field. A later manual edit clears the marker
    /// (`UserSettings` does that when the value changes).
    static func fill(_ settings: inout UserSettings, from profile: HealthKitManager.BiometricProfile) -> [String] {
        [
            fillBodyWeight(&settings, from: profile),
            fillBiologicalSex(&settings, from: profile),
            fillBirthday(&settings, from: profile)
        ].compactMap { $0 }
    }

    /// Only if the user hasn't entered one, and only a weight the field itself
    /// would keep (30–250 kg): one outside it would be cleared when the page
    /// closes, or stored past the ceiling, after being reported as filled.
    private static func fillBodyWeight(_ settings: inout UserSettings, from profile: HealthKitManager.BiometricProfile) -> String? {
        guard let kg = profile.bodyWeightKg, settings.bodyWeightKg == nil,
              (minimumBodyWeightKg ... maximumBodyWeightKg).contains(kg) else { return nil }
        settings.bodyWeightKg = kg
        settings.profileFieldsFromHealth.insert(.bodyWeight)
        let display = UnitsPreferenceStore.current.resolved == .imperial
            ? String(localized: "\(Int((kg * 2.20462).rounded())) lb", bundle: LanguageManager.appBundle)
            : String(localized: "\(Int(kg.rounded())) kg", bundle: LanguageManager.appBundle)
        return String(localized: "weight (\(display))", bundle: LanguageManager.appBundle)
    }

    private static func fillBiologicalSex(_ settings: inout UserSettings, from profile: HealthKitManager.BiometricProfile) -> String? {
        guard settings.biologicalSex == nil, let sex = profile.appBiologicalSex else { return nil }
        settings.biologicalSex = sex
        settings.profileFieldsFromHealth.insert(.biologicalSex)
        switch sex {
        case .female: return String(localized: "biological sex (female)", bundle: LanguageManager.appBundle)
        case .male: return String(localized: "biological sex (male)", bundle: LanguageManager.appBundle)
        case .other: return String(localized: "biological sex (other)", bundle: LanguageManager.appBundle)
        }
    }

    private static func fillBirthday(_ settings: inout UserSettings, from profile: HealthKitManager.BiometricProfile) -> String? {
        guard settings.birthday == nil, let dob = profile.dateOfBirth else { return nil }
        settings.birthday = dob
        settings.profileFieldsFromHealth.insert(.birthday)
        let formatter = DateFormatter()
        formatter.locale = LanguageManager.appLocale
        formatter.dateStyle = .medium
        return String(localized: "birthday (\(formatter.string(from: dob)))", bundle: LanguageManager.appBundle)
    }

    /// Current HR-zone mode. "Manual" when
    /// the user has overridden any of max-HR / resting-HR / LTHR;
    /// otherwise "Auto": max HR from age (Tanaka), resting HR from the
    /// measured baseline.
    var zonesModeLabel: String {
        let hasOverride = settingsManager.settings.maxHR != nil
            || settingsManager.settings.userRestingHR != nil
            || settingsManager.settings.lactateThresholdHR != nil
        return hasOverride
            ? String(localized: "Manual", bundle: LanguageManager.appBundle)
            : String(localized: "Auto", bundle: LanguageManager.appBundle)
    }

    var zonesModeFooter: String {
        let max = settingsManager.settings.effectiveMaxHR
        let rhr = settingsManager.settings.effectiveRestingHR
        let lthr = settingsManager.settings.effectiveLTHR
        return String(localized: "Effective: max \(max) bpm · resting \(rhr) bpm · LTHR \(lthr) bpm", bundle: LanguageManager.appBundle)
    }

    /// Body-weight binding that round-trips through pounds when the user's
    /// units preference resolves to imperial, and through kilograms
    /// otherwise. Storage stays kg-canonical so calorie math (which
    /// always uses kg) doesn't have to branch — only the input field
    /// shape varies. Upper-bound clamp is generous (250 kg / 550 lb) so
    /// "still typing" intermediate values don't get clobbered.
    func bodyWeightDisplayBinding(isImperial: Bool) -> Binding<Double?> {
        Binding(
            get: {
                guard let kg = settingsManager.settings.bodyWeightKg else { return nil }
                return isImperial ? kg * 2.20462 : kg
            },
            set: { newValue in
                guard let v = newValue else {
                    settingsManager.settings.bodyWeightKg = nil
                    return
                }
                let kg = isImperial ? v / 2.20462 : v
                // Same upper-bound-only-on-keystroke philosophy as the
                // Int helpers: clamp the upper sanity ceiling so a typo
                // can't poison calorie math, but never the lower bound
                // (which would rewrite the user's input mid-typing).
                settingsManager.settings.bodyWeightKg = min(kg, Self.maximumBodyWeightKg)
            }
        )
    }
}

// The form: each section is its own computed property on this struct (one
// file per section, `BiometricsSettingsPage+<Section>.swift`), so the form
// and its focus state behave exactly as they would written inline.
extension BiometricsSettingsPage {
    var biometricsForm: some View {
        Form {
            appleHealthFillSection
            vo2maxSection
            bodyWeightSection
            homeAddressSection
            hrZonesModeSection
            maxHRSection
            restingHRSection
            lthrSection
            functionalThresholdPowerSection
        }
        .scrollDismissesKeyboard(.immediately)
        .zenFormBackground()
        .toolbar { dismissKeyboardToolbar }
    }

    var dismissKeyboardToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button(String(localized: "Done", bundle: LanguageManager.appBundle)) {
                isNumericFieldFocused = false
            }
        }
    }
}

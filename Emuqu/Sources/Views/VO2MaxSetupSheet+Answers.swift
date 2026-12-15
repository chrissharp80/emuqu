import SwiftUI

extension VO2MaxSetupSheet {
    @ViewBuilder
    var frequencyOptions: some View {
        Text(String(localized: "Not answered", bundle: LanguageManager.appBundle)).tag(-1)
        Text(String(localized: "Less than weekly", bundle: LanguageManager.appBundle)).tag(0)
        Text(String(localized: "Once a week", bundle: LanguageManager.appBundle)).tag(1)
        Text(String(localized: "2–3 times a week", bundle: LanguageManager.appBundle)).tag(2)
        Text(String(localized: "Almost every day", bundle: LanguageManager.appBundle)).tag(3)
    }

    @ViewBuilder
    var intensityOptions: some View {
        Text(String(localized: "Not answered", bundle: LanguageManager.appBundle)).tag(-1)
        Text(String(localized: "No sweat or heavy breathing", bundle: LanguageManager.appBundle)).tag(0)
        Text(String(localized: "Sweat and heavy breathing", bundle: LanguageManager.appBundle)).tag(5)
        Text(String(localized: "Near exhaustion", bundle: LanguageManager.appBundle)).tag(10)
    }

    @ViewBuilder
    var durationOptions: some View {
        Text(String(localized: "Not answered", bundle: LanguageManager.appBundle)).tag(0.0)
        Text(String(localized: "Under 30 minutes", bundle: LanguageManager.appBundle)).tag(1.0)
        Text(String(localized: "30 minutes or more", bundle: LanguageManager.appBundle)).tag(1.5)
    }

    /// Bindings that read nothing past the end, so a row being deleted
    /// never indexes a removed period.
    func startBinding(_ index: Int) -> Binding<Date> {
        Binding(get: { period(index)?.start ?? Date() }, set: { new in update(index) { $0.withStart(new) } })
    }

    func ongoingBinding(_ index: Int) -> Binding<Bool> {
        Binding(get: { period(index)?.stop == nil }, set: { new in update(index) { $0.ongoing(new, today: Date()) } })
    }

    func stopBinding(_ index: Int, current: Date) -> Binding<Date> {
        Binding(get: { period(index)?.stop ?? current }, set: { new in update(index) { $0.withStop(new) } })
    }

    func period(_ index: Int) -> VO2MedicationPeriod? {
        periods.indices.contains(index) ? periods[index] : nil
    }

    func update(_ index: Int, _ change: (VO2MedicationPeriod) -> VO2MedicationPeriod) {
        guard let current = period(index) else { return }
        periods[index] = change(current)
    }

    /// The answers already saved.
    func load() {
        let estimate = settingsManager.settings.vo2MaxEstimate
        periods = estimate.medications
        waist = estimate.setup.waistCm.map(VO2SetupAnswers.waistText) ?? ""
        frequency = estimate.setup.exerciseFrequency ?? -1
        intensity = estimate.setup.exerciseIntensity ?? -1
        duration = estimate.setup.exerciseDuration ?? 0
    }

    func save() {
        var estimate = settingsManager.settings.vo2MaxEstimate
        estimate.medicationAnswered = true
        estimate.medications = periods
        estimate.setup = estimate.setup.updated(
            waist: VO2SetupAnswers.waist(from: waist), frequency: frequency >= 0 ? frequency : nil,
            intensity: intensity >= 0 ? intensity : nil, duration: duration > 0 ? duration : nil, now: Date()
        )
        settingsManager.settings.vo2MaxEstimate = estimate
        dismiss()
    }
}

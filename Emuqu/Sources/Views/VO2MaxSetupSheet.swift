import SwiftUI

/// Section 2 and 7.2: the medication question (required), and the waist and
/// activity questions (optional) that sharpen the starting estimate.
struct VO2MaxSetupSheet: View {
    @Environment(\.dependencies) var dependencies
    @Environment(\.dismiss) var dismiss
    @State var periods: [VO2MedicationPeriod] = []
    @State var waist = ""
    @State var frequency = -1
    @State var intensity = -1
    @State var duration = 0.0

    var settingsManager: SettingsManager { dependencies.app.settingsManager }

    var body: some View {
        NavigationStack {
            // Each section erased, so the body stays under the 8 KB a view
            // may take on the Debug stack (ViewSizeTests).
            Form {
                AnyView(medicationSection)
                AnyView(bodySection)
                AnyView(activitySection)
            }
            .navigationTitle(String(localized: "VO2max setup", bundle: LanguageManager.appBundle))
            .toolbar { toolbar }
            .onAppear(perform: load)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Cancel", bundle: LanguageManager.appBundle)) { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button(String(localized: "Save", bundle: LanguageManager.appBundle)) { save() }
        }
    }

    private var medicationSection: some View {
        Section {
            ForEach(periods.indices, id: \.self) { index in medicationPeriod(index) }
                .onDelete { periods.remove(atOffsets: $0) }
            Button(String(localized: "Add a period on such a medication", bundle: LanguageManager.appBundle)) {
                periods.append(VO2MedicationPeriod.starting(on: Date()))
            }
        } header: {
            Text(String(localized: "Medication that limits heart rate, such as a beta blocker", bundle: LanguageManager.appBundle))
        } footer: {
            Text(String(localized: "Add each period you took one, past or current. Workouts while you take it, and for two weeks after you stop, are not used. Leave it empty if you never have.", bundle: LanguageManager.appBundle))
        }
    }

    @ViewBuilder
    private func medicationPeriod(_ index: Int) -> some View {
        DatePicker(String(localized: "Started", bundle: LanguageManager.appBundle), selection: startBinding(index), displayedComponents: .date)
        Toggle(String(localized: "Still taking it", bundle: LanguageManager.appBundle), isOn: ongoingBinding(index))
        if let stop = periods[index].stop {
            DatePicker(String(localized: "Stopped", bundle: LanguageManager.appBundle), selection: stopBinding(index, current: stop), in: periods[index].start..., displayedComponents: .date)
        }
    }

    private var bodySection: some View {
        Section {
            TextField(String(localized: "Waist (cm)", bundle: LanguageManager.appBundle), text: $waist)
                .keyboardType(.decimalPad)
        } footer: {
            Text(String(localized: "Optional. With the activity answers below, it makes the starting estimate closer. Birthday, sex and weight come from Biometrics settings.", bundle: LanguageManager.appBundle))
        }
    }

    private var activitySection: some View {
        Section {
            Picker(String(localized: "How often do you exercise?", bundle: LanguageManager.appBundle), selection: $frequency) { frequencyOptions }
            Picker(String(localized: "How hard?", bundle: LanguageManager.appBundle), selection: $intensity) { intensityOptions }
            Picker(String(localized: "How long?", bundle: LanguageManager.appBundle), selection: $duration) { durationOptions }
        }
    }
}

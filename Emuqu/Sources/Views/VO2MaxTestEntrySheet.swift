import SwiftUI

/// Section 9.5: a lab VO2max or a bike ramp test, entered with its date.
struct VO2MaxTestEntrySheet: View {
    @Environment(\.dependencies) var dependencies
    @Environment(\.dismiss) var dismiss
    @State var kind = VO2TestKind.labTreadmill
    @State var value = ""
    @State var date = Date()

    var settingsManager: SettingsManager { dependencies.app.settingsManager }

    var body: some View {
        NavigationStack {
            Form { formSection }
            .navigationTitle(String(localized: "Add a test", bundle: LanguageManager.appBundle))
            .toolbar { toolbar }
        }
    }

    private var formSection: some View {
        Section { fields } footer: { Text(verbatim: kind.explanation + "\n\n" + VO2MaxCopy.validRange(kind)) }
    }

    @ViewBuilder
    private var fields: some View {
        Picker(String(localized: "Test", bundle: LanguageManager.appBundle), selection: $kind) {
            ForEach(VO2TestKind.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        TextField(kind.valueLabel, text: $value).keyboardType(.decimalPad)
        DatePicker(String(localized: "Date", bundle: LanguageManager.appBundle), selection: $date, in: ...Date(), displayedComponents: .date)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Cancel", bundle: LanguageManager.appBundle)) { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button(String(localized: "Save", bundle: LanguageManager.appBundle)) { save() }
                .disabled(anchor == nil)
        }
    }

    /// The typed value as a test, or nil outside its range (section 9.5).
    private var anchor: VO2Anchor? {
        kind.anchor(from: value, on: date)
    }

    private func save() {
        guard let anchor else { return }
        settingsManager.settings.vo2MaxEstimate.anchors.append(anchor)
        dismiss()
    }

}

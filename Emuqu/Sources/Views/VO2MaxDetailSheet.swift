import SwiftUI

/// Section 13, detail view: the maximum heart rate in use and where it came
/// from, the hill factor, the tests applied, and the way to add one.
struct VO2MaxDetailSheet: View {
    @Environment(\.dependencies) var dependencies
    @Environment(\.dismiss) var dismiss
    @State var isAddingTest = false
    @State var isEditingSetup = false

    var coordinator: VO2MaxCoordinator { dependencies.analysis.vo2MaxCoordinator }
    var settingsManager: SettingsManager { dependencies.app.settingsManager }

    var body: some View {
        NavigationStack {
            // Each section erased, so the body stays under the 8 KB a view
            // may take on the Debug stack (ViewSizeTests).
            List {
                AnyView(summarySection)
                AnyView(testsSection)
                AnyView(setupSection)
            }
            .navigationTitle(Text(verbatim: "VO2max"))
            .toolbar { doneToolbar }
            .sheet(isPresented: $isAddingTest) { VO2MaxTestEntrySheet() }
            .sheet(isPresented: $isEditingSetup) { VO2MaxSetupSheet() }
        }
    }

    private var doneToolbar: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button(String(localized: "Done", bundle: LanguageManager.appBundle)) { dismiss() }
        }
    }

    private var readout: VO2Readout? {
        if case let .ready(readout) = coordinator.status { return readout }
        return nil
    }

    @ViewBuilder
    private var summarySection: some View {
        Section {
            if let readout { summaryRows(readout) }
        } footer: {
            Text(VO2MaxCopy.notMedical)
        }
    }

    @ViewBuilder
    private func summaryRows(_ readout: VO2Readout) -> some View {
        if let maximum = readout.maxHeartRate { Text(VO2MaxCopy.maxHeartRate(maximum, source: readout.maxHeartRateSource)) }
        Text(VO2MaxCopy.hillFactor(readout.hillFactor))
        if readout.methodsDisagree { Text(VO2MaxCopy.methodsDisagree).foregroundStyle(AppTheme.wongAttentionText) }
    }

    private var testsSection: some View {
        Section(String(localized: "Lab and ramp tests", bundle: LanguageManager.appBundle)) {
            ForEach(settingsManager.settings.vo2MaxEstimate.anchors, id: \.id) { anchor in testRow(anchor) }
            .onDelete(perform: deleteTests)
            Button(String(localized: "Add a test", bundle: LanguageManager.appBundle)) { isAddingTest = true }
        }
    }

    /// A test the estimate did not apply says so (section 9.5).
    private func testRow(_ anchor: VO2Anchor) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(VO2TestKind.describe(anchor))
            if let readout, !readout.appliedAnchorIDs.contains(anchor.id) {
                Text(VO2MaxCopy.testNotUsed).font(.caption).foregroundStyle(AppTheme.wongAttentionText)
            }
        }
    }

    private var setupSection: some View {
        Section {
            Button(String(localized: "Medication and body questions", bundle: LanguageManager.appBundle)) { isEditingSetup = true }
        }
    }

    private func deleteTests(_ offsets: IndexSet) {
        settingsManager.settings.vo2MaxEstimate.anchors.remove(atOffsets: offsets)
    }
}

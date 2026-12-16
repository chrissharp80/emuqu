import SwiftUI

/// Section 13, detail view: the estimate's weekly history with its range,
/// how it got to today's number (its start, the workouts used and not used,
/// the maximum heart rate in use and the hill factor), every workout it read
/// with its effect, the tests applied, and the way to add one.
struct VO2MaxDetailSheet: View {
    @Environment(\.dependencies) var dependencies
    @Environment(\.dismiss) var dismiss
    @Environment(RRCollector.self) var collector
    @State var isAddingTest = false
    @State var isEditingSetup = false
    /// A listed workout's summary, open over the sheet; on the heap, as a
    /// session is large (`ViewSizeTests`).
    @HeapState var openedWorkout: HRVSession?

    var coordinator: VO2MaxCoordinator { dependencies.analysis.vo2MaxCoordinator }
    var settingsManager: SettingsManager { dependencies.app.settingsManager }

    var body: some View {
        NavigationStack {
            // Each section erased, so the body stays under the 8 KB a view
            // may take on the Debug stack (ViewSizeTests).
            List {
                AnyView(summarySection)
                AnyView(historySection)
                AnyView(originSection)
                AnyView(workoutsSection)
                AnyView(testsSection)
                AnyView(setupSection)
            }
            .navigationTitle(Text(verbatim: "VO2max"))
            .toolbar { doneToolbar }
            .sheet(isPresented: $isAddingTest) { VO2MaxTestEntrySheet() }
            .sheet(isPresented: $isEditingSetup) { VO2MaxSetupSheet() }
            .sheet(item: $openedWorkout, content: workoutSummary)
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
        VO2MaxValueView(display: readout.display)
        if readout.methodsDisagree { Text(VO2MaxCopy.methodsDisagree).foregroundStyle(AppTheme.wongAttentionText) }
    }

    @ViewBuilder
    private var historySection: some View {
        if let readout, !readout.explanation.history.isEmpty {
            Section(VO2MaxCopy.historyTitle) { VO2MaxHistoryChart(explanation: readout.explanation) }
        }
    }

    @ViewBuilder
    private var originSection: some View {
        if let readout { VO2MaxOriginSection(readout: readout) }
    }

    @ViewBuilder
    private var workoutsSection: some View {
        if let readout { VO2MaxWorkoutList(workouts: readout.explanation.workouts, open: openWorkout) }
    }

    private func workoutSummary(_ session: HRVSession) -> some View {
        NavigationStack { FitnessPostSummaryView(session: session) { openedWorkout = nil } }
    }

    /// Reads the whole session off the main thread, then opens its summary.
    private func openWorkout(_ id: UUID) {
        Task { openedWorkout = await collector.retrieveFullSessionAsync(id) }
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

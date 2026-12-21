import SwiftUI
import UniformTypeIdentifiers

/// View for importing RR data from external files. The work, and the state
/// it changes, live in `ImportViewModel`; the view shows it, and leaving the
/// screen cancels what has not started writing.
struct ImportDataView: View {
    @Environment(\.dismiss) var dismiss
    @State var viewModel: ImportViewModel
    @State var showingFilePicker = false

    /// `services` feed the import's view model, built once for the view's lifetime.
    init(services: ImportServices) {
        _viewModel = State(wrappedValue: ImportViewModel(services: services))
    }

    var body: some View {
        importScreen
            .navigationBarBackButtonHidden(viewModel.isWriting)
            .interactiveDismissDisabled(viewModel.isWriting)
            .onDisappear { viewModel.cancelUnlessWriting() }
            .onChange(of: viewModel.dismissRequested) { _, requested in
                if requested { dismiss() }
            }
    }

    /// The screen's content; `body` adds the rules for leaving it.
    private var importScreen: some View {
        NavigationStack {
            ScrollView {
                importStack
                    .padding()
            }
            .background(AppTheme.background.ignoresSafeArea())
            .navigationTitle(String(localized: "Import Data", bundle: LanguageManager.appBundle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { cancelToolbarItem }
            .fileImporter(
                isPresented: $showingFilePicker,
                allowedContentTypes: [.commaSeparatedText, .json, .plainText],
                allowsMultipleSelection: false
            ) { result in
                viewModel.handleFileSelection(result)
            }
            .fullScreenCover(isPresented: $viewModel.showingResults) { importedResultsCover }
        }
    }

    private var importStack: some View {
        VStack(spacing: 24) {
            headerSection
            formatInfoSection
            importButtonSection
            importPreviews
            importStatus
            importError
        }
    }

    /// One preview per supported source format — at most one is ever populated.
    @ViewBuilder
    private var importPreviews: some View {
        if let result = viewModel.importResult {
            importPreviewSection(result)
        }
        if let eliteResult = viewModel.eliteHRVResult {
            eliteHRVPreviewSection(eliteResult)
        }
        if let flowResult = viewModel.flowHRVResult {
            flowHRVPreviewSection(flowResult)
        }
    }

    @ViewBuilder
    private var importStatus: some View {
        if viewModel.isImporting || viewModel.isAnalyzing || viewModel.isSavingBatch || !viewModel.importStatusMessage.isEmpty {
            importStatusSection
        }
    }

    @ViewBuilder
    private var importError: some View {
        if let error = viewModel.errorMessage {
            errorSection(error)
        }
    }

    /// Disabled while a save runs: the screen cannot be left during a write.
    @ToolbarContentBuilder
    private var cancelToolbarItem: some ToolbarContent {
            ToolbarItem(placement: .cancellationAction) {
                Button(String(localized: "Cancel", bundle: LanguageManager.appBundle)) { dismiss() }
                    .disabled(viewModel.isWriting)
            }
    }

    @ViewBuilder
    private var importedResultsCover: some View {
        if let session = viewModel.importedSession, let analysisResult = session.analysisResult {
            importedResultsStack(session: session, result: analysisResult)
        }
    }

    private func importedResultsStack(session: HRVSession, result: HRVAnalysisResult) -> some View {
        NavigationStack {
            importedResults(session: session, result: result)
                .navigationTitle(String(localized: "Imported Reading", bundle: LanguageManager.appBundle))
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func importedResults(session: HRVSession, result: HRVAnalysisResult) -> some View {
        MorningResultsView(
            session: session,
            result: result,
            recentSessions: viewModel.cachedRecentSessions,
            onDiscard: { viewModel.discardImport() },
            discardMessage: String(localized: "This drops the imported reading without saving it. The file you imported is not changed.", bundle: LanguageManager.appBundle),
            onUpdateTags: { viewModel.applyReportTags($0, notes: $1, sessionId: session.id) },
            onUpdateSleep: { viewModel.importedSleep = $0 },
            onKeep: { viewModel.keepImport() }
        )
    }
}

/// Whether the imported reading's save is running.
enum ImportSaveState: Equatable {
    case idle
    case saving

    /// Done and Discard act only while no save is running.
    var acceptsAction: Bool { self == .idle }
}

// MARK: - Import Info Row

struct ImportInfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundColor(AppTheme.textSecondary)
            Spacer()
            Text(value)
                .font(.subheadline.bold())
                .foregroundColor(AppTheme.textPrimary)
        }
    }
}

#Preview {
    let collector = RRCollector(dependencies: AppDependencies())
    ImportDataView(services: ImportServices(collector: collector))
        .environment(collector)
}

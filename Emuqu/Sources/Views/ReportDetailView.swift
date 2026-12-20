import SwiftUI

/// One report's page on the Reports screen: preview the PDF, email it, or
/// copy its text. The Recovery report also offers its Report Sections
/// presets.
///
/// The PDF is made on the first action and reused by the next ones until the
/// sections change or one of the report's sessions is written again
/// (`ReportRow.contentStamp`). It is written to the export folder
/// (`ExportFile.reportURL`) and stays there after a sheet closes; the launch
/// sweep removes it (`ExportFile.removeLeftovers`).
///
/// Email always shows. With Apple Mail able to send, it opens the composer
/// with the PDF attached. Otherwise it opens the user's mail app on a
/// `mailto:` link with the To, Cc, subject and the report's summary, and the
/// share sheet with the PDF, since iOS attaches files only through Apple Mail.
struct ReportDetailView: View {
    @Environment(\.dependencies) private var dependencies
    @Environment(RRCollector.self) private var collector
    @Environment(\.openURL) private var openURL
    /// Kept on the heap: the row holds whole sessions (`ViewSizeTests`).
    let row: HeapValue<ReportRow>
    @State private var recoveryOptions = RecoveryReportOptions.fullReport
    /// The PDF made for this page, with the options it was made with.
    @State private var made: MadeReport?
    /// The action whose PDF is being made; the buttons wait meanwhile.
    @State private var working: ReportAction?
    /// The page's one sheet: two `.sheet` modifiers stacked on one view can
    /// drop one on present.
    @State private var sheet: ReportPageSheet?
    @State private var errorMessage: String?
    /// The last action was Copy as text and it copied.
    @State private var copied = false

    private var report: ReportRow { row.value }

    var body: some View {
        List {
            headerSection
            sectionsSection
            actionsSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle(report.kind.label)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $sheet) { pageSheet($0) }
        .alert(String(localized: "Couldn't generate report", bundle: LanguageManager.appBundle), isPresented: errorShown) {
            Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    /// Any dismissal clears the error, not only the OK button.
    private var errorShown: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private var headerSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: report.kind.iconName)
                    .font(.title3)
                    .foregroundStyle(report.iconTint)
                    .frame(width: 30)
                headerCaption
            }
        }
    }

    private var headerCaption: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(report.title)
                .font(.subheadline.weight(.semibold))
            Text(report.subtitle)
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    /// The Report Sections presets, for the Recovery report only.
    @ViewBuilder
    private var sectionsSection: some View {
        if report.kind == .recovery {
            Section { sectionsButton }
        }
    }

    private var sectionsButton: some View {
        Button {
            sheet = .sections
        } label: {
            Label(String(localized: "Report Sections", bundle: LanguageManager.appBundle), systemImage: "list.bullet.rectangle")
        }
        .disabled(working != nil)
    }

    private var sectionPicker: some View {
        ReportSectionPicker(
            onGenerate: { style, sections in
                recoveryOptions = RecoveryReportOptions(style: style, sections: sections)
                perform(.preview)
            },
            optionalSections: report.overnightSession.map(ReportSectionPicker.optionalSections(for:)) ?? []
        )
        .presentationDetents([.medium, .large])
    }

    private var actionsSection: some View {
        Section {
            actionButton(.preview, title: String(localized: "Preview", bundle: LanguageManager.appBundle), icon: "doc.richtext")
            actionButton(.email, title: String(localized: "Email Report", bundle: LanguageManager.appBundle), icon: "envelope")
            actionButton(.copyText, title: copyTitle, icon: copied ? "checkmark" : "doc.on.doc")
        } footer: {
            mailAppNote
        }
    }

    private var copyTitle: String {
        copied
            ? String(localized: "Copied", bundle: LanguageManager.appBundle)
            : String(localized: "Copy as text", bundle: LanguageManager.appBundle)
    }

    /// Shown when Apple Mail cannot send, which is when Email opens the
    /// user's own mail app.
    @ViewBuilder
    private var mailAppNote: some View {
        if MailRoute.current != .composer {
            Text(String(localized: "iOS only attaches files through Apple Mail, so your mail app opens with the summary and the PDF opens in the share sheet.", bundle: LanguageManager.appBundle))
        }
    }

    private func actionButton(_ action: ReportAction, title: String, icon: String) -> some View {
        Button {
            perform(action)
        } label: {
            actionLabel(action, title: title, icon: icon)
        }
        .disabled(working != nil)
    }

    /// The action's label, with a spinner while its PDF is being made.
    private func actionLabel(_ action: ReportAction, title: String, icon: String) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            ProgressView().opacity(working == action ? 1 : 0)
        }
    }

    @ViewBuilder
    private func pageSheet(_ shown: ReportPageSheet) -> some View {
        switch shown {
        case .preview(let file): PDFPreviewView(url: file.url)
        case .mail(let draft): mailSheet(draft)
        case .sections: sectionPicker
        }
    }

    private func mailSheet(_ draft: MailDraft) -> some View {
        MailComposerView(draft: draft) { finish in
            if case .failed(let message) = finish { errorMessage = message }
        }
    }

    // MARK: - Actions

    private func perform(_ action: ReportAction) {
        guard working == nil else { return }
        working = action
        copied = false
        Task { await run(action) }
    }

    private func run(_ action: ReportAction) async {
        defer { working = nil }
        guard let url = await reportFile() else { return }
        switch action {
        case .preview: sheet = .preview(IdentifiableURL(url: url))
        case .email: email(url)
        case .copyText: copyText(url)
        }
    }

    /// The PDF made earlier with the same options, when it is still on disk;
    /// else a fresh render. Nil, with the reason shown, when it fails.
    private func reportFile() async -> URL? {
        if let made, made.matches(recoveryOptions, stamp: report.contentStamp), FileManager.default.fileExists(atPath: made.url.path) {
            return made.url
        }
        do {
            let job = try makeJob()
            let (archive, metrics) = (dependencies.storage.sessionArchive, dependencies.analysis.trainingMetricsCache)
            try await Task.detached(priority: .userInitiated) { try await ReportBuilder.render(job, archive: archive, metrics: metrics) }.value
            made = MadeReport(url: job.pdfURL, options: job.recoveryOptions, stamp: report.contentStamp)
            return job.pdfURL
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Everything the render needs, read here on the main actor.
    private func makeJob() throws -> ReportJob {
        let settings = dependencies.app.settingsManager.settings
        return ReportJob(
            kind: report.kind, workouts: report.workouts, overnightId: report.overnightId, overnight: report.overnightSession,
            baselineStats: baselineStats(settings: settings), settings: settings, units: UnitsPreferenceStore.current.resolved,
            recoveryOptions: recoveryOptions, pdfURL: try ExportFile.reportURL(named: Self.fileName(for: report))
        )
    }

    /// The baseline as it stood for the reported night: the nights before it
    /// (`recoveryBaselineStats(excludingNightOf:)`), not every stored night,
    /// later ones included. With no night, the current baseline.
    private func baselineStats(settings: UserSettings) -> BaselineTracker.RecoveryBaselineStats? {
        let tracker = collector.baselineTracker
        guard let night = report.overnightSession else { return tracker.recoveryBaselineStats }
        return tracker.recoveryBaselineStats(excludingNightOf: night, sleepSchedule: settings.sleepSchedule)
    }

    /// `Emuqu-<kind>-<day>-<first 8 of the id>.pdf`: the name the attachment
    /// shows. The date is a machine format (POSIX locale, Gregorian calendar).
    nonisolated static func fileName(for row: ReportRow) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return "Emuqu-\(row.kind.rawValue)-\(formatter.string(from: row.date))-\(row.sessionID.uuidString.prefix(8)).pdf"
    }

    /// Apple's composer when Mail can send; otherwise the user's mail app on
    /// a `mailto:` link and the share sheet with the PDF.
    private func email(_ url: URL) {
        let settings = dependencies.app.settingsManager.settings
        let addresses = ReportEmail.addresses(for: report.kind, settings: settings)
        let subject = ReportEmail.subject(for: report.kind, date: report.date, sport: report.sportNames)
        // The first page's words; an email with an empty body when it has none.
        let summary = ReportText.summary(ofPDFAt: url) ?? ""
        guard MailRoute.current == .composer else {
            return openMailApp(ReportEmail.mailtoURL(addresses: addresses, subject: subject, body: summary), sharing: url)
        }
        do throws(MailDraftError) {
            sheet = try .mail(MailDraft.make(
                route: .composer, subject: subject, body: summary,
                recipients: addresses.to, ccRecipients: addresses.cc, attachmentURL: url
            ))
        } catch {
            errorMessage = error.message
        }
    }

    /// The share sheet with the PDF first; once it closes, the mail app on
    /// `mailto`, one after the other, so the app never leaves for the mail
    /// app with the sheet still up. Without a view controller to present
    /// from, the mail app opens at once. When no mail app opens, the alert
    /// says so after the sheet has gone.
    private func openMailApp(_ mailto: URL?, sharing url: URL) {
        guard let presenter = topmostPresenter() else { return openMailto(mailto) }
        presentShareSheet(activityItem: url, from: presenter) { openMailto(mailto) }
    }

    private func openMailto(_ mailto: URL?) {
        guard let mailto else { return mailAppDidNotOpen() }
        openURL(mailto) { opened in
            if !opened { mailAppDidNotOpen() }
        }
    }

    private func mailAppDidNotOpen() {
        errorMessage = String(localized: "No mail app opened. Open Preview to share the PDF.", bundle: LanguageManager.appBundle)
    }

    /// The PDF's text on the clipboard, for the user's other devices too
    /// (`PasteboardWriter.copyReportText`).
    private func copyText(_ url: URL) {
        guard let text = ReportText.fullText(ofPDFAt: url) else {
            errorMessage = String(localized: "This report has no text to copy.", bundle: LanguageManager.appBundle)
            return
        }
        PasteboardWriter.copyReportText(text, preserveForPaste: dependencies.app.settingsManager.settings.preserveClipboardForPaste)
        copied = true
    }
}

/// What a report page's one sheet shows.
enum ReportPageSheet: Identifiable {
    case preview(IdentifiableURL)
    case mail(MailDraft)
    case sections

    var id: String {
        switch self {
        case .preview(let file): "preview-\(file.id)"
        case .mail(let draft): "mail-\(draft.id)"
        case .sections: "sections"
        }
    }
}

/// What a report page's button asks for.
enum ReportAction {
    case preview, email, copyText
}

/// A PDF a report page made, the options it was made with, and the row's
/// `contentStamp` at the time.
struct MadeReport {
    let url: URL
    let options: RecoveryReportOptions
    let stamp: String

    /// Whether this PDF is still the report for `options` over sessions
    /// stamped `stamp`: a section change or a write to one of the sessions
    /// means a new render.
    func matches(_ options: RecoveryReportOptions, stamp: String) -> Bool {
        self.options == options && self.stamp == stamp
    }
}

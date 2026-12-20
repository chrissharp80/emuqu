import SwiftUI

/// Sheet that lets the user choose which sections the recovery report holds,
/// from its page on the Reports screen (`ReportDetailView`). Offers quick
/// presets (Summary, Full, Sleep) and individual toggle switches; Generate
/// opens the report made with them.
struct ReportSectionPicker: View {
    let onGenerate: (PDFReportGenerator.ReportStyle, PDFReportGenerator.ReportSections) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var sections: PDFReportGenerator.ReportSections
    @State private var style: PDFReportGenerator.ReportStyle = .comprehensive

    /// The section every report carries.
    nonisolated static let requiredSections: PDFReportGenerator.ReportSections = .hrvSummary

    /// The sections that can be chosen for this session: the required one
    /// plus the optional ones that have data. Sections without data are
    /// shown disabled so the user understands why they're absent from the
    /// report.
    let availableSections: PDFReportGenerator.ReportSections

    /// Starts as the Full Report preset: every section that has data. A
    /// section without data starts off, so its greyed-out toggle does not
    /// read as on and the Full Report checkmark matches.
    init(
        onGenerate: @escaping (PDFReportGenerator.ReportStyle, PDFReportGenerator.ReportSections) -> Void,
        optionalSections: PDFReportGenerator.ReportSections
    ) {
        self.onGenerate = onGenerate
        let available = Self.requiredSections.union(optionalSections)
        self.availableSections = available
        _sections = State(initialValue: Self.selection(for: .all, available: available))
    }

    /// The sections a preset selects: those of the preset that can be chosen.
    nonisolated static func selection(
        for preset: PDFReportGenerator.ReportSections, available: PDFReportGenerator.ReportSections
    ) -> PDFReportGenerator.ReportSections {
        preset.intersection(available)
    }

    /// The optional sections a stored night has data for, read from what the
    /// night keeps: its sleep, vitals and training snapshots and its score
    /// breakdown. The beat-derived sections (overnight summary, charts, deep
    /// dive) need the night's analysis, which is computed from its beats; the
    /// list's lightweight copy carries the analysis but not the beats. The
    /// overnight summary is for an overnight recording only.
    nonisolated static func optionalSections(for night: HRVSession) -> PDFReportGenerator.ReportSections {
        let analyzed = night.analysisResult != nil
        var sections: PDFReportGenerator.ReportSections = analyzed ? [.charts, .deepDive] : []
        if analyzed, night.sessionType == .overnight { sections.insert(.overnightStats) }
        if (night.sleepSnapshot?.nightSleepMinutes ?? 0) > 0 { sections.insert(.sleep) }
        if night.analysisResult?.trainingContext != nil || night.trainingSnapshot != nil { sections.insert(.trainingLoad) }
        if night.vitalsSnapshot != nil { sections.insert(.vitals) }
        if (night.scoreBreakdown?.compositeScore ?? 0) > 0 { sections.insert(.scoreBreakdown) }
        return sections
    }

    var body: some View {
        NavigationStack {
            List {
                // MARK: - Presets

                presetsSection

                // MARK: - Custom Sections

                sectionsSection

                // MARK: - Depth

                detailLevelSection
            }
            .navigationTitle(String(localized: "Report Sections", bundle: LanguageManager.appBundle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { pickerToolbar }
        }
    }

    @ToolbarContentBuilder
    private var pickerToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Cancel", bundle: LanguageManager.appBundle)) { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            generateButton
        }
    }

    private var generateButton: some View {
        Button(String(localized: "Generate", bundle: LanguageManager.appBundle)) {
            dismiss()
            onGenerate(style, sections)
        }
        .fontWeight(.semibold)
    }

    private var presetsSection: some View {
        Section {
            presetRow(String(localized: "Summary", bundle: LanguageManager.appBundle), icon: "doc.text", preset: .summaryPreset, presetStyle: .summary)
            presetRow(String(localized: "Full Report", bundle: LanguageManager.appBundle), icon: "doc.text.fill", preset: .all, presetStyle: .comprehensive)
            presetRow(String(localized: "Sleep Report", bundle: LanguageManager.appBundle), icon: "bed.double.fill", preset: .sleepPreset, presetStyle: .summary)
        } header: {
            Text(String(localized: "Presets", bundle: LanguageManager.appBundle))
        }
    }

    private var detailLevelSection: some View {
        Section {
            Picker(String(localized: "Detail Level", bundle: LanguageManager.appBundle), selection: $style) {
                Text(String(localized: "Summary", bundle: LanguageManager.appBundle)).tag(PDFReportGenerator.ReportStyle.summary)
                Text(String(localized: "Comprehensive", bundle: LanguageManager.appBundle)).tag(PDFReportGenerator.ReportStyle.comprehensive)
            }
            .pickerStyle(.segmented)
        } header: {
            Text(String(localized: "Detail Level", bundle: LanguageManager.appBundle))
        } footer: {
            Text(String(localized: "Comprehensive adds deep-dive metric analysis when the Deep-Dive section is enabled.", bundle: LanguageManager.appBundle))
        }
    }

    private func sectionToggle(
        _ item: (section: PDFReportGenerator.ReportSections, label: String, icon: String)
    ) -> some View {
        Toggle(isOn: binding(for: item.section)) {
            Label(item.label, systemImage: item.icon)
        }
        .disabled(!availableSections.contains(item.section))
        .tint(AppTheme.primary)
    }

    private func binding(for section: PDFReportGenerator.ReportSections) -> Binding<Bool> {
        Binding<Bool>(
            get: { sections.contains(section) },
            set: { newValue in
                if newValue {
                    sections.insert(section)
                } else {
                    sections.remove(section)
                }
            }
        )
    }

    private var sectionsSection: some View {
        Section {
            ForEach(PDFReportGenerator.ReportSections.sectionLabels, id: \.label) { item in
                sectionToggle(item)
            }
        } header: {
            Text(String(localized: "Sections", bundle: LanguageManager.appBundle))
        } footer: {
            Text(String(localized: "Unavailable sections are greyed out when data is not present.", bundle: LanguageManager.appBundle))
        }
    }

    // MARK: - Preset Row

    private func presetRow(_ label: String, icon: String, preset: PDFReportGenerator.ReportSections, presetStyle: PDFReportGenerator.ReportStyle) -> some View {
        Button { applyPreset(preset, style: presetStyle) } label: {
            presetRowLabel(label, icon: icon, preset: preset, presetStyle: presetStyle)
        }
    }

    private func applyPreset(_ preset: PDFReportGenerator.ReportSections, style presetStyle: PDFReportGenerator.ReportStyle) {
        withAnimation(.easeInOut(duration: 0.15)) {
            sections = Self.selection(for: preset, available: availableSections)
            style = presetStyle
        }
    }

    private func presetRowLabel(_ label: String, icon: String, preset: PDFReportGenerator.ReportSections, presetStyle: PDFReportGenerator.ReportStyle) -> some View {
        HStack {
            Label(label, systemImage: icon)
                .foregroundColor(AppTheme.textPrimary)
            Spacer()
            presetCheckmark(preset, presetStyle: presetStyle)
        }
    }

    @ViewBuilder
    private func presetCheckmark(_ preset: PDFReportGenerator.ReportSections, presetStyle: PDFReportGenerator.ReportStyle) -> some View {
        if let matched = matchedPreset, matched.sections == preset, matched.style == presetStyle {
            Image(systemName: "checkmark")
                .foregroundColor(AppTheme.primary)
                .fontWeight(.semibold)
        }
    }

    /// The first preset, in list order, that the selection matches. With data
    /// missing two presets can reduce to the same sections (Summary and Sleep
    /// Report on a night with no training, vitals, score or charts); only one
    /// row then carries the checkmark.
    private var matchedPreset: (sections: PDFReportGenerator.ReportSections, style: PDFReportGenerator.ReportStyle)? {
        let presets: [(sections: PDFReportGenerator.ReportSections, style: PDFReportGenerator.ReportStyle)] = [
            (.summaryPreset, .summary), (.all, .comprehensive), (.sleepPreset, .summary)
        ]
        return presets.first { sectionsMatch($0.sections, style: $0.style) }
    }

    private func sectionsMatch(_ preset: PDFReportGenerator.ReportSections, style presetStyle: PDFReportGenerator.ReportStyle) -> Bool {
        sections == Self.selection(for: preset, available: availableSections) && style == presetStyle
    }
}

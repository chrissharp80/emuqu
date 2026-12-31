// The report's links into the night's HRV, sleep and training load, and the
// tools a past night opened from History carries.

import SwiftUI

/// What History adds to a past night's report: deleting it, and a screen of
/// tools (tags and notes, re-analysis, the recording's data sources and
/// segments, export) that the report itself does not carry.
struct NightReportTools {
    let onDelete: () -> Void
    let toolsScreen: AnyView
    /// Opens the tools screen as soon as the report shows, for History's
    /// Edit Tags swipe: the tag editor is on that screen.
    var opensAtTools = false
}

extension RecoveryScoreDetailView {
    /// HRV, Sleep and Training load for this night, each opening its detail
    /// screen, so a past night opened from History reaches the same detail
    /// today's does from the Dashboard.
    var nightDetailLinks: some View {
        // Each link and its destination held in AnyView, on the heap: a detail
        // screen built inline in this body put the report over a phone's
        // main-thread stack (see `HeapState`).
        VStack(spacing: 8) {
            AnyView(hrvLink)
            AnyView(sleepLink)
            AnyView(trainingLink)
        }
        .buttonStyle(.plain)
    }

    private var hrvLink: some View {
        NavigationLink { AnyView(hrvDetail) } label: {
            nightLinkRow(icon: "waveform.path.ecg", title: String(localized: "HRV", bundle: LanguageManager.appBundle), value: rmssdText)
        }
        .accessibilityIdentifier("report.hrv")
    }

    /// Shown for every night: the sleep screen says when the night has no
    /// sleep data, and still carries the night's vitals.
    private var sleepLink: some View {
        NavigationLink { AnyView(sleepDetail) } label: {
            nightLinkRow(icon: "bed.double", title: String(localized: "Sleep", bundle: LanguageManager.appBundle), value: sleepValue)
        }
        .accessibilityIdentifier("report.sleep")
    }

    @ViewBuilder
    private var trainingLink: some View {
        if let training = nightTraining {
            NavigationLink { AnyView(trainingDetail(training)) } label: {
                nightLinkRow(icon: "figure.run", title: String(localized: "Training load", bundle: LanguageManager.appBundle), value: nil)
            }
            .accessibilityIdentifier("report.training")
        }
    }

    var deleteToolbarButton: some View {
        Button(role: .destructive) { confirmingDelete = true } label: {
            Image(systemName: "trash")
        }
        .accessibilityLabel(String(localized: "Delete reading", bundle: LanguageManager.appBundle))
    }

    var deleteConfirmButton: some View {
        Button(String(localized: "Delete", bundle: LanguageManager.appBundle), role: .destructive) { nightTools?.onDelete() }
    }

    var deleteConfirmMessage: some View {
        Text(String(localized: "It moves to Trash, where you can restore it.", bundle: LanguageManager.appBundle))
    }

    private var nightTraining: TrainingContext? {
        session.trainingSnapshot ?? result.trainingContext
    }

    private var sleepValue: String? {
        guard let minutes = session.sleepSnapshot?.nightSleepMinutes, minutes > 0 else { return nil }
        return LocalizedDuration.hoursMinutes(minutes: minutes)
    }

    private var hrvDetail: some View {
        HRVDetailV2View(session: session, result: result, recentSessions: recentSessions, baselineStats: baselineStats)
    }

    private var sleepDetail: some View {
        let settings = settingsManager.settings
        return SleepDetailV2View(
            session: session,
            sleepData: session.sleepSnapshot,
            recoveryVitals: session.vitalsSnapshot,
            recentSessions: recentSessions,
            temperatureUnit: settings.temperatureUnit,
            typicalSleepHours: settings.typicalSleepHours,
            userAge: RecoveryScoreCalculator.ScoringConfiguration(for: session, settings: settings).userAge,
            onAdjust: nil
        )
    }

    private func trainingDetail(_ context: TrainingContext) -> some View {
        TrainingDetailView(
            trainingMetrics: nil,
            trainingContext: context,
            followsLiveLoad: Calendar.current.isDateInToday(session.endDate ?? session.startDate)
        )
    }

    private func nightLinkRow(icon: String, title: String, value: String?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(AppTheme.primary)
                .frame(width: 24)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Spacer()
            nightLinkTrailing(value)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func nightLinkTrailing(_ value: String?) -> some View {
        if let value {
            Text(value)
                .font(.subheadline)
                .foregroundStyle(AppTheme.textSecondary)
        }
        Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(AppTheme.textTertiary)
    }

    /// The tools link History adds, at the foot of the report.
    @ViewBuilder
    var nightToolsLink: some View {
        if let nightTools {
            Button { showingNightTools = true } label: {
                nightLinkRow(icon: "wrench.and.screwdriver", title: String(localized: "Tags, notes and recording tools", bundle: LanguageManager.appBundle), value: nil)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("report.nightTools")
            .navigationDestination(isPresented: $showingNightTools) { nightTools.toolsScreen }
            .onAppear { openToolsIfAsked(nightTools) }
        }
    }

    /// Once per report: coming back from the tools screen leaves the report.
    private func openToolsIfAsked(_ tools: NightReportTools) {
        guard tools.opensAtTools, !openedToolsOnArrival else { return }
        openedToolsOnArrival = true
        showingNightTools = true
    }
}

/// The "Delete this reading?" confirmation the report shows before a past
/// night goes to Trash.
struct DeleteReadingConfirmation<Confirm: View, Message: View>: ViewModifier {
    @Binding var isPresented: Bool
    let button: Confirm
    let message: Message

    func body(content: Content) -> some View {
        content.confirmationDialog(
            String(localized: "Delete this reading?", bundle: LanguageManager.appBundle),
            isPresented: $isPresented,
            titleVisibility: .visible
        ) { button } message: { message }
    }
}

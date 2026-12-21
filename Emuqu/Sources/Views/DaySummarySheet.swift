// The sheet a calendar day opens: that day's sessions with their headline
// numbers, and deleting a reading from it.

import SwiftUI

@MainActor
struct DaySummarySheet: View {
    let date: Date
    /// Local, mutable copy so a delete removes the row immediately — the parent
    /// passes a value snapshot and only reloads on the next archive signal.
    @State private var sessions: [HRVSession]
    let onDelete: (HRVSession) async -> Bool

    @HeapState private var pendingDelete: HRVSession?
    @State private var deleteFailed = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dependencies) private var dependencies

    /// The FTPs every load on this sheet is scored with.
    private var loadAnchors: TrainingLoadPrecedence.FTPAnchors {
        .current(dependencies.app.settingsManager.settingsSnapshot)
    }

    /// The heart-rate anchors that put a TRIMP-scale load on the TSS scale.
    private var heartRateAnchors: TrainingLoadSeries.HeartRateAnchors { WorkoutLoadRestingHR.anchors }

    init(date: Date, sessions: [HRVSession], onDelete: @escaping (HRVSession) async -> Bool) {
        self.date = date
        _sessions = State(initialValue: sessions)
        self.onDelete = onDelete
    }

    var body: some View {
        NavigationStack {
            withDeleteConfirmation(daySessionList)
        }
    }

    private var sessionStack: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerCard
            ForEach(sessions, id: \.id) { session in
                deletableSessionRow(session)
            }
        }
    }

    private func deletableSessionRow(_ session: HRVSession) -> some View {
        sessionRow(session)
            .contextMenu { deleteMenuButton(session) }
    }

    private var daySessionList: some View {
        ScrollView {
            sessionStack
                .padding(18)
        }
        .background(AppTheme.background.ignoresSafeArea())
        .navigationTitle(Text(date.formatted(Date.FormatStyle(date: .long, time: .omitted).locale(LanguageManager.appLocale))))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { doneToolbarItem }
    }

    /// ScrollView rows cannot use `swipeActions` (List-only), so delete is
    /// exposed through a long-press context menu instead.
    private func deleteMenuButton(_ session: HRVSession) -> some View {
        Button(role: .destructive) {
            // ScrollView rows can't use swipeActions (List-only),
            // so expose delete via long-press context menu.
            pendingDelete = session
        } label: {
            Label(String(localized: "Delete Reading", bundle: LanguageManager.appBundle), systemImage: "trash")
        }
    }

    @ToolbarContentBuilder
    private var doneToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Done", bundle: LanguageManager.appBundle)) { dismiss() }
        }
    }

    private func withDeleteConfirmation(_ content: some View) -> some View {
        content
            .confirmationDialog(
                String(localized: "Delete this reading?", bundle: LanguageManager.appBundle),
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                titleVisibility: .visible
            ) {
                deleteConfirmationActions
            } message: {
                Text(String(localized: "This moves the reading to Trash. You can restore it from Settings.", bundle: LanguageManager.appBundle))
            }
            .alert(String(localized: "Couldn't delete this reading. Try again.", bundle: LanguageManager.appBundle), isPresented: $deleteFailed) {
                Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) {}
            }
    }

    @ViewBuilder
    private var deleteConfirmationActions: some View {
        Button(String(localized: "Delete", bundle: LanguageManager.appBundle), role: .destructive) {
            guard let session = pendingDelete else { return }
            pendingDelete = nil
            confirmDelete(session)
        }
        Button(String(localized: "Cancel", bundle: LanguageManager.appBundle), role: .cancel) {
            pendingDelete = nil
        }
    }

    /// The row only goes once the reading has actually left the archive.
    private func confirmDelete(_ session: HRVSession) {
        Task {
            guard await onDelete(session) else {
                deleteFailed = true
                return
            }
            sessions.removeAll { $0.id == session.id }
            if sessions.isEmpty { dismiss() }
        }
    }

    private var totalLoad: Double {
        let ftp = loadAnchors
        let heartRate = heartRateAnchors
        return sessions.reduce(0.0) { acc, s in
            acc + (s.workoutMetadata?.preferredTrainingLoad(ftp: ftp, heartRate: heartRate)?.value ?? 0)
        }
    }

    private var headerCard: some View {
        let dur = sessions.reduce(0.0) { acc, s in
            guard let end = s.endDate else { return acc }
            return acc + end.timeIntervalSince(s.startDate)
        }
        let durMin = Int(dur / 60)
        return HStack(spacing: 14) {
            loadStat
            Divider().frame(height: 36)
            sessionCountStat
            minutesStat(durMin)
            Spacer()
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(AppTheme.cardBackground)
        )
    }

    @ViewBuilder
    private func minutesStat(_ durMin: Int) -> some View {
        if durMin > 0 {
            Divider().frame(height: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(durMin)")
                    .font(.title2.bold().monospacedDigit())
                    .foregroundStyle(AppTheme.textPrimary)
                Text(verbatim: String(localized: "MINUTES", bundle: LanguageManager.appBundle))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AppTheme.textTertiary)
            }
        }
    }

    private var sessionCountStat: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "\(sessions.count)")
                .font(.title2.bold().monospacedDigit())
                .foregroundStyle(AppTheme.textPrimary)
            // A column heading under the number, the same for every count:
            // picking SESSION or SESSIONS by hand would be wrong for any
            // language with more than two plural forms.
            Text(verbatim: String(localized: "SESSIONS", bundle: LanguageManager.appBundle))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    private var loadStat: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "\(Int(totalLoad.rounded()))")
                .font(.title2.bold().monospacedDigit())
                .foregroundStyle(AppTheme.textPrimary)
            Text(verbatim: String(localized: "LOAD", bundle: LanguageManager.appBundle))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    private func sessionRow(_ session: HRVSession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sessionRowHeader(session)
            // Session-specific extra details inline so the user doesn't
            // need another tap to see the headline numbers.
            if let result = session.analysisResult, session.sessionType == .overnight {
                overnightDetailRow(session: session, result: result)
            }
            if let meta = session.workoutMetadata, session.sessionType == .workout {
                workoutDetailRow(meta: meta)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(AppTheme.cardBackground)
        )
    }

    private func sessionRowHeader(_ session: HRVSession) -> some View {
        let sport = session.workoutMetadata?.sport
        let isWorkout = session.sessionType == .workout
        return HStack(spacing: 10) {
            Image(systemName: Self.sessionIcon(session, sport: sport))
                .font(.title3)
                .foregroundStyle(isWorkout ? AppTheme.fitnessAccent : AppTheme.primary)
                .frame(width: 28)
            sessionRowTitle(session, sport: sport)
            Spacer()
            sessionRowLoad(session)
        }
    }

    private static func sessionTitle(_ session: HRVSession, sport: Sport?) -> String {
        if let sport { return sport.localizedName }
        if session.sessionType == .overnight { return String(localized: "Overnight HRV", bundle: LanguageManager.appBundle) }
        return String(localized: "Reading", bundle: LanguageManager.appBundle)
    }

    private static func sessionIcon(_ session: HRVSession, sport: Sport?) -> String {
        if let sport { return sport.icon }
        if session.sessionType == .overnight { return "moon.zzz.fill" }
        return "heart.fill"
    }

    private func sessionRowTitle(_ session: HRVSession, sport: Sport?) -> some View {
        let timeStr = LocalizedDateFormat.string(from: session.startDate, template: "jmm")
        let durSec = session.endDate.map { $0.timeIntervalSince(session.startDate) } ?? 0
        return VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: Self.sessionTitle(session, sport: sport))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
            // Locale-aware "min" abbreviation.
            Text(verbatim: "\(timeStr) · \(LocalizedDuration.minutes(Int(durSec / 60)))")
                .font(.caption)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    @ViewBuilder
    private func sessionRowLoad(_ session: HRVSession) -> some View {
        if let load = session.workoutMetadata?.preferredTrainingLoad(ftp: loadAnchors, heartRate: heartRateAnchors), load.value > 0 {
            VStack(alignment: .trailing, spacing: 1) {
                Text(verbatim: "\(Int(load.value.rounded()))")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(AppTheme.textPrimary)
                Text(verbatim: sourceLabel(for: load.source))
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textTertiary)
            }
        }
    }

    private func overnightDetailRow(session: HRVSession, result: HRVAnalysisResult) -> some View {
        HStack(spacing: 14) {
            detailField(label: "RMSSD", value: "\(Int(result.timeDomain.rmssd.rounded())) ms")
            if let score = session.recoveryScore {
                detailField(label: String(localized: "Recovery", bundle: LanguageManager.appBundle), value: Self.recoveryText(score))
            }
            if result.recordingMeanHR > 0 {
                detailField(label: String(localized: "Mean HR", bundle: LanguageManager.appBundle), value: "\(Int(result.recordingMeanHR.rounded())) bpm")
            }
            Spacer()
        }
    }

    /// The 0-100 score the row shows, or a dash when the stored score is
    /// not a number.
    private static func recoveryText(_ score: Double) -> String {
        guard let composite = historyDisplayScore(score).composite else { return "—" }
        return "\(composite)"
    }

    /// Respects the user's units setting instead of hardcoding km/m.
    private func workoutDetailRow(meta: WorkoutMetadata) -> some View {
        let units = UnitsPreferenceStore.current.resolved
        return HStack(spacing: 14) {
            if let dist = meta.distanceMeters, dist > 0 {
                detailField(label: String(localized: "Distance", bundle: LanguageManager.appBundle), value: units.formatDistance(meters: dist))
            }
            if let np = meta.normalizedPowerWatts, np > 0 {
                detailField(label: "NP", value: "\(Int(np.rounded())) W")
            }
            if let gain = meta.elevationGainMeters, gain > 2 {
                detailField(label: String(localized: "Climb", bundle: LanguageManager.appBundle), value: units.formatElevation(meters: gain))
            }
            Spacer()
        }
    }

    private func detailField(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.textTertiary)
            Text(verbatim: value)
                .font(.caption.monospacedDigit())
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    /// Coggan and Banister are the models' authors and HRSS / METs are unit
    /// names, the same in every language; only the estimate label translates.
    private func sourceLabel(for source: WorkoutMetadata.TrainingLoadSource) -> String {
        switch source {
        case .power: return "Coggan"
        case .hr: return "HRSS"
        case .mets: return "METs"
        case .banister: return "Banister"
        case .routeHistory: return String(localized: "est", bundle: LanguageManager.appBundle)
        }
    }
}

import SwiftUI

/// View for managing deleted sessions (trash bin)
/// Shows sessions that were intentionally deleted and can be restored or permanently removed
struct TrashView: View {
    @Environment(RRCollector.self) var collector
    @State private var deletedSessions: [SessionRecoveryService.DeletedSessionRow] = []
    /// Bumped to read the list again (`.task(id: listVersion)`).
    @State private var listVersion = 0
    @State private var isRestoring = false
    /// A permanent delete is running; every action waits for it.
    @State private var isDeleting = false
    @State private var restoringId: UUID?
    @State private var showingClearAllConfirmation = false
    @State private var statusMessage: String?
    /// The session whose permanent delete is awaiting confirmation.
    @State private var pendingDeleteId: UUID?

    var body: some View {
        List {
            emptyTrashSection

            trashStatusSection
        }
        .zenFormBackground()
        .navigationTitle(String(localized: "Trash", bundle: LanguageManager.appBundle))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: listVersion) {
            await loadDeletedSessions()
        }
        .confirmationDialog(
            String(localized: "Permanently Delete All?", bundle: LanguageManager.appBundle),
            isPresented: $showingClearAllConfirmation,
            titleVisibility: .visible
        ) { clearAllActions } message: { clearAllMessage }
        .modifier(SingleDeleteConfirmation(pendingDeleteId: $pendingDeleteId, onDelete: permanentlyDelete))
    }

    @ViewBuilder
    private var clearAllActions: some View {
        Button(String(localized: "Delete All", bundle: LanguageManager.appBundle), role: .destructive) {
            permanentlyDeleteAll()
        }
        Button(String(localized: "Cancel", bundle: LanguageManager.appBundle), role: .cancel) {}
    }

    private var clearAllMessage: some View {
        Text(String(localized: "This will permanently remove all \(deletedSessions.count) deleted sessions. This cannot be undone.", bundle: LanguageManager.appBundle))
    }

    @ViewBuilder
    private var emptyTrashSection: some View {
        if deletedSessions.isEmpty {
            trashIsEmptySection
        } else {
            deletedSessionsSection
            clearAllSection
        }
    }

    private var deletedSessionsSection: some View {
        Section {
            ForEach(deletedSessions) { session in
                deletedSessionRow(session)
            }
        } header: {
            Text(String(localized: "\(deletedSessions.count) Deleted Sessions", bundle: LanguageManager.appBundle))
        } footer: {
            Text(String(localized: "Deleted sessions stay here for 90 days unless you remove them sooner.", bundle: LanguageManager.appBundle))
        }
    }

    private var clearAllSection: some View {
        Section {
            Button(role: .destructive) {
                showingClearAllConfirmation = true
            } label: {
                bodyLabel
            }
            .disabled(isRestoring || isDeleting)
        }
    }

    @ViewBuilder
    private var trashStatusSection: some View {
        if let message = statusMessage {
            Section {
                Text(message)
                    .font(.caption)
                    .foregroundColor(AppTheme.sageText)
            }
        }
    }

    private var trashIsEmptySection: some View {
        Section {
            VStack(spacing: 12) {
                Image(systemName: "trash.slash")
                    .scaledFont(size: 48)
                    .foregroundColor(AppTheme.textTertiary)
                Text(String(localized: "Trash is Empty", bundle: LanguageManager.appBundle))
                    .font(.headline)
                    .foregroundColor(AppTheme.textSecondary)
                Text(String(localized: "Deleted sessions will appear here for recovery", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .foregroundColor(AppTheme.textTertiary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
        }
    }

    private var bodyLabel: some View {
        HStack {
            Image(systemName: "trash.fill")
            Text(String(localized: "Permanently Delete All", bundle: LanguageManager.appBundle))
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Deleted Session Row

    /// While a restore or a permanent delete runs, every row's buttons are
    /// disabled, not only the affected row's, so a second action cannot start
    /// over it.
    private func deletedSessionRow(_ session: SessionRecoveryService.DeletedSessionRow) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(formatDate(session.date))
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(AppTheme.textPrimary)
                Text(String(localized: "\(session.beatCount) beats", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .foregroundColor(AppTheme.textTertiary)
            }
            Spacer()
            if isRestoring, restoringId == session.id {
                ProgressView()
                    .scaleEffect(0.8)
            } else {
                trashRowActions(session.id)
                    .disabled(isRestoring || isDeleting)
            }
        }
        .padding(.vertical, 4)
    }

    private func trashRowActions(_ id: UUID) -> some View {
        HStack(spacing: 8) {
            trashRowButton(
                glyph: "arrow.uturn.backward.circle.fill",
                tint: AppTheme.sage,
                label: String(localized: "Restore session", bundle: LanguageManager.appBundle),
                hint: String(localized: "Moves this session back to your archive", bundle: LanguageManager.appBundle)
            ) { restoreSession(id) }
            trashRowButton(
                glyph: "xmark.circle.fill",
                tint: AppTheme.terracotta,
                label: String(localized: "Permanently delete session", bundle: LanguageManager.appBundle),
                hint: String(localized: "Removes this session forever; cannot be undone", bundle: LanguageManager.appBundle)
            ) { pendingDeleteId = id }
        }
    }

    private func trashRowButton(glyph: String, tint: Color, label: String, hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: glyph)
                .font(.title2)
                .foregroundColor(tint)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityHint(hint)
    }

    // MARK: - Actions

    /// Read off the main actor (`SessionRecoveryService.deletedSessions`); a
    /// read the screen's leaving cancelled leaves the list as it was.
    private func loadDeletedSessions() async {
        guard let rows = await collector.recovery.recoveryService.deletedSessions() else { return }
        deletedSessions = rows
    }

    /// Reads the list again (`.task(id: listVersion)`).
    private func reloadDeletedSessions() {
        listVersion += 1
    }

    private func restoreSession(_ id: UUID) {
        isRestoring = true
        restoringId = id
        Task {
            let restored = await collector.recovery.restoreFromTrash(id) != nil
            await MainActor.run { finishRestore(succeeded: restored) }
        }
    }

    /// The list is reloaded either way: a failed restore can still have
    /// changed what the trash holds, and a stale row would offer actions on
    /// an entry that is no longer there.
    @MainActor
    private func finishRestore(succeeded: Bool) {
        isRestoring = false
        restoringId = nil
        reloadDeletedSessions()
        if succeeded {
            showTransientStatus(String(localized: "Session restored successfully", bundle: LanguageManager.appBundle))
        } else {
            statusMessage = String(localized: "Failed to restore session", bundle: LanguageManager.appBundle)
        }
    }

    /// A success banner is transient — three seconds, then it clears itself,
    /// unless another message replaced it meanwhile: a failure message stays
    /// until the next action so the user can read it.
    private func showTransientStatus(_ message: String) {
        statusMessage = message
        Task {
            await sleepQuietly(3_000_000_000, context: "showTransientStatus")
            await MainActor.run { clearStatus(ifStill: message) }
        }
    }

    /// Clears the banner only if it still shows `message`; a newer message stays.
    private func clearStatus(ifStill message: String) {
        if statusMessage == message { statusMessage = nil }
    }

    private func permanentlyDelete(_ id: UUID) {
        deletePermanently([id], successMessage: nil)
    }

    private func permanentlyDeleteAll() {
        let message = String(localized: "All deleted sessions permanently removed", bundle: LanguageManager.appBundle)
        deletePermanently(deletedSessions.map(\.id), successMessage: message)
    }

    /// Deletes for good, then reloads the list, which still shows every
    /// session that could not be removed.
    private func deletePermanently(_ ids: [UUID], successMessage: String?) {
        isDeleting = true
        Task { @MainActor in
            let outcome = await collector.recovery.permanentlyDelete(ids)
            isDeleting = false
            reloadDeletedSessions()
            report(outcome, successMessage: successMessage)
        }
    }

    /// A failure stays on screen until the next action; a success clears an
    /// earlier failure and shows `successMessage`, if any, for three seconds.
    private func report(_ outcome: TrashDeletionOutcome, successMessage: String?) {
        if let failure = Self.failureMessage(for: outcome) {
            statusMessage = failure
            return
        }
        statusMessage = nil
        if let successMessage { showTransientStatus(successMessage) }
    }

    /// One line for sessions still in the Trash, one for what they exported
    /// (heart rate, HRV, sleep, workouts) still in Apple Health; nil when
    /// everything went.
    private static func failureMessage(for outcome: TrashDeletionOutcome) -> String? {
        var lines: [String] = []
        if outcome.kept > 0 {
            lines.append(String(localized: "\(outcome.kept) sessions could not be removed. Try again.", bundle: LanguageManager.appBundle))
        }
        if outcome.healthSamplesKept > 0 {
            lines.append(String(localized: "Some of what this app wrote to Apple Health (heart rate, HRV, sleep or workouts) could not be deleted. Remove it in the Health app: tap your picture, then Privacy, then Apps and Services, then Emuqu.", bundle: LanguageManager.appBundle))
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    // MARK: - Helpers

    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = LanguageManager.appLocale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

/// Confirms a single permanent delete: it removes the trashed file, its raw
/// backup, its iCloud copy and its HRV in Apple Health, and a slip of the
/// finger must not do that.
private struct SingleDeleteConfirmation: ViewModifier {
    @Binding var pendingDeleteId: UUID?
    let onDelete: (UUID) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            String(localized: "Permanently Delete Session?", bundle: LanguageManager.appBundle),
            isPresented: Binding(get: { pendingDeleteId != nil }, set: { if !$0 { pendingDeleteId = nil } }),
            titleVisibility: .visible
        ) { actions } message: {
            Text(String(localized: "This session and its backups will be removed for good. This cannot be undone.", bundle: LanguageManager.appBundle))
        }
    }

    @ViewBuilder
    private var actions: some View {
        Button(String(localized: "Delete", bundle: LanguageManager.appBundle), role: .destructive) {
            if let id = pendingDeleteId { onDelete(id) }
            pendingDeleteId = nil
        }
        Button(String(localized: "Cancel", bundle: LanguageManager.appBundle), role: .cancel) { pendingDeleteId = nil }
    }
}

#Preview {
    NavigationStack {
        TrashView()
            .environment(RRCollector(dependencies: AppDependencies()))
    }
}

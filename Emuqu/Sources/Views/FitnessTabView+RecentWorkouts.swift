// The Recent workouts list: its entries, date labels, and deleting a
// workout from the list or the summary sheet.

import Charts
import CoreLocation
import MapKit
import SwiftUI

extension FitnessTabView {
    /// The confirmed context-menu delete from the Recent list. A failure
    /// raises the tab's alert, so it shows now and never later on a sheet.
    func deleteRecentWorkout(_ id: UUID) {
        Task {
            if !(await deleteWorkout(id)) { recentWorkoutDeleteFailed = true }
        }
    }

    /// The Recent list's context-menu delete asks first; a failed delete is
    /// alerted from the tab, where the user is.
    func withRecentDeleteDialogs(_ content: some View) -> some View {
        content
            .confirmationDialog(
                String(localized: "Delete this workout?", bundle: LanguageManager.appBundle),
                isPresented: recentDeleteBinding,
                titleVisibility: .visible,
                presenting: pendingRecentDeleteId
            ) { id in
                Button(String(localized: "Delete Workout", bundle: LanguageManager.appBundle), role: .destructive) {
                    deleteRecentWorkout(id)
                }
                Button(String(localized: "Cancel", bundle: LanguageManager.appBundle), role: .cancel) {}
            } message: { _ in
                Text(String(localized: "This moves the reading to the Trash. You can restore it from Settings → More settings → iCloud & Data → Trash.", bundle: LanguageManager.appBundle))
            }
            .alert(String(localized: "Couldn't delete this reading. Try again.", bundle: LanguageManager.appBundle), isPresented: $recentWorkoutDeleteFailed) {
                Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) { recentWorkoutDeleteFailed = false }
            }
    }

    private var recentDeleteBinding: Binding<Bool> {
        Binding(
            get: { pendingRecentDeleteId != nil },
            set: { if !$0 { pendingRecentDeleteId = nil } }
        )
    }

    func recentWorkoutEntries() -> [SessionArchiveEntry] {
        collector.archive.store.entries
            .filter { $0.sessionType == .workout }
            .sorted { $0.date > $1.date }
    }

    func withinDays(_ date: Date, _ days: Int) -> Bool {
        guard let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) else {
            return false
        }
        return date >= cutoff
    }

    /// In the app language, not the phone's, so an in-app language switch
    /// takes effect without a relaunch.
    func relativeDate(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = LanguageManager.appLocale
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    func formattedDate(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(LanguageManager.appLocale))
    }

    /// Moves the workout to the Trash the way History does
    /// (`SessionDeletion`) and closes its summary sheet. False when the
    /// archive could not move it; the caller raises the alert where the user
    /// is (the sheet's `workoutDeleteFailed`, or the tab's
    /// `recentWorkoutDeleteFailed`).
    func deleteWorkout(_ id: UUID) async -> Bool {
        do {
            try await dependencies.storage.sessionDeletion.moveToTrash(id)
        } catch {
            debugLog("[Fitness] Failed to delete workout \(id): \(error)", level: .error)
            return false
        }
        if selectedHistorySession?.id == id { selectedHistorySession = nil }
        if lastCompletedSession?.id == id { lastCompletedSession = nil }
        // The totals above the list count the deleted workout until reloaded.
        Task { await loadWorkoutElevationTotals() }
        return true
    }
}

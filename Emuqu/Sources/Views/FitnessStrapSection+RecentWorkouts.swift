// The recent-workouts list: each row opens the workout's summary off the
// main actor, and its context menu asks to delete it.

import Charts
import CoreLocation
import SwiftUI

extension FitnessStrapSection {
    @ViewBuilder
    func recentWorkoutsList(entries: [SessionArchiveEntry]) -> some View {
        if !entries.isEmpty {
            recentWorkoutsColumn(entries: entries)
        }
    }

    private func recentWorkoutsColumn(entries: [SessionArchiveEntry]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Recent", bundle: LanguageManager.appBundle))
                .font(.headline)
            ForEach(entries.prefix(5), id: \.sessionId) { entry in
                recentRow(entry: entry)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func recentRow(entry: SessionArchiveEntry) -> some View {
        Button {
            openRecentWorkout(entry)
        } label: {
            recentRowLabel(entry: entry)
        }
        .buttonStyle(.plain)
        .contextMenu { deleteWorkoutButton(entry, title: String(localized: "Delete Workout", bundle: LanguageManager.appBundle)) }
    }

    /// Not a sync `retrieve(...)` on main thread inside the
    /// button action. For workout sessions the rrSeries is what makes the file
    /// heavy (1+ MB on long activities), so that tap visibly froze the row while
    /// the SHA256 + decrypt ran. The summary view tolerates a lightweight load
    /// and lazy-fetches details if needed. An unreadable file raises the
    /// tab's "Couldn't load this workout." alert instead of doing nothing.
    private func openRecentWorkout(_ entry: SessionArchiveEntry) {
        let archive = collector.archive
        let id = entry.sessionId
        Task { @MainActor in
            let session = await Task.detached(priority: .userInitiated) {
                archive.retrieveLightweightOrLog(id, caller: "Fitness.recentRow")
            }.value
            if let session {
                selectedHistorySession = session
            } else {
                recentWorkoutLoadFailed = true
            }
        }
    }

    private func deleteWorkoutButton(_ entry: SessionArchiveEntry, title: String) -> some View {
        Button(role: .destructive) {
            requestDeleteWorkout(entry.sessionId)
        } label: {
            Label(title, systemImage: "trash")
        }
    }

    private func recentRowLabel(entry: SessionArchiveEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: SessionType.workout.icon)
                .foregroundStyle(AppTheme.fitnessAccent)
                .frame(width: 28)
                .accessibilityHidden(true)
            recentRowTitle(entry: entry)
            Spacer()
            if let hr = entry.meanHR {
                Text(String(localized: "\(Int(hr.rounded())) bpm", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            Image(systemName: "chevron.forward")
                .accessibilityHidden(true)
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.textTertiary)
        }
        .padding(12)
        .background(AppTheme.cardBackground)
        .cornerRadius(10)
    }

    private func recentRowTitle(entry: SessionArchiveEntry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text((entry.notes?.isEmpty == false ? entry.notes : nil) ?? String(localized: "Workout", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(AppTheme.textPrimary)
            Text(formattedDate(entry.date))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
        }
    }
}

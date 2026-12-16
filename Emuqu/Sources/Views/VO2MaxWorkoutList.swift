import SwiftUI

/// Every workout the estimate read, newest first: what it was, whether it
/// counted or why not, its useful minutes and how far it moved the estimate.
/// A workout this app recorded opens its summary.
struct VO2MaxWorkoutList: View {
    let workouts: [VO2WorkoutRow]
    let open: (UUID) -> Void

    var body: some View {
        Section {
            if workouts.isEmpty {
                Text(VO2MaxCopy.noWorkouts).foregroundStyle(AppTheme.textSecondary)
            }
            ForEach(workouts, content: listRow)
        } header: {
            Text(VO2MaxCopy.workoutsTitle)
        } footer: {
            Text(VO2MaxCopy.workoutsFootnote)
        }
    }

    /// A workout this app recorded is a button that opens its summary.
    @ViewBuilder
    private func listRow(_ row: VO2WorkoutRow) -> some View {
        if let sessionID = row.sessionID {
            Button { open(sessionID) } label: { VO2WorkoutRowView(row: row) }
                .tint(AppTheme.textPrimary)
        } else {
            VO2WorkoutRowView(row: row)
        }
    }
}

/// One workout's lines, shared by the list and the workout's own summary.
struct VO2WorkoutRowView: View {
    let row: VO2WorkoutRow
    var showsTitle = true

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if showsTitle { Text(verbatim: VO2MaxCopy.workoutTitle(row)).font(.subheadline.weight(.semibold)) }
            Text(VO2MaxCopy.outcome(row.outcome))
                .font(.caption)
                .foregroundStyle(row.isUsed ? AppTheme.textPrimary : AppTheme.textSecondary)
            if row.isUsed || row.usefulMinutes > 0 {
                Text(VO2MaxCopy.usefulMinutesCount(row.usefulMinutes)).font(.caption).foregroundStyle(AppTheme.textSecondary)
            }
            if let movement = VO2MaxCopy.movement(row) {
                Text(verbatim: movement).font(.caption.monospacedDigit()).foregroundStyle(AppTheme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

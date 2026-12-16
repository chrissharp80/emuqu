import SwiftUI

/// On a workout's summary: what this workout did to the VO2max estimate,
/// read from the stored record by the workout's session id. Nothing shows
/// for a workout the estimate does not read, or before it is ready.
struct VO2WorkoutSummaryCard: View {
    @Environment(\.dependencies) var dependencies
    let sessionID: UUID

    private var coordinator: VO2MaxCoordinator { dependencies.analysis.vo2MaxCoordinator }

    var body: some View {
        Group {
            if let row = coordinator.workoutRow(sessionID: sessionID) { card(row) }
        }
        .task { coordinator.refreshIfStale() }
    }

    private func card(_ row: VO2WorkoutRow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "VO2max")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            VO2WorkoutRowView(row: row, showsTitle: false)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityIdentifier("workoutSummary.vo2Max")
    }
}

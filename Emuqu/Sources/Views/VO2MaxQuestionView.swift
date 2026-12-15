import SwiftUI

/// Section 9.4: the question about a reading above the maximum, with the real
/// numbers. The person decides; the app never changes the setting on its own.
struct VO2MaxQuestionView: View {
    @Environment(\.dependencies) var dependencies
    let question: VO2PendingMaxHeartRateQuestion
    let readout: VO2Readout

    private var coordinator: VO2MaxCoordinator { dependencies.analysis.vo2MaxCoordinator }

    private var currentMaximum: Int { Int((readout.maxHeartRate ?? 0).rounded()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(VO2MaxCopy.question(reading: question.reading, current: currentMaximum, fromAge: readout.maxHeartRateSource == .ageFormula))
                .font(.subheadline.weight(.semibold))
            Text(VO2MaxCopy.questionFootnote).font(.caption).foregroundStyle(AppTheme.textSecondary)
            buttons
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).stroke(AppTheme.textTertiary.opacity(0.4)))
    }

    private var buttons: some View {
        HStack {
            Button(VO2MaxCopy.yes) { coordinator.acceptMaxHeartRate() }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("fitness.vo2MaxCard.acceptMax")
            Button(VO2MaxCopy.no) { coordinator.refuseMaxHeartRate() }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("fitness.vo2MaxCard.refuseMax")
        }
    }
}

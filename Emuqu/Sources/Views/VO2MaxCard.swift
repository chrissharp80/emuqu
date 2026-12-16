import SwiftUI

/// The VO2max estimate on the Fitness tab (section 13). It stays visible and
/// says why when it cannot show a number, instead of hiding.
struct VO2MaxCard: View {
    @Environment(\.dependencies) var dependencies
    @State private var isSetupPresented = false
    @State private var isDetailPresented = false

    private var coordinator: VO2MaxCoordinator { dependencies.analysis.vo2MaxCoordinator }

    var body: some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.cardBackground)
            .cornerRadius(12)
            .task { coordinator.refreshIfStale() }
            .sheet(isPresented: $isSetupPresented) { VO2MaxSetupSheet() }
            .sheet(isPresented: $isDetailPresented) { VO2MaxDetailSheet() }
            .accessibilityIdentifier("fitness.vo2MaxCard")
    }

    @ViewBuilder
    private var content: some View {
        switch coordinator.status {
        case .computing: message(VO2MaxCopy.computing)
        case let .needsSetup(needs): setupPrompt(needs)
        case let .checkValue(field): message(VO2MaxCopy.checkValue(field))
        case .hiddenForMedication: message(VO2MaxCopy.medicationHidden)
        case .healthUnavailable: message(VO2MaxCopy.healthUnavailable)
        case let .ready(readout): ready(readout)
        }
    }

    private var header: some View {
        Text(verbatim: "VO2max")
            .scaledFont(size: 15, weight: .semibold)
            .foregroundStyle(AppTheme.textSecondary)
    }

    private func message(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            Text(text).font(.subheadline).foregroundStyle(AppTheme.textPrimary)
        }
    }

    /// Names each missing answer; the sheet asks only what it can answer.
    private func setupPrompt(_ needs: [VO2SetupNeed]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            message(VO2MaxCopy.setupPrompt)
            ForEach(needs.filter { $0 != .medication }, id: \.self) { need in
                Text(VO2MaxCopy.setupNeed(need)).font(.caption).foregroundStyle(AppTheme.textSecondary)
            }
            Button(VO2MaxCopy.setupButton) { isSetupPresented = true }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("fitness.vo2MaxCard.setup")
        }
    }

    private func ready(_ readout: VO2Readout) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            VO2MaxValueView(display: readout.display)
            VO2MaxTrendView(readout: readout)
            if let question = readout.question { VO2MaxQuestionView(question: question, readout: readout) }
            Button(VO2MaxCopy.detailsButton) { isDetailPresented = true }
                .font(.footnote)
                .accessibilityIdentifier("fitness.vo2MaxCard.details")
        }
    }
}

/// The number, its range and its label.
struct VO2MaxValueView: View {
    let display: VO2DisplayValue

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: VO2MaxCopy.number(display.vo2max)).scaledFont(size: 34, weight: .bold, monospacedDigit: true)
                Text(verbatim: "mL/kg/min").font(.caption).foregroundStyle(AppTheme.textSecondary)
            }
            Text(VO2MaxCopy.range(display.lower, display.upper)).font(.caption).foregroundStyle(AppTheme.textSecondary)
            Text(VO2MaxCopy.stage(display.stage)).font(.caption).foregroundStyle(AppTheme.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The two trend windows, the weight line and the last workout's outcome
/// and how far it moved the estimate.
struct VO2MaxTrendView: View {
    let readout: VO2Readout

    private static let windowWeeks = [12, 26]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(readout.trend.enumerated()), id: \.offset) { index, reading in
                Text(VO2MaxCopy.trendLine(weeks: Self.windowWeeks[min(index, 1)], reading.status)).font(.footnote)
            }
            if let weightPart = readout.trend.compactMap(\.weightPart).first {
                Text(VO2MaxCopy.weightLine(weightPart)).font(.caption).foregroundStyle(AppTheme.textSecondary)
            }
            lastWorkout
        }
    }

    @ViewBuilder
    private var lastWorkout: some View {
        if let record = readout.lastWorkout {
            Text(VO2MaxCopy.usefulMinutes(record.usefulMinutes)).font(.caption).foregroundStyle(AppTheme.textSecondary)
            Text(VO2MaxCopy.outcome(record.outcome)).font(.caption).foregroundStyle(AppTheme.textSecondary)
            if let movement = readout.explanation.workouts.first.flatMap(VO2MaxCopy.movement) {
                Text(verbatim: movement).font(.caption.monospacedDigit()).foregroundStyle(AppTheme.textSecondary)
            }
        }
    }
}

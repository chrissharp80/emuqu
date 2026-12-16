import SwiftUI

/// "How it got here": where the estimate started, how many workouts it used
/// and left out and why, the max heart rate in use and the hill factor.
struct VO2MaxOriginSection: View {
    let readout: VO2Readout

    private var workouts: [VO2WorkoutRow] { readout.explanation.workouts }

    /// Each reason a workout was not used, with how many, most first.
    private var reasons: [(text: String, count: Int)] {
        let counts = Dictionary(grouping: workouts.filter { !$0.isUsed }) { VO2MaxCopy.outcome($0.outcome) }.mapValues(\.count)
        return counts.map { (text: $0.key, count: $0.value) }.sorted { ($0.count, $1.text) > ($1.count, $0.text) }
    }

    var body: some View {
        Section(VO2MaxCopy.originTitle) {
            if let start = readout.explanation.start { startRows(start) }
            Text(VO2MaxCopy.usedCount(workouts.filter(\.isUsed).count))
            Text(VO2MaxCopy.notUsedCount(workouts.count(where: { !$0.isUsed })))
            ForEach(reasons, id: \.text) { reasonRow($0.text, count: $0.count) }
            if let maximum = readout.maxHeartRate { Text(VO2MaxCopy.maxHeartRate(maximum, source: readout.maxHeartRateSource)) }
            Text(VO2MaxCopy.hillFactor(readout.hillFactor))
        }
    }

    @ViewBuilder
    private func startRows(_ start: VO2StartSummary) -> some View {
        Text(VO2MaxCopy.start(start))
        ForEach(VO2MaxCopy.startFollowUps(start), id: \.self) { Text($0) }
    }

    private func reasonRow(_ text: String, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).font(.caption).foregroundStyle(AppTheme.textSecondary)
            Spacer()
            Text(verbatim: "\(count)").font(.caption.monospacedDigit()).foregroundStyle(AppTheme.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}

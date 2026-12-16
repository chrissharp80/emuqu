import Charts
import SwiftUI

/// The estimate week by week with its likely range (section 13's display
/// rule), and a dot at each workout that counted.
struct VO2MaxHistoryChart: View {
    let explanation: VO2Explanation

    private var used: [VO2WorkoutRow] {
        explanation.workouts.filter { $0.isUsed && $0.vo2maxAfter != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            chart
                .frame(height: 180)
                .summaryChartAccessibility(VO2MaxCopy.chartLabel)
            Text(VO2MaxCopy.chartFootnote).font(.caption).foregroundStyle(AppTheme.textSecondary)
        }
    }

    private var chart: some View {
        Chart {
            ForEach(explanation.history, id: \.date) { point in
                AreaMark(x: .value("Date", point.date), yStart: .value("Lower", point.lower), yEnd: .value("Upper", point.upper))
                    .foregroundStyle(AppTheme.fitnessAccent.opacity(0.2))
                LineMark(x: .value("Date", point.date), y: .value("VO2max", point.vo2max))
                    .foregroundStyle(AppTheme.fitnessAccent)
            }
            ForEach(used) { row in
                PointMark(x: .value("Date", row.date), y: .value("VO2max", row.vo2maxAfter ?? 0))
                    .symbolSize(18)
                    .foregroundStyle(AppTheme.textPrimary)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
    }
}

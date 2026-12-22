// The hour-of-day time axis the overnight charts share.

import Charts
import SwiftUI

/// The time axis both overnight charts share.
///
/// Labels are forced to hour-of-day: Swift Charts' automatic format picks
/// date labels like "May 16 / May 17" when a night crosses midnight, which
/// reads as broken on a single-night chart.
///
/// The plot is inset on both sides by half a label's width so an hour label
/// centred on a tick at either end of the night stays inside the chart. The
/// inset is a scaled metric, so it grows with Dynamic Type along with the
/// labels.
struct OvernightTimeAxis: ViewModifier {
    let domain: ClosedRange<Date>
    @ScaledMetric(relativeTo: .caption2) private var edgeInset: CGFloat = 24

    func body(content: Content) -> some View {
        content
            .chartXAxis {
                AxisMarks(values: .automatic) { _ in
                    AxisGridLine()
                    AxisTick()
                    AxisValueLabel(format: .dateTime.hour())
                }
            }
            .chartXScale(domain: domain, range: .plotDimension(startPadding: edgeInset, endPadding: edgeInset))
    }
}

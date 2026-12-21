// Trailing room on a multi-day chart's x axis for its last date label.

import Charts
import SwiftUI

/// Room after a multi-day chart's last reading for the date label that starts
/// there, which Swift Charts otherwise cuts to "D…".
struct DateAxisRoom: ViewModifier {
    @ScaledMetric(relativeTo: .caption2) private var labelWidth: CGFloat = 40

    func body(content: Content) -> some View {
        content.chartXScale(range: .plotDimension(startPadding: 0, endPadding: labelWidth))
    }
}

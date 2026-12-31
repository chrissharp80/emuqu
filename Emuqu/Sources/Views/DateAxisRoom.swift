// Trailing room on a multi-day chart's x axis for its last date label.

import Charts
import SwiftUI

/// Room after a multi-day chart's last reading for the date label that starts
/// there, which Swift Charts otherwise cuts to "D…".
///
/// A zoomed chart (`ZoomableDateAxis`) passes the days it shows down as
/// `chartDateWindow`; the domain and the room are set here together,
/// since a second x scale set further out would not reach the chart.
struct DateAxisRoom: ViewModifier {
    @ScaledMetric(relativeTo: .caption2) private var labelWidth: CGFloat = 40
    @Environment(\.chartDateWindow) private var window

    @ViewBuilder
    func body(content: Content) -> some View {
        if let window {
            content.chartXScale(domain: window.start ... window.end, range: .plotDimension(startPadding: 0, endPadding: labelWidth))
        } else {
            content.chartXScale(range: .plotDimension(startPadding: 0, endPadding: labelWidth))
        }
    }
}

extension EnvironmentValues {
    /// The days a zoomed date chart shows; nil for a chart shown whole.
    @Entry var chartDateWindow: DateInterval?
}

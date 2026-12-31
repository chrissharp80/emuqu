import Charts
import SwiftUI

/// A trend chart drawn small is a preview: a tap, or its Expand button,
/// opens it full screen to zoom and move through (Apple's charting guidance:
/// a small chart previews a larger one shown in its own view). Dragging the
/// preview still scrubs it, and a press and hold still does what it did.
struct ExpandableChart<Expanded: View>: ViewModifier {
    let title: String
    let readings: [ChartReading]
    let legend: [ChartLegendItem]
    @ViewBuilder let expanded: () -> Expanded
    @State private var isExpanded = false

    func body(content: Content) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            content
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { isExpanded = true })
            expandButton
        }
        .fullScreenCover(isPresented: $isExpanded) {
            ExpandedChartScreen(title: title, readings: readings, legend: legend, chart: expanded)
        }
    }

    private var expandButton: some View {
        Button { isExpanded = true } label: {
            Label(String(localized: "Expand", bundle: LanguageManager.appBundle), systemImage: "arrow.up.left.and.arrow.down.right")
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("chart.expand")
    }
}

/// One chart filling the screen: range buttons as in Apple Health, then
/// pinch, drag and press-and-hold on a chart big enough to use them.
struct ExpandedChartScreen<Chart: View>: View {
    let title: String
    let readings: [ChartReading]
    let legend: [ChartLegendItem]
    let chart: () -> Chart
    @State private var zoom: DateChartZoom?
    /// The last place a press and hold, then a drag, chose on the chart.
    @State private var selected: Date?
    @Environment(\.dismiss) private var dismiss

    init(title: String, readings: [ChartReading], legend: [ChartLegendItem], chart: @escaping () -> Chart) {
        self.title = title
        self.readings = readings
        self.legend = legend
        self.chart = chart
        _zoom = State(initialValue: DateChartZoom(dates: readings.map(\.date)))
    }

    var body: some View {
        NavigationStack {
            content
                .padding(16)
                .background(AppTheme.background.ignoresSafeArea())
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { doneButton }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            ChartScreenHeader(title: title, shown: zoom?.window)
            rangeButtons
            ChartReadingPill(reading: selectedReading)
            selectableChart
            ChartLegend(items: legend)
            Text(String(localized: "Tap a point to read it, pinch to zoom in where your fingers are, and drag to move along.", bundle: LanguageManager.appBundle))
                .font(.footnote)
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    @ViewBuilder
    private var rangeButtons: some View {
        if let zoom { ChartRangeButtons(zoom: zoom, choose: choose) }
    }

    private func choose(_ next: DateChartZoom) {
        zoom = next
    }

    /// The y axis fitted to the readings on screen, as Apple Health does,
    /// rather than to zero.
    private var selectableChart: some View {
        fitted(zoomedChart)
            .chartOverlay { proxy in ChartSelectionRule(proxy: proxy, date: selectedReading?.date) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The reading nearest the chosen date, while that day is on screen.
    /// It stays after the finger lifts, as in Apple Health.
    @ViewBuilder
    private func fitted(_ chart: some View) -> some View {
        if let range = ChartReading.valueRange(readings, in: zoom?.window) {
            chart.chartYScale(domain: range)
        } else {
            chart
        }
    }

    private var selectedReading: ChartReading? {
        guard let reading = selected.flatMap({ ChartReading.nearest(to: $0, in: readings) }) else { return nil }
        guard let zoom else { return reading }
        return zoom.window.contains(reading.date) ? reading : nil
    }

    private var doneButton: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button(String(localized: "Done", bundle: LanguageManager.appBundle)) { dismiss() }
        }
    }

    @ViewBuilder
    private var zoomedChart: some View {
        if let binding = Binding($zoom) {
            chart().zoomableDateAxis(binding, selected: $selected)
        } else {
            chart()
        }
    }
}

/// The ranges the chart spans more than, then All; the one on screen is marked.
struct ChartRangeButtons: View {
    let zoom: DateChartZoom
    let choose: (DateChartZoom) -> Void

    private static let ranges: [(days: Double, components: DateComponents)] = [
        (7, DateComponents(weekOfMonth: 1)), (30, DateComponents(month: 1)), (91, DateComponents(month: 3)),
        (182, DateComponents(month: 6)), (365, DateComponents(year: 1))
    ]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Self.ranges.filter { $0.days * 86_400 < zoom.span.duration }, id: \.days, content: rangeChip)
            chip(String(localized: "All", bundle: LanguageManager.appBundle), isOn: !zoom.isZoomed) { choose(zoom.showingAll()) }
            Spacer(minLength: 0)
        }
    }

    private func rangeChip(_ range: (days: Double, components: DateComponents)) -> some View {
        chip(Self.label(range.components), isOn: isShowing(days: range.days)) { choose(zoom.showingLast(days: range.days)) }
    }

    private func isShowing(days: Double) -> Bool {
        zoom.window.end == zoom.span.end && abs(zoom.window.duration - days * 86_400) < 1
    }

    /// "1w", "6mo", "1y" in the app's language.
    private static func label(_ components: DateComponents) -> String {
        let formatter = DateComponentsFormatter()
        var calendar = Calendar.current
        calendar.locale = LanguageManager.appLocale
        formatter.calendar = calendar
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = [.weekOfMonth, .month, .year]
        return formatter.string(from: components) ?? ""
    }

    private func chip(_ label: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: label)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(Capsule().fill(isOn ? AppTheme.primary.opacity(0.18) : AppTheme.cardBackground))
                .foregroundStyle(isOn ? AppTheme.primary : AppTheme.textSecondary)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}

/// One point of a chart as the full-screen view reads it out: its date and
/// its value, already worded by the chart that owns it.
struct ChartReading: Equatable {
    let date: Date
    let text: String
    /// Every value the chart draws on this date, for fitting the y axis.
    var values: [Double] = []

    /// The values of the readings inside `window` (all of them when nil),
    /// with a tenth of their spread, or at least 1, above and below. Nil
    /// when none carry a value.
    static func valueRange(_ readings: [ChartReading], in window: DateInterval?) -> ClosedRange<Double>? {
        let shown = readings.filter { reading in window.map { $0.contains(reading.date) } ?? true }
        let values = shown.flatMap(\.values).filter(\.isFinite)
        guard let low = values.min(), let high = values.max() else { return nil }
        let pad = max((high - low) * 0.1, 1)
        return (low - pad) ... (high + pad)
    }

    /// A plain value, to two decimals at most, in the app's language.
    static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0 ... 2)).locale(LanguageManager.appLocale))
    }

    static func nearest(to date: Date, in readings: [ChartReading]) -> ChartReading? {
        readings.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }
}

/// The reading under a press and hold, or a line that keeps its place.
struct ChartReadingPill: View {
    let reading: ChartReading?

    var body: some View {
        HStack(spacing: 8) {
            if let reading {
                Text(verbatim: reading.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().locale(LanguageManager.appLocale)))
                    .foregroundStyle(AppTheme.textSecondary)
                Text(verbatim: reading.text)
                    .fontWeight(.semibold)
                    .foregroundStyle(AppTheme.textPrimary)
            } else {
                Text(verbatim: " ")
            }
        }
        .font(.subheadline.monospacedDigit())
        .lineLimit(2)
        .accessibilityElement(children: .combine)
    }
}

/// A vertical line at the reading under a press and hold. Drawn over the
/// plot without taking touches, so the chart still scrolls under it.
struct ChartSelectionRule: View {
    let proxy: ChartProxy
    let date: Date?

    var body: some View {
        GeometryReader { geo in
            if let date, let plot = proxy.plotFrame, let x = proxy.position(forX: date) {
                let frame = geo[plot]
                Rectangle()
                    .fill(AppTheme.textPrimary.opacity(0.4))
                    .frame(width: 1, height: frame.height)
                    .position(x: frame.minX + x, y: frame.midY)
            }
        }
        .allowsHitTesting(false)
    }
}

/// One entry of a chart's key: how a mark looks and what it means.
struct ChartLegendItem: Hashable {
    enum Mark: Hashable { case dot, line, dashedLine, band }
    let mark: Mark
    let color: Color
    let label: String
}

/// The key under the full-screen chart, so every dot colour, line and
/// shaded area is named.
struct ChartLegend: View {
    let items: [ChartLegendItem]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(items, id: \.self, content: row)
        }
        .font(.caption)
        .foregroundStyle(AppTheme.textSecondary)
    }

    private func row(_ item: ChartLegendItem) -> some View {
        HStack(spacing: 6) {
            swatch(item).frame(width: 18, height: 10)
            Text(verbatim: item.label).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func swatch(_ item: ChartLegendItem) -> some View {
        switch item.mark {
        case .dot: Circle().fill(item.color).frame(width: 8, height: 8)
        case .line: Capsule().fill(item.color).frame(height: 3)
        case .dashedLine: Capsule().stroke(item.color, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3])).frame(height: 1.5)
        case .band: RoundedRectangle(cornerRadius: 2).fill(item.color.opacity(0.3))
        }
    }
}

/// The trend's name, large, and the dates on screen.
struct ChartScreenHeader: View {
    let title: String
    let shown: DateInterval?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title).font(.title2.weight(.bold)).foregroundStyle(AppTheme.textPrimary)
            if let shown {
                Text(verbatim: (shown.start ..< shown.end).formatted(.interval.month(.abbreviated).day().year().locale(LanguageManager.appLocale)))
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// Tap, or Expand, to open this trend chart full screen. `expanded`
    /// draws the chart again, without a fixed height or a scrub of its own,
    /// for the big view; `readings` are what a tap there reads out and what
    /// the y axis fits; `legend` names every mark.
    func expandableChart(
        title: String, readings: [ChartReading], legend: [ChartLegendItem], @ViewBuilder expanded: @escaping () -> some View
    ) -> some View {
        modifier(ExpandableChart(title: title, readings: readings, legend: legend, expanded: expanded))
    }
}

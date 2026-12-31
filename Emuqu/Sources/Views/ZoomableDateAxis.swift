import Charts
import SwiftUI

/// Pinch a date chart to zoom in around the fingers, drag to move along it,
/// tap a point to read it, or press and hold, then drag, to read along it. The chart shows exactly the
/// window `DateChartZoom` holds, as its x domain, so nothing else moves it:
/// the chart's own scrolling is not used, because changing what it shows
/// makes it move its scroll position by itself. Every gesture is read
/// through the chart (`chartGesture`), so a finger's place is a date.
struct ZoomableDateAxis: ViewModifier {
    @Binding var zoom: DateChartZoom
    /// The date a press and hold, then a drag, last chose.
    @Binding var selected: Date?
    /// The window when the pinch or the drag began, so each step of it
    /// works from there.
    @State private var pinchBase: DateInterval?
    @State private var dragBase: DateInterval?

    func body(content: Content) -> some View {
        content
            .chartXScale(domain: zoom.window.start ... zoom.window.end)
            .chartPlotStyle { $0.clipped() }
            .environment(\.chartDateWindow, zoom.window)
            .chartXAxis { dayAxis }
            .chartGesture { proxy in gestures(proxy) }
    }

    /// The pinch and a tap, which reads a point, alongside a press and hold,
    /// which reads along the chart, before a drag, which moves it. The tap
    /// is not made to wait for the hold to fail, which it never would in time.
    private func gestures(_ proxy: ChartProxy) -> some Gesture {
        SimultaneousGesture(
            SimultaneousGesture(pinch(proxy), readPoint(proxy)),
            ExclusiveGesture(readValue(proxy), drag(proxy))
        )
    }

    private func readPoint(_ proxy: ChartProxy) -> some Gesture {
        SpatialTapGesture()
            .onEnded { value in
                guard let date: Date = proxy.value(atX: value.location.x) else { return }
                selected = date
            }
    }

    private func pinch(_ proxy: ChartProxy) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let base = pinchBase ?? zoom.window
                pinchBase = base
                let pinned: Date? = proxy.value(atX: value.startLocation.x)
                zoom = zoom.pinched(value.magnification, from: base, anchor: Self.share(of: pinned, in: base))
            }
            .onEnded { _ in pinchBase = nil }
    }

    /// Where `date` falls across `window`, 0 at its start and 1 at its end;
    /// the middle when the chart could not say which date was under the fingers.
    static func share(of date: Date?, in window: DateInterval) -> Double {
        guard let date, window.duration > 0 else { return 0.5 }
        return date.timeIntervalSince(window.start) / window.duration
    }

    private func drag(_ proxy: ChartProxy) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard pinchBase == nil, proxy.plotSize.width > 0 else { return }
                let base = dragBase ?? zoom.window
                dragBase = base
                let shift = -Double(value.translation.width / proxy.plotSize.width) * base.duration
                zoom = zoom.scrolled(toStart: base.start.addingTimeInterval(shift))
            }
            .onEnded { _ in dragBase = nil }
    }

    private func readValue(_ proxy: ChartProxy) -> some Gesture {
        LongPressGesture(minimumDuration: 0.3)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                guard case let .second(true, drag?) = value, let date: Date = proxy.value(atX: drag.location.x) else { return }
                selected = date
            }
    }

    /// Days, not hours: a trend has a value a day at most, so the axis
    /// names days at every zoom, about four across the window.
    private var dayAxis: some AxisContent {
        AxisMarks(values: .stride(by: .day, count: Self.dayStride(window: zoom.window.duration))) { _ in
            AxisGridLine()
            AxisTick()
            AxisValueLabel(format: .dateTime.month(.abbreviated).day())
        }
    }

    static func dayStride(window: TimeInterval) -> Int {
        max(1, Int((window / 86_400 / 4).rounded()))
    }
}

extension View {
    /// Pinch to zoom, drag to pan and press and hold to read a chart whose
    /// x axis is dates.
    func zoomableDateAxis(_ zoom: Binding<DateChartZoom>, selected: Binding<Date?>) -> some View {
        modifier(ZoomableDateAxis(zoom: zoom, selected: selected))
    }
}

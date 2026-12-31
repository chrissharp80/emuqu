import Foundation

/// The stretch of a date chart on screen: the whole span of its data, or a
/// shorter window a range button, a pinch or a drag chose. Pure, so the
/// window's rules are tested without a chart.
struct DateChartZoom: Equatable {
    /// The first to the last date the chart holds.
    let span: DateInterval
    /// The part on screen; the whole span until something narrows it.
    private(set) var window: DateInterval

    /// No window is narrower than this, or the span when that is shorter: a
    /// pinch past it stops there.
    static let shortestWindow: TimeInterval = 2 * 86_400

    init(span: DateInterval) {
        self.span = span
        window = span
    }

    /// The span of `dates`, or nil when there are too few days to zoom into.
    init?(dates: [Date]) {
        guard let first = dates.min(), let last = dates.max() else { return nil }
        let span = DateInterval(start: first, end: last)
        guard span.duration > Self.shortestWindow else { return nil }
        self.init(span: span)
    }

    var isZoomed: Bool { window.duration < span.duration }

    /// `base` narrowed `magnification` times (above 1 zooms in), keeping the
    /// date under the fingers where it was: `anchor` is that point's place
    /// across the window, 0 at its start and 1 at its end. Held inside the
    /// span and no narrower than `shortestWindow`.
    func pinched(_ magnification: Double, from base: DateInterval, anchor: Double = 0.5) -> DateChartZoom {
        guard magnification > 0 else { return self }
        let length = min(span.duration, max(Self.shortestWindow, base.duration / magnification))
        let share = min(1, max(0, anchor))
        let pinned = base.start.addingTimeInterval(base.duration * share)
        return moved(to: pinned.addingTimeInterval(-length * share), length: length)
    }

    /// The last `days` of the span, or all of it when it is shorter.
    func showingLast(days: Double) -> DateChartZoom {
        let length = min(span.duration, max(Self.shortestWindow, days * 86_400))
        return moved(to: span.end.addingTimeInterval(-length), length: length)
    }

    /// The window slid so it starts at `start`, held inside the span.
    func scrolled(toStart start: Date) -> DateChartZoom {
        moved(to: start, length: window.duration)
    }

    /// The whole span again.
    func showingAll() -> DateChartZoom {
        DateChartZoom(span: span)
    }

    private func moved(to start: Date, length: TimeInterval) -> DateChartZoom {
        let latestStart = span.end.addingTimeInterval(-length)
        let heldStart = min(max(start, span.start), latestStart)
        var copy = self
        copy.window = DateInterval(start: heldStart, duration: length)
        return copy
    }
}

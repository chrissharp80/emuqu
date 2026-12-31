import CoreLocation
import Foundation
import MapKit
import UIKit

// MARK: - Workout PDF charts and map
//
// The alpha-1 timeline, the HR trace with its zone bands, and the route
// snapshot with its alpha-1-coloured polyline: a self-contained half of the
// workout report's drawing.
//
// Members are internal rather than private because Swift's `private` does
// not reach across files; same convention as PDFReportGenerator's section files.

extension WorkoutPDFRenderer {
    /// The route snapshot and every track point projected into its image
    /// coordinates by the snapshot that drew the tiles. Sendable: it crosses
    /// MapKit's completion handler.
    struct RouteMapImage: Sendable {
        let image: UIImage
        let track: [CGPoint]
    }

    /// Raster size of the route snapshot. The page draws it at this aspect
    /// ratio, so the tiles are never stretched.
    static let routeMapSize = CGSize(width: 540, height: 320)

    /// Axis domain plus the two projection closures for the α1 chart. A struct
    /// rather than a 4-tuple — SwiftLint caps tuples at three, and these are
    /// read by name anyway.
    struct Alpha1ChartScales {
        let minY: Double
        let maxY: Double
        let px: (Double) -> CGFloat
        let py: (Double) -> CGFloat
    }

    /// A curve's points and the indices that begin a new run after a hole
    /// (`SeriesRuns`), where the stroke lifts instead of bridging it.
    struct CurvePoints {
        var points: [(Double, Double)] = []
        var runStarts: Set<Int> = []
    }

    /// `raw` (seconds, value) cut into runs at every hole wider than
    /// `SeriesRuns.workoutMaxGapMinutes`, each bucket-averaged on its own
    /// (so no average spans a hole) to its share of `maxPDFPoints`.
    static func downsampledRuns(_ raw: [(Double, Double)]) -> CurvePoints {
        let runs = SeriesRuns.runs(of: raw.map(\.0), maxGap: SeriesRuns.workoutMaxGapMinutes * 60)
        let ranges = TrackSegments.ranges(count: raw.count, starts: raw.indices.dropFirst().filter { runs[$0] != runs[$0 - 1] })
        var curve = CurvePoints()
        for range in ranges {
            let target = max(5, maxPDFPoints * range.count / max(1, raw.count))
            if !curve.points.isEmpty { curve.runStarts.insert(curve.points.count) }
            curve.points += downsample(Array(raw[range]), target: target)
        }
        return curve
    }

    func drawHRChart(in rect: CGRect, samples: [WorkoutSample]) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        fillChartFrame(rect)
        let curve = Self.hrChartPoints(samples)
        let points = curve.points
        guard points.count >= 2 else { return }
        // The domain follows the trace itself, so a peak above HRmax still
        // sits inside the plot.
        let minY = max(40.0, (points.map(\.1).min() ?? 60) - 10)
        let maxY = max(minY + 20, (points.map(\.1).max() ?? 150) + 10)
        let (minX, maxX) = (0.0, points.map(\.0).max() ?? 1.0)
        let plot = rect.inset(by: UIEdgeInsets(top: 10, left: 30, bottom: 22, right: 30))
        func px(_ x: Double) -> CGFloat { plot.minX + CGFloat((x - minX) / max(1, maxX - minX)) * plot.width }
        func py(_ y: Double) -> CGFloat { plot.maxY - CGFloat((y - minY) / max(1, maxY - minY)) * plot.height }
        ctx.saveGState()
        ctx.clip(to: plot)
        drawHRZoneBands(plot: plot, minY: minY, maxY: maxY, py: py)
        drawHRCurve(ctx: ctx, curve: curve, px: px, py: py)
        ctx.restoreGState()
        drawHRYAxisTicks(plot: plot, minY: minY, maxY: maxY, py: py)
        drawMinuteTicks(plot: plot, maxSeconds: maxX, px: px)
    }
    /// (seconds, bpm) for every sample with a heart rate, bucket-averaged
    /// down to at most about `maxPDFPoints`, in runs (`downsampledRuns`).
    private static func hrChartPoints(_ samples: [WorkoutSample]) -> CurvePoints {
        let raw: [(Double, Double)] = samples.compactMap { s in
            guard let hr = s.heartRate else { return nil }
            return (Double(s.offsetSec), Double(hr))
        }
        return downsampledRuns(raw)
    }

    /// Zone bands (fractions of max HR) behind the trace, so a reader can see
    /// which zone the line is sitting in without reading the axis. A zone
    /// wholly outside the plotted range is skipped; the rest are clamped to it.
    func drawHRZoneBands(plot: CGRect, minY: Double, maxY: Double, py: (Double) -> CGFloat) {
        // Zone bands
        let zones: [(lo: Double, hi: Double, color: UIColor)] = [
            (Double(report.userMaxHR) * 0.50, Double(report.userMaxHR) * 0.60, UIColor(red: 0.40, green: 0.80, blue: 0.55, alpha: 0.10)),
            (Double(report.userMaxHR) * 0.60, Double(report.userMaxHR) * 0.70, UIColor(red: 0.55, green: 0.85, blue: 0.45, alpha: 0.12)),
            (Double(report.userMaxHR) * 0.70, Double(report.userMaxHR) * 0.80, UIColor(red: 0.95, green: 0.80, blue: 0.30, alpha: 0.14)),
            (Double(report.userMaxHR) * 0.80, Double(report.userMaxHR) * 0.90, UIColor(red: 0.95, green: 0.55, blue: 0.25, alpha: 0.16)),
            // Z5 is open-ended, as the zone table and the zone seconds count it.
            (Double(report.userMaxHR) * 0.90, .greatestFiniteMagnitude, UIColor(red: 0.90, green: 0.35, blue: 0.35, alpha: 0.18))
        ]
        for z in zones where z.hi > minY && z.lo < maxY {
            let yLo = py(max(minY, z.lo))
            let yHi = py(min(maxY, z.hi))
            let bandRect = CGRect(x: plot.minX, y: yHi, width: plot.width, height: yLo - yHi)
            z.color.setFill()
            UIBezierPath(rect: bandRect).fill()
        }
    }
    func drawHRCurve(ctx: CGContext, curve: CurvePoints, px: (Double) -> CGFloat, py: (Double) -> CGFloat) {
        // HR curve
        ctx.setStrokeColor(report.config.primary.cgColor)
        ctx.setLineWidth(2.0)
        Self.curvePath(curve, px: px, py: py).stroke()
    }

    /// The curve as one path, lifted at each run start so no line crosses
    /// a hole.
    static func curvePath(_ curve: CurvePoints, px: (Double) -> CGFloat, py: (Double) -> CGFloat) -> UIBezierPath {
        let path = UIBezierPath()
        for (i, pt) in curve.points.enumerated() {
            let cgp = CGPoint(x: px(pt.0), y: py(pt.1))
            if i == 0 || curve.runStarts.contains(i) { path.move(to: cgp) } else { path.addLine(to: cgp) }
        }
        return path
    }
    func drawHRYAxisTicks(plot: CGRect, minY: Double, maxY: Double, py: (Double) -> CGFloat) {
        // Y axis ticks
        for t in Self.hrAxisTicks(minY: minY, maxY: maxY) {
            drawText("\(Int(t))", at: CGPoint(x: plot.minX - 22, y: py(t) - 5), font: report.config.captionFont, color: report.config.textTertiary)
        }
    }
    /// Every 25 bpm inside the plotted range: a tick below `minY` would be
    /// drawn under the chart, on the heading that follows it.
    static func hrAxisTicks(minY: Double, maxY: Double) -> [Double] {
        let step = 25.0
        let first = (minY / step).rounded(.up) * step
        guard first <= maxY else { return [] }
        return Array(stride(from: first, through: maxY, by: step))
    }

    /// Whole-minute marks along a time axis that starts at 0 s, at the
    /// smallest of 1, 2, 5, 10, 15, 20, 30 or 60 minutes that gives at most
    /// `maxMinuteTicks` of them.
    static func minuteTicks(maxSeconds: Double) -> [Double] {
        let steps = [1.0, 2, 5, 10, 15, 20, 30, 60]
        let minutes = max(0, maxSeconds) / 60
        let step = steps.first { (minutes / $0).rounded(.down) + 1 <= Double(maxMinuteTicks) } ?? 60
        return Array(stride(from: 0, through: minutes, by: step)).map { $0 * 60 }
    }

    /// The most minute marks a time axis carries before they crowd.
    static let maxMinuteTicks = 8

    /// Minute labels under a time axis.
    func drawMinuteTicks(plot: CGRect, maxSeconds: Double, px: (Double) -> CGFloat) {
        for seconds in Self.minuteTicks(maxSeconds: maxSeconds) {
            drawText("\(Int(seconds / 60))", at: CGPoint(x: px(seconds) - 4, y: plot.maxY + 3), font: report.config.captionFont, color: report.config.textTertiary)
        }
    }

    /// Panel background plus its hairline border — the same frame every chart
    /// on these pages draws before plotting anything.
    func fillChartFrame(_ rect: CGRect) {
        UIColor(white: 0.98, alpha: 1.0).setFill()
        UIBezierPath(rect: rect).fill()
        report.config.divider.setStroke()
        UIBezierPath(rect: rect).stroke()
    }
    /// α1 timeline drawn directly into the PDF context. Downsamples the
    /// raw ~1 Hz series to at most `maxPDFPoints` (250) samples — a 63-min
    /// walk generates ~3 700 α1 readings, but on a printed A4/US-Letter chart
    /// no reader can tell more points apart. Bucket-averaging is much faster
    /// to draw and indistinguishable visually.
    func drawAlpha1Chart(in rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let curve = alpha1ChartPoints()
        let points = curve.points
        guard points.count >= 2 else {
            drawText(String(localized: "No α1 data available.", bundle: LanguageManager.appBundle), at: rect.origin, font: report.config.captionFont, color: report.config.textTertiary)
            return
        }
        fillChartFrame(rect)
        let plot = rect.insetBy(dx: 40, dy: 24)
        let scales = alpha1ChartScales(points: points, plot: plot)
        let (minY, maxY, px, py) = (scales.minY, scales.maxY, scales.px, scales.py)
        drawAlpha1Grid(ctx: ctx, plot: plot, minY: minY, maxY: maxY, py: py)
        drawAlpha1Thresholds(ctx: ctx, plot: plot, py: py)
        strokeAlpha1Curve(ctx: ctx, curve: curve, px: px, py: py)
        drawMinuteTicks(plot: plot, maxSeconds: points.map(\.0).max() ?? 0, px: px)
        drawText(String(localized: "Minutes from start", bundle: LanguageManager.appBundle), at: CGPoint(x: plot.midX - 40, y: plot.maxY + 13), font: report.config.captionFont, color: report.config.textTertiary)
    }
    /// α1 series, bucket-averaged down to at most about `maxPDFPoints`, in
    /// runs (`downsampledRuns`): a stretch whose α1 was cleared stays open.
    func alpha1ChartPoints() -> CurvePoints {
        let samples = report.session.workoutMetadata?.samples ?? []
        let raw: [(Double, Double)] = samples.compactMap { s in
            guard let a = s.alpha1 else { return nil }
            return (Double(s.offsetSec), a)
        }
        return Self.downsampledRuns(raw)
    }
    /// Axis domain and the two projection closures. α1 is clamped to a
    /// 0.3–1.3 minimum window so a flat report.session still shows the thresholds.
    func alpha1ChartScales(
        points: [(Double, Double)],
        plot: CGRect
    ) -> Alpha1ChartScales {
        let minX = 0.0
        let maxX = points.map(\.0).max() ?? 1.0
        let minY = min(0.3, (points.map(\.1).min() ?? 0.5) - 0.1)
        let maxY = max(1.3, (points.map(\.1).max() ?? 1.0) + 0.15)
        let xRange = max(1, maxX - minX)
        let yRange = max(0.1, maxY - minY)
        return Alpha1ChartScales(
            minY: minY, maxY: maxY,
            px: { plot.minX + CGFloat(($0 - minX) / xRange) * plot.width },
            py: { plot.maxY - CGFloat(($0 - minY) / yRange) * plot.height }
        )
    }
    /// Horizontal grid at the α1 values a reader actually looks for.
    func drawAlpha1Grid(ctx: CGContext, plot: CGRect, minY: Double, maxY: Double, py: (Double) -> CGFloat) {
        // Y-axis grid lines at 0.5 / 0.75 / 1.0 / 1.5
        let gridYs: [Double] = [0.5, 0.75, 1.0, 1.5].filter { $0 >= minY && $0 <= maxY }
        for gy in gridYs {
            ctx.setStrokeColor(report.config.divider.cgColor)
            ctx.setLineWidth(0.5)
            ctx.move(to: CGPoint(x: plot.minX, y: py(gy)))
            ctx.addLine(to: CGPoint(x: plot.maxX, y: py(gy)))
            ctx.strokePath()
            drawText(String(format: "%.2f", locale: LanguageManager.appLocale, gy), at: CGPoint(x: plot.minX - 32, y: py(gy) - 5), font: report.config.captionFont, color: report.config.textTertiary)
        }
    }
    /// The AT1 and AT2 dashed reference lines, with their labels.
    func drawAlpha1Thresholds(ctx: CGContext, plot: CGRect, py: (Double) -> CGFloat) {
        let at1 = HRVConstants.DFA.alpha1AerobicThreshold
        let at2 = HRVConstants.DFA.alpha1AnaerobicThreshold
        // AT1 line
        ctx.setStrokeColor(report.config.sage.cgColor)
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.move(to: CGPoint(x: plot.minX, y: py(at1)))
        ctx.addLine(to: CGPoint(x: plot.maxX, y: py(at1)))
        ctx.strokePath()
        drawText(String(localized: "AT1 · aerobic threshold", bundle: LanguageManager.appBundle), at: CGPoint(x: plot.minX + 4, y: py(at1) - 12), font: report.config.captionFont, color: report.config.sage)

        // AT2 line
        ctx.setStrokeColor(UIColor.orange.cgColor)
        ctx.move(to: CGPoint(x: plot.minX, y: py(at2)))
        ctx.addLine(to: CGPoint(x: plot.maxX, y: py(at2)))
        ctx.strokePath()
        drawText(String(localized: "AT2 · anaerobic threshold", bundle: LanguageManager.appBundle), at: CGPoint(x: plot.minX + 4, y: py(at2) - 12), font: report.config.captionFont, color: .orange)
        ctx.setLineDash(phase: 0, lengths: [])
    }
    func strokeAlpha1Curve(ctx: CGContext, curve: CurvePoints, px: (Double) -> CGFloat, py: (Double) -> CGFloat) {
        // α1 curve
        ctx.setStrokeColor(report.config.dustyRose.cgColor)
        ctx.setLineWidth(2.0)
        Self.curvePath(curve, px: px, py: py).stroke()
    }
    /// Overlay the GPS polyline onto the map image rect, segment-coloured by
    /// α1 band. Draws in the current graphics context (caller has already
    /// placed `map.image` into `rect`). Each track point was projected by the
    /// snapshot itself, so the line lands on the tiles whatever region MapKit
    /// settled on; this only scales image coordinates into `rect`. A
    /// segment takes the α1 of its fix's pause-excluded second, the clock the
    /// samples are recorded on. No step is drawn across a join between
    /// recorded segments (`WorkoutMetadata.gpsSegmentStarts`).
    func drawColouredPolyline(_ map: RouteMapImage, in rect: CGRect) {
        guard report.track.count >= 2, map.track.count == report.track.count,
              map.image.size.width > 0, map.image.size.height > 0,
              let cg = UIGraphicsGetCurrentContext() else { return }
        let sx = rect.width / map.image.size.width, sy = rect.height / map.image.size.height
        func point(_ i: Int) -> CGPoint {
            CGPoint(x: rect.minX + map.track[i].x * sx, y: rect.minY + map.track[i].y * sy)
        }
        let band = alphaBandLookup()
        let offsets = TrackSampleAlignment.activeOffsets(of: report.track, session: report.session)
        let starts = Set(report.session.workoutMetadata?.gpsSegmentStarts(count: report.track.count) ?? [])
        cg.setLineWidth(3.0)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        // empty-range-ok: the guard above requires report.track.count >= 2.
        for i in 1 ..< report.track.count where !starts.contains(i) {
            cg.setStrokeColor(band(offsets[i] ?? activeSecond(of: report.track[i])).withAlphaComponent(0.95).cgColor)
            cg.move(to: point(i - 1))
            cg.addLine(to: point(i))
            cg.strokePath()
        }
    }
    /// The pause-excluded second of a fix from its own time, for a fix
    /// `TrackSampleAlignment` cannot place: fix times are on the wall clock
    /// (`WorkoutMetadata.activeOffset`), and without metadata the two clocks
    /// agree.
    func activeSecond(of fix: CLLocation) -> Int {
        let wallSeconds = fix.timestamp.timeIntervalSince(report.session.startDate)
        return report.session.workoutMetadata?.activeOffset(forWallClockSeconds: wallSeconds) ?? Int(wallSeconds.rounded())
    }

    /// Nearest-preceding α1 sample for a given offset, mapped to its band
    /// colour. Grey when no sample precedes the point.
    func alphaBandLookup() -> (Int) -> UIColor {
        // α1 lookup keyed by sample offset.
        let samples = report.session.workoutMetadata?.samples ?? []
        let alphaByOffset: [Int: Double] = samples.reduce(into: [:]) { acc, s in
            if let a = s.alpha1 { acc[s.offsetSec] = a }
        }
        let sortedOffsets = alphaByOffset.keys.sorted()
        let fallback = report.config.textTertiary
        let sage = report.config.sage
        return { offsetSec in
            guard let a = Self.nearestPreceding(offsetSec, in: sortedOffsets, values: alphaByOffset) else {
                return fallback
            }
            return Self.bandColor(a, sage: sage)
        }
    }

    private static func nearestPreceding(_ offsetSec: Int, in sortedOffsets: [Int], values: [Int: Double]) -> Double? {
        var nearest: Double?
        for off in sortedOffsets {
            guard off <= offsetSec else { break }
            nearest = values[off]
        }
        return nearest
    }

    /// At or above the aerobic threshold (sage), at or above the anaerobic
    /// threshold (yellow), below that anaerobic — the `HRVConstants.DFA`
    /// edges `alpha1Stats` bands by.
    private static func bandColor(_ alpha1: Double, sage: UIColor) -> UIColor {
        if alpha1 >= HRVConstants.DFA.alpha1AerobicThreshold { return sage }
        if alpha1 >= HRVConstants.DFA.alpha1AnaerobicThreshold { return .systemYellow }
        return .orange
    }
    /// Render an MKMapSnapshot for the report.track area. Returns nil when there's
    /// no report.track to snapshot.
    ///
    /// Rendered at scale 1.0 and half size: at the PDF's print density these
    /// pixels get resampled anyway, and tile rendering dominates the
    /// generator's latency (~1.5 s at scale 2.0 and full size, under ~300 ms
    /// like this on a typical walk's bounding box) with no visible quality
    /// loss in the printed output.
    func renderMapSnapshot() async -> RouteMapImage? {
        guard let options = mapSnapshotOptions() else { return nil }
        let coords = report.track.map(\.coordinate)
        do {
            let snapshot = try await MKMapSnapshotter(options: options).start()
            return RouteMapImage(image: snapshot.image, track: coords.map { snapshot.point(for: $0) })
        } catch {
            Self.logSnapshotFailure(error)
            return nil
        }
    }

    /// A failed snapshot drops the Effort & Terrain page; the warning puts it
    /// under Troubleshooting > Recent Problems rather than nowhere.
    private static func logSnapshotFailure(_ error: Error) {
        debugLog("[WorkoutPDF] Map snapshot failed, Effort & Terrain page omitted: \(error.localizedDescription)", level: .warning)
    }

    /// Region and raster size for the snapshot; nil when there is no report.track.
    func mapSnapshotOptions() -> MKMapSnapshotter.Options? {
        guard !report.track.isEmpty else { return nil }
        let coords = report.track.map(\.coordinate)
        let lats = coords.map(\.latitude), lons = coords.map(\.longitude)
        guard let minLat = lats.min(), let maxLat = lats.max(),
              let minLon = lons.min(), let maxLon = lons.max() else { return nil }
        let center = CLLocationCoordinate2D(
            latitude: (minLat + maxLat) / 2,
            longitude: (minLon + maxLon) / 2
        )
        let latDelta = max((maxLat - minLat) * 1.4, 0.003)
        let lonDelta = max((maxLon - minLon) * 1.4, 0.003)
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(
            center: center,
            span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lonDelta)
        )
        options.size = Self.routeMapSize
        options.scale = 1.0
        options.mapType = .standard
        return options
    }
}

extension WorkoutPDFRenderer {
    /// Cap per-chart point count on the printed page. 250 points is more
    /// than the human eye can resolve on a Letter-size chart width, and
    /// keeps the path-build fast with no visible quality difference. 250 × 5 charts = 1 250 total
    /// line segments, well within CoreGraphics's sub-frame budget.
    static let maxPDFPoints = 250

    /// Bucket-average a long (x, y) series down to at most `target`
    /// points. Preserves the shape of the curve — each output bucket
    /// is the time-midpoint + mean-value of the source samples that
    /// landed in it. A 3 700-point α1 series on a 63-min walk comes out
    /// to `maxPDFPoints` (250) points here, drawing far faster and visually
    /// identical on a PDF page.
    static func downsample(_ points: [(Double, Double)], target: Int) -> [(Double, Double)] {
        guard points.count > target, target > 4 else { return points }
        let bucketSize = Double(points.count) / Double(target)
        var out: [(Double, Double)] = []
        out.reserveCapacity(target)
        for i in 0 ..< target {
            let start = Int(Double(i) * bucketSize)
            let end = min(points.count, Int(Double(i + 1) * bucketSize))
            guard end > start else { continue }
            var sumX = 0.0, sumY = 0.0
            for j in start ..< end {
                sumX += points[j].0
                sumY += points[j].1
            }
            let n = Double(end - start)
            out.append((sumX / n, sumY / n))
        }
        return out
    }
}

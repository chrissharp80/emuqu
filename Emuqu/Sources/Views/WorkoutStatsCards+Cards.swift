import Charts
import CoreLocation
import MapKit
import MessageUI
import SwiftUI

// Headline-card derived values + time-series chart cards.

extension WorkoutStatsCards {
    // MARK: - Headline-card derived values
    //
    // Pulled from the captured sample series (WorkoutMetadata.samples) with
    // fallback to aggregates. All return Strings (or nil) so the card can
    // conditionally show rows without null-check noise inline.

    /// Un-paused time; see `WorkoutActiveTime`.
    var activeDuration: TimeInterval? {
        WorkoutActiveTime.seconds(metadata: session.workoutMetadata, wallClock: session.duration)
    }

    /// H:MM:SS, or M:SS under an hour (`formatMMSS`).
    func formatDuration(sec: Int) -> String {
        let h = sec / 3600, m = (sec % 3600) / 60, s = sec % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return formatMMSS(sec)
    }

    /// The active (un-paused) duration as `formatDuration` writes it; nil
    /// without a duration. For the summary hero, so it shows the time the
    /// recorder's clock ran rather than wall clock including pauses.
    var activeDurationDisplay: String? {
        activeDuration.map { formatDuration(sec: Int($0)) }
    }

    var avgPaceDisplay: String? {
        // Overall avg = active time / distance. More meaningful than averaging
        // per-sample pace (which can be skewed by stationary periods); paused
        // time is left out, as the recorder's clock leaves it out.
        guard let distance = session.workoutMetadata?.distanceMeters, distance > WorkoutFigureMinimums.paceMeters,
              let duration = activeDuration, duration > WorkoutFigureMinimums.paceSeconds
        else { return nil }
        return units.formatPace(elapsedSec: Int(duration), distanceMeters: distance)
    }

    /// Sport-appropriate speed ceiling in km/h — anything above this is
    /// implausible and almost certainly a sensor outlier. The pace chart drops
    /// samples over it, so a fast ride keeps its descents while a walk loses
    /// a GPS teleport.
    private var sportSpeedCeiling: Double {
        switch session.sport {
        case .walk, .hike, .treadmill: return 14.0    // ~8.7 mph
        case .run, .trailRun: return 28.0             // ~17 mph (elite sprint)
        case .bike, .indoorBike: return 80.0          // ~50 mph descent
        case .none: return 50.0
        default: return 50.0
        }
    }

    var peakHRDisplay: String? {
        guard let samples = session.workoutMetadata?.samples,
              let peak = samples.compactMap({ $0.heartRate }).max()
        else { return nil }
        return String(localized: "\(peak) bpm", bundle: LanguageManager.appBundle)
    }

    var avgCadenceDisplay: String? {
        guard let samples = session.workoutMetadata?.samples else { return nil }
        let values = samples.compactMap { $0.cadenceStepsPerMin }.filter { $0 > 0 }
        guard !values.isEmpty else { return nil }
        let avg = values.reduce(0, +) / Double(values.count)
        return String(localized: "\(Int(avg.rounded())) spm", bundle: LanguageManager.appBundle)
    }

    // MARK: - Time-series charts
    //
    // All three reach into `WorkoutMetadata.samples` — the per-second snapshot
    // array persisted on finalize by WorkoutRecorder.

    /// Shared X-axis upper bound. Charts' auto-scaled axis ends on
    /// whatever tick it decides on (often 75 min on a 63 min walk, leaving
    /// dead space on the right), so we clamp to the real session duration
    /// plus a small cushion and the series always fills the plotting area.
    func chartXDomain(samples: [WorkoutSample]) -> ClosedRange<Double> {
        let maxMin = Double(samples.last?.offsetSec ?? 0) / 60.0
        return 0 ... max(1.0, maxMin)
    }

    /// Heart-rate over time with Z1–Z5 background colour bands. The bands
    /// are computed from the user's effective max HR (50-60-70-80-90 %),
    /// giving a persistent visual reference that makes "where was I?"
    /// obvious at a glance without squinting at Y-axis ticks.
    func hrChartCard(samples: [WorkoutSample]) -> some View {
        let points: [(Double, Int)] = samples.compactMap { s in
            guard let hr = s.heartRate else { return nil }
            return (Double(s.offsetSec) / 60.0, hr)
        }
        let userMax = settingsManager.settings.effectiveMaxHR
        return chartShell(title: String(localized: "Heart Rate", bundle: LanguageManager.appBundle)) {
            if points.count >= 2 {
                hrChart(points: points, samples: samples, userMax: userMax)
            } else {
                emptyChartText(String(localized: "No HR samples captured.", bundle: LanguageManager.appBundle))
            }
        }
    }

    /// One line per run of heart rate (`SeriesRuns`): a strap dropout's
    /// hole is left open rather than bridged.
    private func hrChart(points: [(Double, Int)], samples: [WorkoutSample], userMax: Int) -> some View {
        let runs = SeriesRuns.runs(of: points.map(\.0), maxGap: SeriesRuns.workoutMaxGapMinutes)
        return Chart {
            hrZoneBands(points: points, userMax: userMax)
            ForEach(Array(points.enumerated()), id: \.offset) { index, pt in
                LineMark(
                    x: .value("Minutes", pt.0),
                    y: .value("HR", pt.1),
                    series: .value("Run", runs[index])
                )
                .foregroundStyle(AppTheme.fitnessAccent)
                .interpolationMethod(.monotone)
            }
        }
        .chartYAxis { Self.leadingGridAxis }
        .chartYScale(domain: hrChartDomain(points: points.map(\.1), userMax: userMax))
        .chartXScale(domain: chartXDomain(samples: samples))
        .frame(height: 150)
        .summaryChartAccessibility(String(localized: "Heart Rate", bundle: LanguageManager.appBundle))
    }

    /// Zone backgrounds, clamped to the Y domain so a walk that never touched
    /// Z5 still lays its Z5 band down where it WOULD be, for spatial
    /// consistency across sessions.
    private func hrZoneBands(points: [(Double, Int)], userMax: Int) -> some ChartContent {
        ForEach(Array(Self.hrZones(userMax: userMax).enumerated()), id: \.offset) { _, z in
            RectangleMark(
                xStart: .value("t0", points.first?.0 ?? 0),
                xEnd: .value("t1", points.last?.0 ?? 0),
                yStart: .value("lo", z.lo),
                yEnd: .value("hi", z.hi)
            )
            .foregroundStyle(z.color)
        }
    }

    /// Each band starts at the first whole bpm the zone classifier
    /// (`HRZone.classify`, by fraction of max HR) puts in that zone, the
    /// fraction of max rounded up (less a float tolerance, so 0.6 x 150 is
    /// 90, not 91), so a heart rate drawn inside a band is in that zone.
    private static func hrZones(userMax: Int) -> [(lo: Int, hi: Int, color: Color)] {
        let edge = { (fraction: Double) in Int((Double(userMax) * fraction - 1e-9).rounded(.up)) }
        return [
            (edge(0.50), edge(0.60), Color(red: 0.40, green: 0.80, blue: 0.55).opacity(0.10)),
            (edge(0.60), edge(0.70), Color(red: 0.55, green: 0.85, blue: 0.45).opacity(0.12)),
            (edge(0.70), edge(0.80), Color(red: 0.95, green: 0.80, blue: 0.30).opacity(0.14)),
            (edge(0.80), edge(0.90), Color(red: 0.95, green: 0.55, blue: 0.25).opacity(0.16)),
            (edge(0.90), userMax + 10, Color(red: 0.90, green: 0.35, blue: 0.35).opacity(0.18))
        ]
    }

    /// Pace over time (min/km OR min/mi depending on user Units preference).
    /// The Y axis is not inverted (see `paceDomain`): faster pace plots lower.
    func paceChartCard(samples: [WorkoutSample]) -> some View {
        let points = paceChartPoints(samples: samples)
        return chartShell(title: String(localized: "Pace (\(units.paceSuffix))", bundle: LanguageManager.appBundle)) {
            paceChartBody(points: points, samples: samples, label: String(localized: "Pace (\(units.paceSuffix))", bundle: LanguageManager.appBundle))
        }
    }

    @ViewBuilder
    private func paceChartBody(points: [(Double, Double)], samples: [WorkoutSample], label: String) -> some View {
        if points.count >= 2 {
            simpleLineChart(points: points, tint: AppTheme.primary, samples: samples, height: 140, label: label)
                .chartYScale(domain: paceDomain(points: points.map(\.1)))
                .chartYAxis { Self.leadingGridAxis }
        } else {
            emptyChartText(String(localized: "Not enough movement for a pace chart.", bundle: LanguageManager.appBundle))
        }
    }

    /// Leading axis with a grid line and the default label on every mark.
    /// The one Y axis of the HR, pace and elevation charts.
    private static var leadingGridAxis: some AxisContent {
        AxisMarks(position: .leading) { _ in
            AxisGridLine()
            AxisValueLabel()
        }
    }

    /// Convert to min/km (or min/mi) and drop absurd values so one GPS
    /// jitter point doesn't flatten the chart: slower than 1 km/h, or faster
    /// than the sport's `sportSpeedCeiling`.
    private func paceChartPoints(samples: [WorkoutSample]) -> [(Double, Double)] {
        let ceiling = sportSpeedCeiling
        return samples.compactMap { s in
            guard let pace = s.paceSecPerKm, pace > 0 else { return nil }
            let kmhEquivalent = 3600.0 / pace
            guard kmhEquivalent > 1.0, kmhEquivalent < ceiling else { return nil }
            return (Double(s.offsetSec) / 60.0, units.paceDisplayMinutes(from: pace))
        }
    }

    /// One monotone line over minutes-from-start, x-scaled to the session.
    /// Shared by the pace, cadence and power cards.
    func simpleLineChart(points: [(Double, Double)], tint: Color, samples: [WorkoutSample], height: CGFloat, label: String) -> some View {
        Chart(points, id: \.0) { pt in
            LineMark(
                x: .value("Minutes", pt.0),
                y: .value("Value", pt.1)
            )
            .foregroundStyle(tint)
            .interpolationMethod(.monotone)
        }
        .chartXScale(domain: chartXDomain(samples: samples))
        .frame(height: height)
        .summaryChartAccessibility(label)
    }

    /// Power (watts) over time, from whatever filled `powerWatts`: a running
    /// foot pod (Stryd etc.), a cycling power meter or a rower. Titled
    /// "Running Power" only for on-foot sports. A 0 W reading (coasting) is
    /// plotted; a row without power is not.
    func powerChartCard(samples: [WorkoutSample]) -> some View {
        let points = Self.powerChartPoints(samples)
        return chartShell(title: powerChartTitle) {
            if points.count >= 2 {
                simpleLineChart(points: points, tint: .yellow, samples: samples, height: 140, label: powerChartTitle)
            } else {
                emptyChartText(String(localized: "No power data.", bundle: LanguageManager.appBundle))
            }
        }
    }

    /// (minutes, watts) for each row with a power reading, 0 W included.
    static func powerChartPoints(_ samples: [WorkoutSample]) -> [(Double, Double)] {
        samples.compactMap { s in
            guard let w = s.powerWatts else { return nil }
            return (Double(s.offsetSec) / 60.0, Double(w))
        }
    }

    private var powerChartTitle: String {
        switch session.sport {
        case .run, .trailRun, .treadmill, .walk, .hike:
            return String(localized: "Running Power (W)", bundle: LanguageManager.appBundle)
        case .bike, .indoorBike, .airBike, .row, .crossFit, .none:
            return String(localized: "Power", bundle: LanguageManager.appBundle)
        }
    }

    /// Cadence over time (steps / min) — foot pod if available, else pedometer.
    /// Filtered by `filterCadence`: a sport cap, then a tail-spike check of the
    /// last 15 samples against the trailing median (≥ 1.5× is dropped), which
    /// removes the stop-time spike foot pods emit without losing real data.
    func cadenceChartCard(samples: [WorkoutSample]) -> some View {
        let raw: [(Double, Double)] = samples.compactMap { s in
            guard let cad = s.cadenceStepsPerMin, cad > 0 else { return nil }
            return (Double(s.offsetSec) / 60.0, cad)
        }
        let points = filterCadence(raw, sport: session.sport ?? .walk)
        return chartShell(title: String(localized: "Cadence (spm)", bundle: LanguageManager.appBundle)) {
            if points.count >= 2 {
                simpleLineChart(points: points, tint: .purple, samples: samples, height: 140, label: String(localized: "Cadence (spm)", bundle: LanguageManager.appBundle))
            } else {
                emptyChartText(String(localized: "No cadence data.", bundle: LanguageManager.appBundle))
            }
        }
    }

    /// Sport-aware cadence filter. Two passes:
    ///   1. Physiological cap. Walking / hiking cadence above ~125 spm
    ///      is mechanically implausible (that's jogging cadence) — foot
    ///      pods sometimes emit spurious doublings. Drop any sample
    ///      over the sport's upper bound.
    ///   2. Tail-spike rejection against the trailing 30-sample median.
    ///      Checks the last ≤ 15 samples (3 is too few — multi-sample
    ///      tail artefacts slip through), ≥ 1.5× baseline
    ///      median gets dropped.
    /// A walk whose final 5-10 samples show 140 spm is case 1: foot-pod
    /// noise at stop time that a per-row threshold alone can't catch.
    func filterCadence(_ points: [(Double, Double)], sport: Sport) -> [(Double, Double)] {
        Self.truncatingTailSpike(points.filter { $0.1 <= Self.cadenceCap(for: sport) })
    }

    /// Sport-specific plausible maxima. Walk/hike cadence tops out well below
    /// the jogging floor (~150 spm), so anything over 125 on a walk is
    /// artefact. Run / trail-run cadence reaches ~210 at a sprint; the cap is
    /// 220 to leave that margin.
    private static func cadenceCap(for sport: Sport) -> Double {
        switch sport {
        case .walk, .hike: 125
        case .run, .trailRun: 220
        case .treadmill: 220
        case .bike, .indoorBike, .airBike: 140  // RPM, not spm, but same numeric ceiling
        case .row: 60                  // strokes per minute — elite race pace tops ~50
        case .crossFit: 60             // functional reps — generic indoor ceiling, like row
        }
    }

    /// Trailing-15 region checked against the median of the preceding 30
    /// samples. If any tail sample is ≥ 1.5× the baseline median, truncate
    /// from there. Fewer than 20 samples are returned as they are; from 20 on
    /// the baseline holds at least 15 values.
    private static func truncatingTailSpike(_ capped: [(Double, Double)]) -> [(Double, Double)] {
        guard capped.count >= 20 else { return capped }
        let suspectCount = min(15, capped.count / 4)
        let baselineEnd = capped.count - suspectCount
        let baselineStart = max(0, baselineEnd - 30)
        let baselineValues = Array(capped[baselineStart ..< baselineEnd]).map(\.1).sorted()
        let mid = baselineValues.count / 2
        let baselineMedian = baselineValues.count.isMultiple(of: 2)
            ? (baselineValues[mid - 1] + baselineValues[mid]) / 2
            : baselineValues[mid]
        let spikeThreshold = baselineMedian * 1.5
        for i in baselineEnd ..< capped.count where capped[i].1 >= spikeThreshold {
            return Array(capped[0 ..< i])
        }
        return capped
    }

    @ViewBuilder
    func chartShell(title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    func emptyChartText(_ msg: String) -> some View {
        Text(msg)
            .font(.caption)
            .foregroundStyle(AppTheme.textTertiary)
    }

    /// Keep the HR chart domain tight around the actual data instead of
    /// stretching to 0–userMax, otherwise a 130-bpm walk plots in the bottom
    /// 15% of the card with all the detail invisible. The top follows the
    /// highest sample, not the user's max HR: that max may be an age-formula
    /// estimate below what the heart really reached, and a capped axis drew
    /// the top of the line off the chart.
    func hrChartDomain(points: [Int], userMax: Int) -> ClosedRange<Int> {
        guard let minHR = points.min(), let maxHR = points.max() else {
            return 40 ... max(userMax, 160)
        }
        let lower = max(40, minHR - 10)
        return lower ... max(lower + 10, maxHR + 10)
    }

    func paceDomain(points: [Double]) -> ClosedRange<Double> {
        guard let minP = points.min(), let maxP = points.max() else {
            return 0 ... 20
        }
        // Pad 10% on each side so line doesn't kiss the axis.
        let pad = max(0.1, (maxP - minP) * 0.1)
        // Not inverted: pace is "min per km/mi", so lower is faster and plots
        // lower. Negating values would flip it at the cost of negative tick
        // labels.
        return max(0, minP - pad) ... (maxP + pad)
    }

    /// The x-domain ends at the last plotted point's distance, so the chart
    /// never extends into dead space past the data (the stored
    /// `distanceMeters` aggregate can run past the last GPS fix).
    var elevationCard: some View {
        let imperial = units.resolved == .imperial
        let xLabel = LocalizedUnit.symbol(imperial ? UnitLength.miles : UnitLength.kilometers)
        let yLabel = LocalizedUnit.symbol(imperial ? UnitLength.feet : UnitLength.meters)
        let points = elevationPoints(imperial: imperial)
        return chartShell(title: String(localized: "Elevation (\(yLabel))", bundle: LanguageManager.appBundle)) {
            elevationChart(points, maxX: points.last?.distance ?? 0, xLabel: xLabel, yLabel: yLabel)
        }
    }

    /// Unit-aware conversion: x (distance) and y (altitude) both follow the
    /// user's preference — imperial users get miles on x and feet on y.
    private func elevationPoints(imperial: Bool) -> [FitnessSummaryCards.ElevationPoint] {
        let distanceScale = distanceScale(imperial: imperial)
        let altitudeScale = imperial ? UnitConstants.feetPerMeter : 1.0
        let starts = session.workoutMetadata?.gpsSegmentStarts(count: track.count) ?? []
        return Self.elevationSeries(track, starts: starts).map { pt in
            FitnessSummaryCards.ElevationPoint(
                distance: (pt.distance * 1_000) * distanceScale, // convert back from km then apply
                altitude: pt.altitude * altitudeScale,
                segment: pt.segment
            )
        }
    }

    @ViewBuilder
    private func elevationChart(
        _ points: [FitnessSummaryCards.ElevationPoint],
        maxX: Double,
        xLabel: String,
        yLabel: String
    ) -> some View {
        if points.count >= 2 {
            // Indexed: standing still repeats a cumulative distance, and
            // duplicate ids confuse Charts.
            Chart(Array(points.enumerated()), id: \.offset) { _, point in
                elevationMarks(point, xLabel: xLabel, yLabel: yLabel)
            }
            .chartXScale(domain: 0 ... max(0.1, maxX))
            .chartYAxis { Self.leadingGridAxis }
            .frame(height: 140)
            .summaryChartAccessibility(String(localized: "Elevation (\(yLabel))", bundle: LanguageManager.appBundle))
        } else {
            Text(String(localized: "Not enough GPS fixes for an elevation chart.", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    /// When the HRR capture stopped (or would have): the session's end, or
    /// start + last sample offset for older sessions without an end date.
    var hrrStopDate: Date {
        session.endDate
            ?? session.workoutMetadata?.samples?.last.map { session.startDate.addingTimeInterval(Double($0.offsetSec)) }
            ?? session.startDate
    }

    /// What the HRR card shows: the workout's readings, or where this
    /// process's capture for it stands (`HRRCardState.resolve`).
    var hrrCardState: HRRCardState {
        HRRCardState.resolve(samples: hrrReadings, capture: hrrCapture)
    }

    /// Top-of-sheet "keep the strap on" banner. Renders ONLY while the
    /// HRR capture is in flight (no samples persisted yet AND we're within
    /// the capture window). Counts down so the user can see how much longer
    /// to wait; the check runs inside the 1 Hz timeline so the banner leaves
    /// on time without another redraw. A session whose window had already
    /// closed when the sheet rendered (an old or imported one) gets no
    /// timeline at all.
    @ViewBuilder
    var hrrCaptureBanner: some View {
        if session.workoutMetadata?.hrrSamples == nil,
           Date().timeIntervalSince(hrrStopDate) < Double(HRRSample.captureWindowSec) {
            let stoppedAt = hrrStopDate
            TimelineView(.periodic(from: stoppedAt, by: 1.0)) { ctx in
                hrrCountdownTick(now: ctx.date, stoppedAt: stoppedAt)
            }
        }
    }

    @ViewBuilder
    private func hrrCountdownTick(now: Date, stoppedAt: Date) -> some View {
        let remaining = HRRSample.captureWindowSec - Int(now.timeIntervalSince(stoppedAt))
        if remaining > 0 {
            hrrCountdownRow(remaining: remaining)
        }
    }

    private func hrrCountdownRow(remaining liveRemaining: Int) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "heart.text.square.fill")
                .font(.title3)
                .foregroundStyle(AppTheme.fitnessAccent)
            hrrCountdownText(remaining: liveRemaining)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(AppTheme.fitnessAccent.opacity(0.12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(AppTheme.fitnessAccent.opacity(0.4), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func hrrCountdownText(remaining: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(localized: "Keep your strap on for \(formatMMSS(remaining)) more", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Text(String(localized: "Capturing your heart rate recovery — drops at +1 min and +2 min after you stopped. Stand or sit still and let the strap finish.", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    func formatMMSS(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%d:%02d", m, s)
    }

    /// Heart-rate recovery, a card of its own rather than part of the
    /// "Physiology" group below. HRR is one of the signature
    /// numbers for post-workout autonomic recovery (12+ bpm drop in the first
    /// minute = healthy parasympathetic reactivation).
    ///
    /// Capture UX: the backing task runs for up to 120 s after Stop. Rather
    /// than an opaque spinner, the
    /// header shows a live `MM:SS remaining` countdown and the HR at Stop is
    /// rendered inline so the user can sanity-check the drop once numbers
    /// arrive. While this process's capture is running the whole card is
    /// redrawn once a second for the countdown; it leaves the capturing state
    /// when the recorder sets the capture's terminal state
    /// (`WorkoutLifecycle.hrrCaptures`), not on a timer, and the countdown is
    /// replaced by the usual summary chip.
    @ViewBuilder
    var hrrCard: some View {
        if case .capturing = hrrCardState {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                hrrCardBody(now: ctx.date)
            }
        } else {
            hrrCardBody(now: Date())
        }
    }

    private func hrrCardBody(now: Date) -> some View {
        let hrrSamples = hrrReadings
        let state = hrrCardState
        let captureFinished = state.isFinished
        return VStack(alignment: .leading, spacing: 10) {
            hrrCardHeader(
                captureFinished: captureFinished,
                captureFailed: captureFinished && (hrrSamples?.isEmpty ?? true),
                readingChip: hrrSamples.flatMap { hrrReadingChip($0) },
                now: now
            )
            hrrReferenceRow
            hrrValueRow(hrrSamples, captureFinished: captureFinished)
            hrrNarrativeBlock(hrrSamples, state: state)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
    }

    /// Morning-parity header.
    private func hrrCardHeader(
        captureFinished: Bool,
        captureFailed: Bool,
        readingChip: (text: String, color: Color)?,
        now: Date
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "heart.text.square.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.fitnessAccent)
                .accessibilityHidden(true)
            Text(String(localized: "HEART RATE RECOVERY", bundle: LanguageManager.appBundle))
                .font(.caption.weight(.bold))
                .tracking(1.2)
                .foregroundStyle(AppTheme.textTertiary)
            Spacer()
            hrrStatusChip(
                captureFinished: captureFinished,
                captureFailed: captureFailed,
                readingChip: readingChip,
                now: now
            )
        }
    }

    /// Heart rate at the moment of Stop: the last per-second sample with HR,
    /// if it falls in the final `hrAtStopWindowSec` of the recording.
    /// Cole 1999's one-minute recovery (register `hrr-12bpm-band`) is the fall
    /// from HR at the end of exercise, not from the session's peak, so the
    /// card measures every drop from here.
    var hrAtStop: Int? {
        guard let samples = session.workoutMetadata?.samples,
              let lastOffset = samples.last?.offsetSec else { return nil }
        let tail = samples.last { $0.heartRate != nil && lastOffset - $0.offsetSec <= Self.hrAtStopWindowSec }
        guard let hr = tail?.heartRate, hr > 0 else { return nil }
        return hr
    }

    /// How far before the last sample a heart rate still counts as "at Stop".
    static let hrAtStopWindowSec = 15

    /// The drop shown for one HRR reading. A reading measured from Stop is
    /// shown from HR at Stop as the per-second samples hold it: the stored
    /// `drop` is measured from the recorder's live HR at Stop
    /// (`HRRCaptureService`), which can differ by a beat or two. Apple's own
    /// one-minute recovery value already uses the end of the workout as its
    /// reference, so it's shown as stored; so is any reading when the
    /// samples hold no HR at Stop, and any reading measured from the peak.
    func stopReferencedDrop(_ sample: HRRSample) -> Int {
        guard sample.measuredFrom == .stop else { return sample.shownDrop }
        guard sample.provenance != .healthKitComputed, let reference = hrAtStop else {
            return sample.drop
        }
        return reference - sample.hr
    }

    /// Whether this workout's recovery is shown from its peak: Settings asks
    /// for it and the workout kept its peak.
    var hrrMeasuredFromPeak: Bool {
        hrrReadings?.measuredFrom == .peak
    }

    /// The workout's HRR readings, shown from the reference Settings has now.
    var hrrReadings: [HRRSample]? {
        session.workoutMetadata?.hrrReadings(shownFrom: settingsManager.settings.hrrBaseline)
    }

    /// The heart rate the drops are measured from, so the user can
    /// sanity-check the drop numbers against their own sense of the effort:
    /// HR at Stop, or the peak the readings were measured from.
    private var hrrReference: (label: String, bpm: Int)? {
        if hrrMeasuredFromPeak, let peak = hrrReadings?.first?.referenceHR {
            return (String(localized: "Peak HR:", bundle: LanguageManager.appBundle), peak)
        }
        return hrAtStop.map { (String(localized: "HR at stop:", bundle: LanguageManager.appBundle), $0) }
    }

    @ViewBuilder
    private var hrrReferenceRow: some View {
        if let reference = hrrReference {
            HStack(spacing: 4) {
                Text(reference.label)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textTertiary)
                Text(String(localized: "\(reference.bpm) bpm", bundle: LanguageManager.appBundle))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AppTheme.textSecondary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// The 1- and 2-minute readings. Measured from Stop they are coloured by
    /// the conventional bands (12 / 8 bpm at one minute, 22 / 16 at two);
    /// measured from the peak no band applies (register
    /// `hrr-from-session-peak`), so they are not coloured.
    private func hrrValueRow(_ hrrSamples: [HRRSample]?, captureFinished: Bool) -> some View {
        let graded = !hrrMeasuredFromPeak
        return HStack(alignment: .lastTextBaseline, spacing: 24) {
            hrrValueBlock(
                label: LocalizedDuration.minutes(1),
                sample: hrrSamples?.bestAtOneMinute,
                bands: graded ? (good: 12, ok: 8) : nil,
                captureFinished: captureFinished
            )
            hrrValueBlock(
                label: LocalizedDuration.minutes(2),
                sample: hrrSamples?.bestAtTwoMinutes,
                bands: graded ? (good: 22, ok: 16) : nil,
                captureFinished: captureFinished
            )
        }
    }

    /// Morning cards always explain WHAT the number means. For HRR we interpret
    /// the 1-minute drop per clinical conventions (>12 bpm = strong vagal
    /// reactivation), and say so plainly while the window is still open or when
    /// the capture came back empty.
    @ViewBuilder
    private func hrrNarrativeBlock(_ hrrSamples: [HRRSample]?, state: HRRCardState) -> some View {
        if hrrSamples?.bestAtOneMinute != nil, hrrMeasuredFromPeak {
            hrrNarrativeText(Self.hrrFromPeakNarrative)
        } else if let drop = hrrSamples?.bestAtOneMinute.map(stopReferencedDrop) {
            hrrNarrativeText(Self.hrrNarrative(drop: drop))
        } else if !state.isFinished {
            hrrNarrativeText(String(localized: "Keep the strap on for about 2 minutes after Stop — your autonomic recovery rate is the HR drop at +1 min and +2 min. We'll fill this in automatically when the window closes.", bundle: LanguageManager.appBundle))
        } else if state == .healthUnanswered {
            hrrNarrativeText(String(localized: "Heart rate recovery wasn't captured: Apple Health didn't answer in the minutes after Stop.", bundle: LanguageManager.appBundle))
        } else if hrrSamples == nil || (hrrSamples?.isEmpty == true && hrAtStop == nil) {
            // With no heart rate at Stop the recorder does not run the
            // capture at all, so the strap is not blamed for the window after.
            hrrNarrativeText(String(localized: "Heart rate recovery wasn't captured for this workout.", bundle: LanguageManager.appBundle))
        } else if hrrSamples?.isEmpty == true {
            hrrNarrativeText(String(localized: "HRR couldn't be captured — the strap or Watch wasn't reporting HR in the 60–120 s after stop. Wear it for a couple of minutes next time.", bundle: LanguageManager.appBundle))
        }
    }

    /// The chip for a one-minute reading: its quality label ("strong" /
    /// "excellent") when measured from Stop, or "from peak", ungraded, when
    /// measured from the peak. Nil with no one-minute reading.
    func hrrReadingChip(_ samples: [HRRSample]) -> (text: String, color: Color)? {
        guard let one = samples.bestAtOneMinute else { return nil }
        guard one.measuredFrom == .stop else {
            return (String(localized: "from peak", bundle: LanguageManager.appBundle), AppTheme.textSecondary)
        }
        let drop = stopReferencedDrop(one)
        return (Self.hrrLabel(drop: drop), hrrColor(drop: drop, good: 12, ok: 8))
    }

    /// Status chip at the top-right of the HRR card. Four states:
    /// `capturing MM:SS` (countdown at `now`, which the card's 1-Hz timeline
    /// advances), `no signal` (capture failed), the reading's chip
    /// (`hrrReadingChip`), or `not captured` when readings came back with
    /// none at one minute.
    @ViewBuilder
    func hrrStatusChip(
        captureFinished: Bool,
        captureFailed: Bool,
        readingChip: (text: String, color: Color)?,
        now: Date
    ) -> some View {
        if !captureFinished {
            hrrCountdownChip(now: now)
        } else if captureFailed {
            Text(String(localized: "no signal", bundle: LanguageManager.appBundle))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
                .accessibilityLabel(Text(String(localized: "Heart rate recovery capture failed, no signal", bundle: LanguageManager.appBundle)))
        } else if let chip = readingChip {
            Text(chip.text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(chip.color)
        } else {
            Text(String(localized: "not captured", bundle: LanguageManager.appBundle))
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    /// Time left at `now` until the end of the capture window from
    /// `hrrStopDate`. The format is a localized key of its own (minutes and
    /// zero-padded seconds), so it is not `formatMMSS`.
    private func hrrCountdownChip(now: Date) -> some View {
        let captureEnd = hrrStopDate.addingTimeInterval(Double(HRRSample.captureWindowSec))
        let remaining = max(0, Int(captureEnd.timeIntervalSince(now)))
        return HStack(spacing: 4) {
            ProgressView().scaleEffect(0.7)
            Text(String(format: NSLocalizedString("capturing · %d:%02d", bundle: LanguageManager.appBundle, comment: ""), remaining / 60, remaining % 60))
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
                .monospacedDigit()
        }
        .accessibilityLabel(Text(String(localized: "Capturing heart rate recovery, \(remaining) seconds remaining", bundle: LanguageManager.appBundle)))
    }

    /// The quality word for a one-minute drop, graded against Cole 1999's
    /// 12 bpm convention.
    static func hrrLabel(drop: Int) -> String {
        if drop >= 18 { return String(localized: "excellent", bundle: LanguageManager.appBundle) }
        if drop >= 12 { return String(localized: "strong", bundle: LanguageManager.appBundle) }
        if drop >= 8 { return String(localized: "ok", bundle: LanguageManager.appBundle) }
        return String(localized: "slower", bundle: LanguageManager.appBundle)
    }

    static func hrrNarrative(drop: Int) -> String {
        if drop >= 18 {
            return String(localized: "A fast one-minute drop. Faster heart-rate recovery is associated with better aerobic fitness, though a single session says less than your own trend.", bundle: LanguageManager.appBundle)
        }
        if drop >= 12 {
            return String(localized: "At or above the 12 bpm convention for 1-minute recovery. Your own trend across sessions says more than one reading.", bundle: LanguageManager.appBundle)
        }
        if drop >= 8 {
            return String(localized: "Moderate HR drop. Consider whether you're accumulating fatigue; a well-recovered day typically shows > 12 bpm drop.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Slower-than-expected HR recovery. Can reflect fatigue, dehydration, heat, or a hard recent training block. Watch for trends.", bundle: LanguageManager.appBundle)
    }

    /// The reading of a workout measured from its peak. The bands above were
    /// set on the heart rate at Stop, so none is applied (register
    /// `hrr-from-session-peak`).
    static var hrrFromPeakNarrative: String {
        String(localized: "Measured from the highest heart rate of this workout, as set in Settings. The 12 bpm guideline is measured from the heart rate at Stop, so this drop is not graded against it. Compare it with your other workouts measured from peak.", bundle: LanguageManager.appBundle)
    }

    /// One HRR reading — big "N bpm" value on top with provenance underneath.
    /// Colour-codes against `bands` so glancing at the card conveys the
    /// recovery quality without the user reading the number; with no bands
    /// (measured from the peak) the number is shown plain.
    /// With no reading, the placeholder says "not yet" while the capture is
    /// open and "not captured" once it has finished or failed.
    func hrrValueBlock(
        label: String,
        sample: HRRSample?,
        bands: (good: Int, ok: Int)?,
        captureFinished: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.textTertiary)
            if let s = sample {
                hrrReading(s, bands: bands)
            } else {
                hrrPlaceholder(captureFinished: captureFinished)
            }
        }
    }

    private func hrrReading(_ s: HRRSample, bands: (good: Int, ok: Int)?) -> some View {
        let drop = stopReferencedDrop(s)
        let color = bands.map { hrrColor(drop: drop, good: $0.good, ok: $0.ok) } ?? AppTheme.textPrimary
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text("\(drop)")
                    .scaledFont(size: 32, weight: .semibold)
                    .foregroundStyle(color)
                Text(String(localized: "bpm", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            Text(Self.hrrProvenanceLabel(s.provenance))
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    private func hrrPlaceholder(captureFinished: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(localized: "—", bundle: LanguageManager.appBundle))
                .scaledFont(size: 32, weight: .semibold)
                .foregroundStyle(AppTheme.textTertiary)
            Text(captureFinished
                ? String(localized: "not captured", bundle: LanguageManager.appBundle)
                : String(localized: "not yet", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    func hrrColor(drop: Int, good: Int, ok: Int) -> Color {
        if drop >= good { return Color(red: 0.40, green: 0.80, blue: 0.55) }  // green
        if drop >= ok { return Color(red: 0.95, green: 0.80, blue: 0.30) }    // amber
        return Color(red: 0.95, green: 0.55, blue: 0.25)                       // orange
    }
}

// MARK: - File-scope helpers
//
// Kept outside the view. Each touches none of the view's members —
// including its private statics — and calls nothing inside it. `private`
// at file scope is fileprivate, so every call site in this file resolves.

/// Metres to the elevation chart's x unit: miles or kilometres.
private func distanceScale(imperial: Bool) -> Double {
    imperial ? 1.0 / UnitConstants.metersPerMile : 1.0 / 1_000.0
}

@ChartContentBuilder
@MainActor
private func elevationMarks(
    _ point: FitnessSummaryCards.ElevationPoint,
    xLabel: String,
    yLabel: String
) -> some ChartContent {
    AreaMark(
        x: .value("Distance (\(xLabel))", point.distance),
        y: .value("Elevation (\(yLabel))", point.altitude),
        series: .value("Run", point.segment)
    )
    .foregroundStyle(AppTheme.fitnessAccent.opacity(0.3))
    LineMark(
        x: .value("Distance (\(xLabel))", point.distance),
        y: .value("Elevation (\(yLabel))", point.altitude),
        series: .value("Run", point.segment)
    )
    .foregroundStyle(AppTheme.fitnessAccent)
    .interpolationMethod(.catmullRom)
}

@MainActor
private func hrrNarrativeText(_ text: String) -> some View {
    Text(text)
        .font(.caption)
        .foregroundStyle(AppTheme.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
}

// MARK: - Pure helpers (no instance state)

extension WorkoutStatsCards {
    /// Altitude against cumulative distance (km). Distance runs over every
    /// fix, but only fixes with a valid altitude (`verticalAccuracy` ≥ 0) are
    /// plotted: CoreLocation marks a missing altitude with a negative
    /// accuracy, and its 0 is not sea-level terrain. No distance is added
    /// across a join between recorded segments (`starts`), and each point
    /// carries its segment so no line is drawn across one.
    static func elevationSeries(_ track: [CLLocation], starts: [Int] = []) -> [FitnessSummaryCards.ElevationPoint] {
        guard track.count >= 2 else { return [] }
        let along = TrackSegments.cumulativeMeters(track, starts: starts)
        let segmentOf = TrackSegments.ranges(count: track.count, starts: starts).enumerated().flatMap { segment, range in
            range.map { _ in segment }
        }
        return track.indices.compactMap { i in
            guard track[i].verticalAccuracy >= 0 else { return nil }
            return FitnessSummaryCards.ElevationPoint(distance: along[i] / 1_000, altitude: track[i].altitude, segment: segmentOf[i])
        }
    }

    static func hrrProvenanceLabel(_ p: HRRSample.Provenance) -> String {
        switch p {
        case .strap: String(localized: "from strap", bundle: LanguageManager.appBundle)
        case .watchSamples: String(localized: "via Apple Watch", bundle: LanguageManager.appBundle)
        case .healthKitComputed: String(localized: "via Apple Health", bundle: LanguageManager.appBundle)
        }
    }
}

/// What the heart-rate-recovery card shows for a workout.
enum HRRCardState: Equatable {
    /// The workout's readings (possibly none, when the capture got no signal).
    case readings([HRRSample])
    /// This process's capture is running; it began at `stopDate`.
    case capturing(stopDate: Date)
    /// The capture read nothing and Apple Health did not answer.
    case healthUnanswered
    /// No readings, and no capture is running.
    case notCaptured

    /// Readings when the workout has them; otherwise where this process's
    /// capture stands. With no capture recorded here none can be running
    /// (captures live for the process), so it is not captured at once.
    static func resolve(samples: [HRRSample]?, capture: HRRCaptureState?) -> HRRCardState {
        if let samples { return .readings(samples) }
        switch capture {
        case .capturing(let stopDate)?: return .capturing(stopDate: stopDate)
        case .healthUnanswered?: return .healthUnanswered
        case .stored?, .notStored?, nil: return .notCaptured
        }
    }

    /// Whether the card has left the capturing state.
    var isFinished: Bool {
        if case .capturing = self { return false }
        return true
    }
}

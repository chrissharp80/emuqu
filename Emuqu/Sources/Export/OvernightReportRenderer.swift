import Foundation
import PDFKit
import UIKit

/// Draws the overnight-session pages of the PDF report: the overnight heart
/// rate chart, the stats section, and the tags-and-notes block.
///
/// It needs only three members of the generator — the report config and
/// two drawing primitives. The two types it works with
/// (`OvernightStatValues`, `OvernightSleepStats`) have no reader anywhere
/// else in the codebase, so they live here with it. Its peak HRV is the
/// Overnight screen's (`OvernightPeakHRV`).
///
/// Holds its owner strongly and is built on demand by the generator — a
/// value with no state of its own, so nothing here can outlive what it
/// points at.
struct OvernightReportRenderer {
    let generator: PDFReportGenerator

    var config: PDFReportGenerator.Config { generator.config }

    func drawSectionHeading(_ text: String, yPosition: CGFloat, pageRect: CGRect) -> CGFloat {
        generator.drawSectionHeading(text, yPosition: yPosition, pageRect: pageRect)
    }

    func drawCompactStatBox(title: String, value: String, color: UIColor, rect: CGRect) {
        generator.sections.drawCompactStatBox(title: title, value: value, color: color, rect: rect)
    }
}

// MARK: - The overnight stats section and the figures it prints: duration, sleep, HR range and nadir,
// peak HRV, with the clock time of each

extension OvernightReportRenderer {
    func drawOvernightStatsSection(
        _ inputs: PDFReportGenerator.ReportInputs,
        series: RRSeries,
        yPosition: CGFloat,
        pageRect: CGRect
    ) -> CGFloat {
        // Too short a recording to say anything: no heading with nothing under it.
        guard let stats = overnightStatValues(
            series: series, flags: inputs.artifactFlags, session: inputs.session, result: inputs.result,
            sleepData: inputs.sleepData, healthKitHR: inputs.healthKitHR
        ) else { return yPosition }
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let y = drawSectionHeading(String(localized: "Overnight Summary", bundle: LanguageManager.appBundle), yPosition: yPosition, pageRect: pageRect)
        let cardHeight: CGFloat = 100
        fillOvernightStatsCard(y: y, width: contentWidth, height: cardHeight)
        drawOvernightStatsRows(stats, y: y, boxWidth: contentWidth / 4)
        return y + cardHeight + 15
    }

    /// The rounded grey panel the two stat rows sit on.
    private func fillOvernightStatsCard(y: CGFloat, width: CGFloat, height: CGFloat) {
        let cardRect = CGRect(x: config.margins.left, y: y, width: width, height: height)
        UIColor(white: 0.97, alpha: 1.0).setFill()
        UIBezierPath(roundedRect: cardRect, cornerRadius: 8).fill()
    }

    /// Eight stats in two rows of four.
    private func drawOvernightStatsRows(_ stats: OvernightStatValues, y: CGFloat, boxWidth: CGFloat) {
        let timeFormatter = LocalizedDateFormat.formatter(template: "jmm")
        drawDurationSleepAndHRRangeRow(sleepStats: stats.sleepStats, durationFormatted: stats.durationFormatted,
                                       hrRange: stats.hrRange, y: y, boxWidth: boxWidth)
        drawNadirAndPeakHRVRow(hrRange: stats.hrRange, peakRMSSD: stats.peakRMSSD,
                               peakHRVTime: stats.peakHRVTime, timeFormatter: timeFormatter,
                               y: y, boxWidth: boxWidth)
    }

    /// Everything the two stat rows need. Nil when the recording is too short
    /// to say anything (fewer than 100 beats). Clock times come from the
    /// series' wall clock, as on the Overnight screen, so a strap gap does not
    /// shift them.
    private func overnightStatValues(
        series: RRSeries,
        flags: [ArtifactFlags],
        session: HRVSession,
        result: HRVAnalysisResult,
        sleepData: PDFReportGenerator.SleepData?,
        healthKitHR: HeartRateStats?
    ) -> OvernightStatValues? {
        let points = series.points
        guard points.count > 100 else { return nil }
        let peak = peakRMSSD(series: series, flags: flags, session: session, sleepData: sleepData)
        // HealthKit sleep when available, otherwise the recording-length estimate
        let sleepStats = computeOvernightSleepStats(sleepData: sleepData, durationMinutes: Int(series.clockSpanMs / 60000))
        return OvernightStatValues(
            hrRange: overnightHRRange(points: points, series: series, result: result, healthKitHR: healthKitHR),
            peakRMSSD: peak?.rmssd, peakHRVTime: peak.map { series.wallClockTime(forTMs: $0.timeMs) },
            durationFormatted: reportHoursMinutes(Int(series.clockSpanMs / 60000)), sleepStats: sleepStats
        )
    }

    /// Duration, sleep, deep sleep, HR range.
    private func drawDurationSleepAndHRRangeRow(
        sleepStats: OvernightSleepStats,
        durationFormatted: String,
        hrRange: OvernightHRRange?,
        y: CGFloat,
        boxWidth: CGFloat
    ) {
        let hrRangeText = hrRange.map { "\(Int($0.min.rounded()))-\(Int($0.max.rounded()))" } ?? reportMissingValue
        // Row 1: Duration, Sleep, Deep Sleep, HR Range
        let row1Stats: [(String, String, UIColor)] = [
            (String(localized: "Recording", bundle: LanguageManager.appBundle), durationFormatted, config.primaryColor),
            (sleepStats.sleepLabel, sleepStats.sleepFormatted, UIColor(red: 0.4, green: 0.3, blue: 0.7, alpha: 1)),
            (sleepStats.deepLabel, sleepStats.deepFormatted, UIColor(red: 0.3, green: 0.4, blue: 0.7, alpha: 1)),
            (String(localized: "HR Range", bundle: LanguageManager.appBundle), hrRangeText, config.secondaryColor)
        ]

        for (i, stat) in row1Stats.enumerated() {
            let boxX = config.margins.left + CGFloat(i) * boxWidth
            drawCompactStatBox(
                title: stat.0,
                value: stat.1,
                color: stat.2,
                rect: CGRect(x: boxX + 4, y: y + 8, width: boxWidth - 8, height: 36)
            )
        }
    }

    /// Nadir HR and peak HRV, each with the clock time it happened. A value
    /// that could not be measured prints as missing, never as a placeholder.
    private func drawNadirAndPeakHRVRow(
        hrRange: OvernightHRRange?,
        peakRMSSD: Double?,
        peakHRVTime: Date?,
        timeFormatter: DateFormatter,
        y: CGFloat,
        boxWidth: CGFloat
    ) {
        let clock = { (date: Date?) in date.map { timeFormatter.string(from: $0) } ?? reportMissingValue }
        let peakText = peakRMSSD.map { String(format: "%.0f ms", locale: LanguageManager.appLocale, $0) } ?? reportMissingValue
        // Row 2: Nadir HR, Peak HRV with times
        let row2Stats: [(String, String, UIColor)] = [
            (String(localized: "Nadir HR", bundle: LanguageManager.appBundle), hrRange.map { "\(Int($0.min.rounded())) bpm" } ?? reportMissingValue, UIColor(red: 0.2, green: 0.6, blue: 0.4, alpha: 1)),
            (String(localized: "@ Time", bundle: LanguageManager.appBundle), clock(hrRange?.nadirTime), UIColor.darkGray),
            (String(localized: "Peak HRV", bundle: LanguageManager.appBundle), peakText, config.primaryColor),
            (String(localized: "@ Time", bundle: LanguageManager.appBundle), clock(peakHRVTime), UIColor.darkGray)
        ]

        for (i, stat) in row2Stats.enumerated() {
            let boxX = config.margins.left + CGFloat(i) * boxWidth
            drawCompactStatBox(
                title: stat.0,
                value: stat.1,
                color: stat.2,
                rect: CGRect(x: boxX + 4, y: y + 52, width: boxWidth - 8, height: 36)
            )
        }
    }

    /// Apple Watch HR is ground truth when present. Otherwise the result's
    /// whole-recording figures (`recordingMinHR`'s source, the lowest
    /// 30-second rolling mean), so the nadir here is the Min HR the summary
    /// above prints rather than one short beat; a result saved before those
    /// were kept derives them from RR. Nil when none gives a heart rate, so
    /// nothing is printed as measured.
    private func overnightHRRange(
        points: [RRPoint],
        series: RRSeries,
        result: HRVAnalysisResult,
        healthKitHR: HeartRateStats?
    ) -> OvernightHRRange? {
        if let hkStats = healthKitHR {
            debugLog("[PDF] Using HealthKit HR: nadir=\(hkStats.min), max=\(hkStats.max)")
            return OvernightHRRange(min: hkStats.min, max: hkStats.max, nadirTime: hkStats.nadirTime)
        }
        if let minHR = result.overnightMinHR, let maxHR = result.overnightMaxHR {
            let nadirTime = result.overnightNadirTimeMs.map { series.wallClockTime(forTMs: $0) }
            return OvernightHRRange(min: minHR, max: maxHR, nadirTime: nadirTime)
        }
        guard let hrStats = calculateRollingWindowHRStats(points: points) else {
            debugLog("[PDF] No heart rate in the recording; HR boxes print as missing", level: .warning)
            return nil
        }
        // The nadir's offset is from the first beat; read its clock time off the wall clock.
        let firstTMs = points.first?.t_ms ?? 0
        let nadirTime = hrStats.nadirOffset.map {
            series.wallClockTime(forTMs: firstTMs + Int64(($0 * 1000).rounded()))
        }
        debugLog("[PDF] Using calculated HR: nadir=\(hrStats.nadir), max=\(hrStats.max)")
        return OvernightHRRange(min: hrStats.nadir, max: hrStats.max, nadirTime: nadirTime)
    }

    /// Colour for a 0-100 score: the canonical `ScoreVerdict` ladder
    /// (90/75/60/45/30) and its palette, so the PDF colours a score the way
    /// the app does.
    func diagnosticColorForScore(_ score: Double) -> UIColor {
        UIColor(ScoreVerdict(score: score).color)
    }

    /// Overnight HR nadir, max and the nadir's offset in seconds from the
    /// first beat. Uses the per-beat HR the strap recorded (30-200 bpm only)
    /// when any point carries one; otherwise, or when none of those is in
    /// range, derives HR from RR over rolling ~10-second windows. Nil when
    /// neither yields a heart rate.
    func calculateRollingWindowHRStats(points: [RRPoint]) -> (nadir: Double, max: Double, nadirOffset: TimeInterval?)? {
        guard !points.isEmpty else { return nil }
        if points.contains(where: { $0.hr != nil }), let stored = storedHRStats(points: points) {
            return stored
        }
        return rollingWindowHRStats(points: points)
    }

    /// Everything the two overnight stat rows display. A struct rather than a
    /// seven-member tuple — the fields are read by name at every use site.
    struct OvernightStatValues {
        /// Nil when no heart rate could be measured or derived.
        let hrRange: OvernightHRRange?
        /// Nil when no window held enough clean beats to measure RMSSD.
        let peakRMSSD: Double?
        let peakHRVTime: Date?
        let durationFormatted: String
        let sleepStats: OvernightSleepStats
    }

    /// The night's lowest and highest heart rate and when the lowest happened
    /// (nil when that moment is unknown).
    struct OvernightHRRange {
        let min: Double
        let max: Double
        let nadirTime: Date?
    }

    /// Result of computing overnight sleep stats for display
    struct OvernightSleepStats {
        let sleepMinutes: Int
        /// Nil when no sleep source measured deep sleep.
        let deepSleepMinutes: Int?
        let sleepFormatted: String
        let deepFormatted: String
        let sleepLabel: String
        let deepLabel: String
    }

    /// Compute sleep stats from HealthKit data or estimate from recording duration
    func computeOvernightSleepStats(sleepData: PDFReportGenerator.SleepData?, durationMinutes: Int) -> OvernightSleepStats {
        if let stats = sleepStatsFromHealthKitTotal(sleepData) { return stats }
        if let stats = sleepStatsFromHealthKitBoundaries(sleepData) { return stats }
        return estimatedSleepStats(durationMinutes: durationMinutes)
    }

    /// Most accurate: HealthKit reported an actual asleep total.
    private func sleepStatsFromHealthKitTotal(_ sleepData: PDFReportGenerator.SleepData?) -> OvernightSleepStats? {
        if let hkSleep = sleepData, hkSleep.totalSleepMinutes > 0 {
            let sleepMinutes = hkSleep.totalSleepMinutes
            let deepSleepMinutes = hkSleep.deepSleepMinutes
            return OvernightSleepStats(
                sleepMinutes: sleepMinutes,
                deepSleepMinutes: deepSleepMinutes,
                sleepFormatted: formatMinutes(sleepMinutes),
                deepFormatted: hkSleep.deepSleepFormatted ?? reportMissingValue,
                sleepLabel: String(localized: "Time Asleep", bundle: LanguageManager.appBundle),
                deepLabel: String(localized: "Deep Sleep", bundle: LanguageManager.appBundle)
            )
        }
        return nil
    }

    /// Less accurate: only sleep boundaries, so this includes awake periods.
    private func sleepStatsFromHealthKitBoundaries(_ sleepData: PDFReportGenerator.SleepData?) -> OvernightSleepStats? {
        if let hkSleep = sleepData,
           let sleepStart = hkSleep.sleepStart,
           let sleepEnd = hkSleep.sleepEnd {
            let sleepMinutes = Int(sleepEnd.timeIntervalSince(sleepStart) / 60)
            let deepSleepMinutes = hkSleep.deepSleepMinutes
            return OvernightSleepStats(
                sleepMinutes: sleepMinutes,
                deepSleepMinutes: deepSleepMinutes,
                sleepFormatted: formatMinutes(sleepMinutes),
                deepFormatted: hkSleep.deepSleepFormatted ?? reportMissingValue,
                // A span, awake time included, so it is not called time asleep.
                sleepLabel: String(localized: "In Bed", bundle: LanguageManager.appBundle),
                deepLabel: String(localized: "Deep Sleep", bundle: LanguageManager.appBundle)
            )
        }
        return nil
    }

    /// No HealthKit at all: time asleep is the recording-length estimate the
    /// Overnight screen shows (`RecordingSleepEstimate`), labelled "Est." so
    /// the reader knows. Deep sleep is printed as missing, never as a share
    /// of the estimate.
    private func estimatedSleepStats(durationMinutes: Int) -> OvernightSleepStats {
        let estimate = RecordingSleepEstimate(recordingMinutes: durationMinutes)
        return OvernightSleepStats(
            sleepMinutes: estimate.asleepMinutes,
            deepSleepMinutes: nil,
            sleepFormatted: formatMinutes(estimate.asleepMinutes),
            deepFormatted: reportMissingValue,
            sleepLabel: String(localized: "Est. Sleep", bundle: LanguageManager.appBundle),
            deepLabel: String(localized: "Deep Sleep", bundle: LanguageManager.appBundle)
        )
    }

    /// Format minutes as "Xh Ym" or "Ym", in the app's language.
    func formatMinutes(_ totalMinutes: Int) -> String {
        reportHoursMinutes(totalMinutes)
    }

    /// The peak the Overnight screen shows for the same recording
    /// (`OvernightPeakHRV`): the same sleep window, band, windows and fallback.
    private func peakRMSSD(
        series: RRSeries, flags: [ArtifactFlags], session: HRVSession, sleepData: PDFReportGenerator.SleepData?
    ) -> OvernightPeakHRV.Sample? {
        let window = OvernightPeakHRV.sleepWindowMs(
            series: series, sessionStart: session.startDate,
            healthKit: OvernightPeakHRV.envelope(start: sleepData?.sleepStart, end: sleepData?.sleepEnd),
            stored: (session.sleepStartMs, session.sleepEndMs)
        )
        let band = OvernightPeakHRV.searchBand(sleepStartMs: window.start, sleepEndMs: window.end)
        return OvernightPeakHRV.peak(in: OvernightPeakHRV.rollingRMSSD(points: series.points, flags: flags), band: band)
    }
}

/// HR as recorded during streaming.
/// Nil when no stored value is in 30-200 bpm.
private func storedHRStats(points: [RRPoint]) -> (nadir: Double, max: Double, nadirOffset: TimeInterval?)? {
    let hrValues = points.compactMap { point -> Double? in
        guard let hr = point.hr, hr >= 30, hr <= 200 else { return nil }
        return Double(hr)
    }
    guard let nadir = hrValues.min(), let peak = hrValues.max() else { return nil }
    let index = points.firstIndex { Double($0.hr ?? 0) == nadir }
    return (nadir: nadir, max: peak, nadirOffset: nadirOffset(at: index, in: points))
}

/// Seconds from the recording's first beat to the nadir; the caller adds it
/// to the recording start.
private func nadirOffset(at index: Int?, in points: [RRPoint]) -> TimeInterval? {
    guard let index else { return nil }
    let offsetMs = points[index].t_ms - (points.first?.t_ms ?? 0)
    return Double(offsetMs) / 1000.0
}

/// No stored HR — derive it from RR over rolling 10-second windows. Nil
/// when no window held enough clean beats.
private func rollingWindowHRStats(points: [RRPoint]) -> (nadir: Double, max: Double, nadirOffset: TimeInterval?)? {
    let hrSamples = rollingHRSamples(points: points)
    guard let nadir = hrSamples.map(\.hr).min(), let peak = hrSamples.map(\.hr).max() else { return nil }
    let index = hrSamples.first { $0.hr == nadir }?.index
    return (nadir: nadir, max: peak, nadirOffset: nadirOffset(at: index, in: points))
}

/// One HR sample per ~10-second window, a new window every 5 beats.
private func rollingHRSamples(points: [RRPoint]) -> [(hr: Double, index: Int)] {
    var hrSamples: [(hr: Double, index: Int)] = []
    var i = 0
    while i < points.count {
        let (sample, next) = rollingHRWindow(points: points, from: i)
        if let sample { hrSamples.append((hr: sample, index: i)) }
        // Advance by 5 beats, or to where the window ended if that is sooner
        i = next > i + 5 ? i + 5 : next
    }
    return hrSamples
}

/// HR over one ~10-second window starting at `start`, plus the index the
/// window ended on. Nil when the window held too few clean beats to mean
/// anything, or the derived rate fell outside 30-200 bpm.
private func rollingHRWindow(points: [RRPoint], from start: Int) -> (Double?, Int) {
    let windowDurationMs: Int64 = 10000 // 10 seconds
    // Collect beats for next 10-second window
    var windowBeats: [Int] = []
    var windowDurationActual: Int64 = 0
    var j = start

    while j < points.count, windowDurationActual < windowDurationMs {
        let rr = points[j].rr_ms
        if rr >= 300, rr <= 2000 { // Sanity filter
            windowBeats.append(rr)
            windowDurationActual += Int64(rr)
        }
        j += 1
    }

    guard windowBeats.count >= 5, windowDurationActual > 0 else { return (nil, j) }
    // HR = (number of beats / duration in ms) * 60000
    let windowHR = (Double(windowBeats.count) / Double(windowDurationActual)) * 60000.0
    guard windowHR >= 30, windowHR <= 200 else { return (nil, j) }
    return (windowHR, j)
}

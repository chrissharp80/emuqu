// The splits page: the splits table, HRR block, zone distribution and physiology
// block, and the splits and zone seconds it prints.

import CoreGraphics
import CoreLocation
import Foundation
import MapKit
import PDFKit
import UIKit

extension WorkoutPDFRenderer {
    /// Long sessions run over several pages: a page that fills up gets the
    /// disclaimer footer and the next one continues where it stopped, so
    /// nothing is drawn past the citation block or off the page.
    func drawSplitsAndDerivedPage(ctx: UIGraphicsPDFRendererContext) {
        PDFReadingDirection.beginPage(ctx)
        var y = report.config.margin
        let contentW = report.config.pageSize.width - 2 * report.config.margin
        let bundle = LanguageManager.appBundle
        drawText(String(localized: "Splits & Metrics", bundle: bundle), at: CGPoint(x: report.config.margin, y: y), font: report.config.sectionFont, color: report.config.textPrimary)
        y += 32
        y = drawSplitsTable(y: y, ctx: ctx, bundle: bundle)
        ensureSplitsPageSpace(70, y: &y, ctx: ctx)
        y = drawHRRBlock(y: y, contentW: contentW, bundle: bundle)
        ensureSplitsPageSpace(28 + 14 * CGFloat(hrZoneSeconds().filter { $0 > 0 }.count), y: &y, ctx: ctx)
        y = drawZoneDistribution(y: y, contentW: contentW, bundle: bundle)
        ensureSplitsPageSpace(50, y: &y, ctx: ctx)
        y = drawPhysiologyBlock(y: y, contentW: contentW, bundle: bundle)
        drawSplitsFooter(contentW: contentW, bundle: bundle)
        drawFooter()
    }

    /// Lowest y the splits page content may reach: the citation block sits
    /// below it on the last page.
    private var splitsPageContentBottom: CGFloat {
        report.config.pageSize.height - report.config.margin - 64
    }

    /// Start a new page when `needed` points no longer fit above the
    /// citation block, closing the full page with its disclaimer footer.
    @discardableResult
    private func ensureSplitsPageSpace(_ needed: CGFloat, y: inout CGFloat, ctx: UIGraphicsPDFRendererContext) -> Bool {
        guard y + needed > splitsPageContentBottom else { return false }
        drawFooter()
        PDFReadingDirection.beginPage(ctx)
        y = report.config.margin
        return true
    }

    /// Resolved splits — re-bucketed from the per-second samples when the stored splits
    /// do not match the user's current unit preference, so an old km-recorded
    /// report.session renders as mile splits for an imperial user. A table
    /// that runs past the page continues on the next with its header row.
    private func drawSplitsTable(y: CGFloat, ctx: UIGraphicsPDFRendererContext, bundle: Bundle) -> CGFloat {
        let splits = resolvedSplitsForPDF()
        guard !splits.isEmpty else { return y }
        var y = y
        drawText(String(localized: "Splits", bundle: bundle), at: CGPoint(x: report.config.margin, y: y), font: report.config.sectionFont, color: report.config.textPrimary)
        y += 18
        let colWs: [CGFloat] = [60, 120, 120, 120]
        y = drawSplitsHeaderRow(colWs: colWs, y: y, bundle: bundle)
        let unit = splitUnitLabel(splits, bundle: bundle)
        for split in splits {
            if ensureSplitsPageSpace(16, y: &y, ctx: ctx) {
                y = drawSplitsHeaderRow(colWs: colWs, y: y, bundle: bundle)
            }
            y = drawSplitRow(split: split, label: "\(unit) \(split.index)", colWs: colWs, y: y)
        }
        y = drawTailSplitRow(afterFull: splits, colWs: colWs, y: y, ctx: ctx, bundle: bundle)
        y += 14
        return y
    }

    /// Infer the bucket unit from the longest split in the series — a partial
    /// tail split can be < 1500 m even on a mile-bucketed session, which would
    /// mislabel if decided per-row. A session shorter than one bucket has only
    /// that partial split, which says nothing about the bucket, so the user's
    /// unit preference (the bucket it was split with) decides.
    private func splitUnitLabel(_ splits: [Split], bundle: Bundle) -> String {
        let isMile = splits.count > 1
            ? (splits.map(\.distanceMeters).max() ?? 0) > 1500
            : report.units.resolved == .imperial
        return isMile ? String(localized: "mi", bundle: bundle) : String(localized: "km", bundle: bundle)
    }

    private func drawSplitsHeaderRow(colWs: [CGFloat], y: CGFloat, bundle: Bundle) -> CGFloat {
        var y = y
        // Header row
        let headers = ["#", String(localized: "Pace", bundle: bundle), String(localized: "Avg HR", bundle: bundle), String(localized: "Elev gain", bundle: bundle)]
        var x = report.config.margin
        for (i, h) in headers.enumerated() {
            drawText(h.uppercased(with: LanguageManager.appLocale), at: CGPoint(x: x, y: y), font: report.config.captionFont, color: report.config.textTertiary)
            x += colWs[i]
        }
        y += 14
        return y + 14
    }

    /// The partial split after the full ones, labelled with its own
    /// distance; `y` unchanged when there is none.
    private func drawTailSplitRow(afterFull splits: [Split], colWs: [CGFloat], y: CGFloat, ctx: UIGraphicsPDFRendererContext, bundle: Bundle) -> CGFloat {
        guard let tail = tailSplitForPDF(afterFull: splits) else { return y }
        var y = y
        if ensureSplitsPageSpace(16, y: &y, ctx: ctx) {
            y = drawSplitsHeaderRow(colWs: colWs, y: y, bundle: bundle)
        }
        return drawSplitRow(split: tail, label: report.units.formatDistance(meters: tail.distanceMeters), colWs: colWs, y: y)
    }

    /// `label` names the row: "mi 3" for a full split, its own distance
    /// ("0.94 mi") for the partial one at the end.
    private func drawSplitRow(split: Split, label: String, colWs: [CGFloat], y: CGFloat) -> CGFloat {
        let paceStr: String = {
            guard let p = split.averagePaceSecPerKm else { return "—" }
            return report.units.formatPace(secondsPerMeter: p / 1_000) ?? "—"
        }()
        let hrStr = split.averageHR.map { String(localized: "\(Int($0.rounded())) bpm", bundle: LanguageManager.appBundle) } ?? "—"
        let elevStr = split.elevationGainMeters.map { report.units.formatElevation(meters: $0) } ?? "—"
        let values = [label, paceStr, hrStr, elevStr]
        var x = report.config.margin
        for (i, v) in values.enumerated() {
            drawText(v, at: CGPoint(x: x, y: y), font: report.config.monoFont, color: report.config.textPrimary)
            x += colWs[i]
        }
        return y + 16
    }

    private func drawHRRBlock(y: CGFloat, contentW: CGFloat, bundle: Bundle) -> CGFloat {
        guard let hrr = report.hrrReadings else { return y }
        var y = y
        drawText(String(localized: "Heart Rate Recovery", bundle: bundle), at: CGPoint(x: report.config.margin, y: y), font: report.config.sectionFont, color: report.config.textPrimary)
        y = drawHRRPeakNote(hrr, y: y + 18, bundle: bundle)
        if hrr.isEmpty {
            drawText(String(localized: "No HR signal captured in the 60-120 s post-stop window.", bundle: bundle), at: CGPoint(x: report.config.margin, y: y), font: report.config.bodyFont, color: report.config.textSecondary)
            y += 14
        } else {
            let oneStr = hrr.bestAtOneMinute.map { String(localized: "\($0.shownDrop) bpm (\($0.hr) bpm at +60s, \(provenanceLabel($0.provenance)))", bundle: bundle) } ?? String(localized: "not captured", bundle: bundle)
            drawText(String(localized: "1 min drop: \(oneStr)", bundle: bundle), at: CGPoint(x: report.config.margin, y: y), font: report.config.bodyFont, color: report.config.textPrimary)
            y = drawTwoMinuteHRR(hrr, y: y + 14, contentW: contentW, bundle: bundle)
        }
        return y
    }

    /// The 2-minute drop, or why there is none when the heart rate rose again
    /// after the first minute (`hrrRoseAgainNote`).
    private func drawTwoMinuteHRR(_ hrr: [HRRSample], y: CGFloat, contentW: CGFloat, bundle: Bundle) -> CGFloat {
        if let note = hrrRoseAgainNote(hrr, bundle: bundle) {
            return drawWrappedText(note, at: CGPoint(x: report.config.margin, y: y), width: contentW, font: report.config.bodyFont, color: report.config.textSecondary, lineHeight: 13) + 6
        }
        let twoStr = hrr.bestAtTwoMinutes.map { String(localized: "\($0.shownDrop) bpm (\($0.hr) bpm at +120s, \(provenanceLabel($0.provenance)))", bundle: bundle) } ?? String(localized: "not captured", bundle: bundle)
        drawText(String(localized: "2 min drop: \(twoStr)", bundle: bundle), at: CGPoint(x: report.config.margin, y: y), font: report.config.bodyFont, color: report.config.textPrimary)
        return y + 20
    }

    /// The peak a workout's drops are measured from, when they are; `y`
    /// unchanged otherwise.
    private func drawHRRPeakNote(_ hrr: [HRRSample], y: CGFloat, bundle: Bundle) -> CGFloat {
        guard hrr.measuredFrom == .peak, let peak = hrr.first?.referenceHR else { return y }
        drawText(String(localized: "Measured from the workout's peak heart rate (\(peak) bpm).", bundle: bundle), at: CGPoint(x: report.config.margin, y: y), font: report.config.bodyFont, color: report.config.textSecondary)
        return y + 14
    }

    private func drawZoneDistribution(y: CGFloat, contentW: CGFloat, bundle: Bundle) -> CGFloat {
        var y = y
        // HR zone distribution summary
        let zs = hrZoneSeconds()
        let total = zs.reduce(0, +)
        if total > 0 {
            drawText(String(localized: "HR Zone Distribution", bundle: bundle), at: CGPoint(x: report.config.margin, y: y), font: report.config.sectionFont, color: report.config.textPrimary)
            y += 18
            for (idx, secs) in zs.enumerated() where secs > 0 {
                let label = "Z\(idx + 1)"
                let pct = Int((Double(secs) / Double(total) * 100).rounded())
                drawText("\(label):  \(PDFReadingDirection.isolated(PDFDurationText.minutesSeconds(secs)))  ·  \(pct)%", at: CGPoint(x: report.config.margin, y: y), font: report.config.monoFont, color: report.config.textPrimary)
                y += 14
            }
            y += 10
        }
        return y
    }

    private func drawPhysiologyBlock(y: CGFloat, contentW: CGFloat, bundle: Bundle) -> CGFloat {
        var y = y
        // Physiology
        drawText(String(localized: "Physiology", bundle: bundle), at: CGPoint(x: report.config.margin, y: y), font: report.config.sectionFont, color: report.config.textPrimary)
        y += 18
        if let meta = report.session.workoutMetadata, let d = meta.decouplingPercent {
            let desc = !meta.decouplingMeasuresDrift ? String(localized: "pace changed between halves — not a drift reading", bundle: bundle)
                : d <= WorkoutPDFReport.decouplingDriftPercent ? String(localized: "strong aerobic efficiency", bundle: bundle) : String(localized: "efficiency drifted", bundle: bundle)
            drawText(String(localized: "Pa:Hr Decoupling: \(String(format: "%+.1f", locale: LanguageManager.appLocale, d))% (\(desc))", bundle: bundle), at: CGPoint(x: report.config.margin, y: y), font: report.config.bodyFont, color: report.config.textPrimary)
            y += 14
        }
        if let ef = report.session.workoutMetadata?.efficiencyFactor {
            drawText(String(localized: "Efficiency Factor: \(Self.efficiencyFactorText(ef))  (speed in m/min ÷ avg HR)", bundle: bundle), at: CGPoint(x: report.config.margin, y: y), font: report.config.bodyFont, color: report.config.textPrimary)
            y += 14
        }
        return y
    }

    private func drawSplitsFooter(contentW: CGFloat, bundle: Bundle) {
        // Footer with research citations
        let footer = String(localized: "Methods — TRIMP: Banister 1991 (continuous HRR-based exponential) · HRSS: session TRIMP ÷ 1-hour-at-LTHR TRIMP × 100 · α1 aerobic-threshold proxy: Rogers & Gronwald 2021 (PMC7845545) · LTHR default 0.88 × HRmax (Friel) pending field-test override. All calculations anchored to user max HR / resting HR / LTHR, not session peak — so scores are comparable across sessions.", bundle: bundle)
        drawWrappedText(footer, at: CGPoint(x: report.config.margin, y: report.config.pageSize.height - report.config.margin - 58), width: contentW, font: report.config.captionFont, color: report.config.textTertiary, lineHeight: 11)
    }

    /// The distance after the last full split, as its own row: a 3.94 mi
    /// walk ends with 0.94 mi that no full split holds. Nil when the samples
    /// hold no distance past `afterFull`.
    func tailSplitForPDF(afterFull splits: [Split]) -> Split? {
        guard let bucket = splits.first?.distanceMeters, bucket > 0 else { return nil }
        let bucketMeters = bucket > 1_500 ? UnitConstants.metersPerMile : 1_000.0
        return Self.tailSplitFromSamples(
            report.session.workoutMetadata?.samples ?? [], startDate: report.session.startDate,
            splitDistanceMeters: bucketMeters, index: splits.count + 1
        )
    }

    /// Return the splits array the PDF should render: the stored splits when
    /// they match the user's unit preference; otherwise re-bucketed from the
    /// per-second samples (`splitsFromSamples`), so an old km-recorded
    /// session displays as mile splits for an imperial user. Never from the
    /// decoded GPS track, whose fix times are spread evenly over the session
    /// and would smear every pause across every split. Falls back to the
    /// stored values when no sample carries a distance.
    func resolvedSplitsForPDF() -> [Split] {
        let stored = report.session.workoutMetadata?.splits ?? []
        let wantsMile = report.units.resolved == .imperial
        let storedIsMile = (stored.first?.distanceMeters ?? 0) > 1500
        if !stored.isEmpty, storedIsMile == wantsMile {
            return stored
        }
        let recomputed = Self.splitsFromSamples(
            report.session.workoutMetadata?.samples ?? [],
            startDate: report.session.startDate,
            splitDistanceMeters: wantsMile ? UnitConstants.metersPerMile : 1000.0
        )
        return recomputed.isEmpty ? stored : recomputed
    }

    /// Full splits of `splitDistanceMeters` from the per-second samples: each
    /// carries the cumulative distance and the pause-excluded second it was
    /// recorded at, so a split's time is moving time and its heart rate the
    /// mean of the readings inside it. A partial tail is left out, as
    /// `WorkoutAnalyzer.computeSplits` leaves it out. Empty when no sample
    /// carries a distance.
    nonisolated static func splitsFromSamples(
        _ samples: [WorkoutSample], startDate: Date, splitDistanceMeters: Double
    ) -> [Split] {
        splitWindows(samples, splitDistanceMeters: splitDistanceMeters).full.enumerated().map { offset, window in
            sampleSplit(index: offset + 1, window: window, startDate: startDate)
        }
    }

    /// The partial split after the full ones (`splitsFromSamples`), numbered
    /// `index`; nil when nothing was covered after the last full split.
    nonisolated static func tailSplitFromSamples(
        _ samples: [WorkoutSample], startDate: Date, splitDistanceMeters: Double, index: Int
    ) -> Split? {
        let tail = splitWindows(samples, splitDistanceMeters: splitDistanceMeters).tail
        guard tail.count > 1, let start = tail.first?.distanceMeters, let end = tail.last?.distanceMeters, end > start else { return nil }
        return sampleSplit(index: index, window: tail, startDate: startDate)
    }

    /// The samples cut into windows of `splitDistanceMeters` each, the last
    /// sample of one the first of the next, and what is left after them.
    nonisolated private static func splitWindows(
        _ samples: [WorkoutSample], splitDistanceMeters: Double
    ) -> (full: [[WorkoutSample]], tail: [WorkoutSample]) {
        let rows = samples.filter { $0.distanceMeters != nil }.sorted { $0.offsetSec < $1.offsetSec }
        guard var first = rows.first, splitDistanceMeters > 0 else { return ([], []) }
        var full: [[WorkoutSample]] = []
        var window: [WorkoutSample] = [first]
        for row in rows.dropFirst() {
            window.append(row)
            guard (row.distanceMeters ?? 0) - (first.distanceMeters ?? 0) >= splitDistanceMeters else { continue }
            full.append(window)
            first = row
            window = [row]
        }
        return (full, window)
    }

    /// One split over `window`, its first and last samples the split's ends.
    /// Elevation goes through the same smoothed filter as the session total
    /// (`BarometricAltitudeProcessor`) when there are enough altitude readings.
    nonisolated private static func sampleSplit(index: Int, window: [WorkoutSample], startDate: Date) -> Split {
        let start = window.first, end = window.last
        let distance = (end?.distanceMeters ?? 0) - (start?.distanceMeters ?? 0)
        let seconds = Double((end?.offsetSec ?? 0) - (start?.offsetSec ?? 0))
        let heartRates = window.dropFirst().compactMap(\.heartRate).map { Double($0) }
        let altitudes = window.compactMap { sample in
            sample.altitudeMeters.map { (timestamp: startDate.addingTimeInterval(Double(sample.offsetSec)), altitudeMeters: $0) }
        }
        return Split(
            index: index,
            distanceMeters: distance,
            durationSeconds: seconds,
            averageHR: heartRates.isEmpty ? nil : heartRates.reduce(0, +) / Double(heartRates.count),
            averagePaceSecPerKm: seconds > 0 && distance > 0 ? seconds / (distance / 1_000) : nil,
            elevationGainMeters: altitudes.count >= 3
                ? BarometricAltitudeProcessor.process(samples: altitudes, smootherWindow: min(15, altitudes.count)).gainMeters
                : nil,
            averageAlpha1: nil
        )
    }

    func hrZoneSeconds() -> [Int] {
        Self.hrZoneSeconds(samples: report.session.workoutMetadata?.samples ?? [], maxHR: report.userMaxHR)
    }

    /// Seconds in each %HRmax zone (50-60 / 60-70 / 70-80 / 80-90 / 90+;
    /// under 50 % is not zone time). Each sample stands for the seconds since
    /// the previous one, 1 to 5 and 1 for the first
    /// (`Alpha1ReportCards.sampleSeconds`), so a pause or dropout is not
    /// credited as time in a zone — the timing the stored snapshot uses.
    nonisolated static func hrZoneSeconds(samples: [WorkoutSample], maxHR: Int) -> [Int] {
        var zs = [0, 0, 0, 0, 0]
        var prev: Int?
        for s in samples {
            let dt = Alpha1ReportCards.sampleSeconds(at: s.offsetSec, previous: prev)
            prev = s.offsetSec
            guard let hr = s.heartRate, maxHR > 0 else { continue }
            let f = Double(hr) / Double(maxHR)
            switch f {
            case ..<0.50: break
            case 0.50 ..< 0.60: zs[0] += dt
            case 0.60 ..< 0.70: zs[1] += dt
            case 0.70 ..< 0.80: zs[2] += dt
            case 0.80 ..< 0.90: zs[3] += dt
            default: zs[4] += dt
            }
        }
        return zs
    }
}

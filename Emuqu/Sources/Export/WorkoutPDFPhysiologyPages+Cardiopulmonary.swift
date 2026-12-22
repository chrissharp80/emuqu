// The cardiopulmonary page: heart rate over time, zone distribution and
// the physiology block with its drift takeaway.

import CoreGraphics
import CoreLocation
import Foundation
import MapKit
import PDFKit
import UIKit

extension WorkoutPDFPhysiologyPages {
    func drawCardiopulmonaryPage(ctx: UIGraphicsPDFRendererContext) {
        PDFReadingDirection.beginPage(ctx)
        var y = report.config.margin
        let contentW = report.config.pageSize.width - 2 * report.config.margin
        drawPageTitle(String(localized: "CARDIOPULMONARY RESPONSE", bundle: LanguageManager.appBundle), at: &y)
        drawHRTimeSeriesBlock(at: &y, contentW: contentW)
        drawZoneDistributionBlock(at: &y, contentW: contentW)
        drawPhysiologyBlock(at: &y, contentW: contentW)
        renderer.drawFooter()
    }

    func drawHRTimeSeriesBlock(at y: inout CGFloat, contentW: CGFloat) {
        let bundle = LanguageManager.appBundle
        // HR time-series with zone bands
        let samples = report.session.workoutMetadata?.samples ?? []
        if samples.contains(where: { $0.heartRate != nil }) {
            renderer.drawSectionHeading(String(localized: "HEART RATE VS TIME (WITH ZONE BANDS)", bundle: bundle), at: &y)
            let r = CGRect(x: report.config.margin, y: y, width: contentW, height: 170)
            renderer.drawHRChart(in: r, samples: samples)
            y += 170 + 10
        }
    }

    func drawZoneDistributionBlock(at y: inout CGFloat, contentW: CGFloat) {
        let bundle = LanguageManager.appBundle
        renderer.drawSectionHeading(String(localized: "ZONE DISTRIBUTION (% HRMAX)", bundle: bundle), at: &y)
        let zs = renderer.hrZoneSeconds()
        let total = zs.reduce(0, +)
        if total > 0 {
            let meanings = zoneMeanings(bundle: bundle)
            let ranges = zoneRanges()
            for (idx, secs) in zs.enumerated() where secs > 0 {
                drawZoneRow(index: idx, seconds: secs, total: total,
                            range: ranges[idx], meaning: meanings[idx],
                            at: &y, contentW: contentW)
            }
        }
        y += 6
    }

    /// What each zone is actually training — the clinical relevance line.
    func zoneMeanings(bundle: Bundle) -> [String] {
        let zoneMeaning: [String] = [
            String(localized: "Recovery / active rest", bundle: bundle),
            String(localized: "Aerobic base · fat oxidation · mitochondrial adaptation", bundle: bundle),
            String(localized: "Tempo · between aerobic and anaerobic thresholds", bundle: bundle),
            String(localized: "Threshold · lactate clearance adaptation", bundle: bundle),
            String(localized: "VO₂max · max aerobic power, short-duration tolerance", bundle: bundle)
        ]
        return zoneMeaning
    }

    /// Zone edges in bpm, derived from the reader's own configured HRmax.
    /// Z5 is open-ended ("162+ bpm"), as `hrZoneSeconds` counts it.
    func zoneRanges() -> [String] {
        let edges = [0.50, 0.60, 0.70, 0.80, 0.90]
        let bpm = { (fraction: Double) in Int((fraction * Double(self.report.userMaxHR)).rounded()) }
        return edges.indices.map { idx in
            guard idx + 1 < edges.count else { return "\(bpm(edges[idx]))+ bpm" }
            return "\(bpm(edges[idx]))–\(bpm(edges[idx + 1])) bpm"
        }
    }

    func drawZoneRow(
        index idx: Int,
        seconds secs: Int,
        total: Int,
        range: String,
        meaning: String,
        at y: inout CGFloat,
        contentW: CGFloat
    ) {
        let pct = Int((Double(secs) / Double(total) * 100).rounded())
        let row = "Z\(idx + 1) (\(range))"
        let val = "\(PDFDurationText.minutesSeconds(secs)) · \(pct) % · \(meaning)"
        renderer.drawText(row,
                 at: CGPoint(x: report.config.margin, y: y),
                 font: UIFont.systemFont(ofSize: 10, weight: .semibold),
                 color: report.config.textPrimary)
        y = renderer.drawWrappedText(
            val,
            at: CGPoint(x: report.config.margin + 14, y: y + 12),
            width: contentW - 14,
            font: report.config.captionFont,
            color: report.config.textSecondary,
            lineHeight: 11
        )
        y += 6
    }

    func drawPhysiologyBlock(at y: inout CGFloat, contentW: CGFloat) {
        let bundle = LanguageManager.appBundle
        renderer.drawSectionHeading(String(localized: "PHYSIOLOGY", bundle: bundle), at: &y)
        renderer.drawTwoColumnRows(physiologyRows(bundle: bundle), startY: &y, contentW: contentW)
        y += 4
        drawDriftTakeaway(at: &y)
    }

    func physiologyRows(bundle: Bundle) -> [(String, String)] {
        var physioRows: [(String, String)] = []
        if let d = report.session.workoutMetadata?.decouplingPercent {
            let desc = d <= WorkoutPDFReport.decouplingDriftPercent ? String(localized: "strong aerobic efficiency", bundle: bundle) : d < 7 ? String(localized: "mild drift", bundle: bundle) : String(localized: "significant drift — hydration / fuel / heat review", bundle: bundle)
            physioRows.append((String(localized: "Pa:Hr decoupling", bundle: bundle), String(localized: "\(String(format: "%+.1f", locale: LanguageManager.appLocale, d)) % (\(desc))", bundle: bundle)))
        }
        if let ef = report.session.workoutMetadata?.efficiencyFactor {
            physioRows.append((String(localized: "Efficiency factor", bundle: bundle), String(localized: "\(WorkoutPDFRenderer.efficiencyFactorText(ef)) (speed in m/min ÷ mean HR)", bundle: bundle)))
        }
        if let rmssd = report.session.rmssd {
            physioRows.append((String(localized: "Session RMSSD", bundle: bundle), String(format: "%.0f ms", locale: LanguageManager.appLocale, rmssd)))
        }
        return physioRows
    }

    /// Connects the decoupling number to what it means for training right now.
    func drawDriftTakeaway(at y: inout CGFloat) {
        let bundle = LanguageManager.appBundle
        if let d = report.session.workoutMetadata?.decouplingPercent {
            if d <= WorkoutPDFReport.decouplingDriftPercent {
                renderer.drawStatusArrow(String(localized: "Cardiac drift well-controlled — aerobic system handled the workload cleanly", bundle: bundle), kind: .good, at: &y)
            } else if d < 7 {
                renderer.drawStatusArrow(String(localized: "Mild cardiac drift — body worked harder in the second half; hydration / fuel worth a look on similar efforts", bundle: bundle), kind: .neutral, at: &y)
            } else {
                renderer.drawStatusArrow(String(localized: "Significant drift — meaningful cost in the second half from heat, dehydration, or fueling shortfall", bundle: bundle), kind: .caution, at: &y)
            }
        }
    }
}

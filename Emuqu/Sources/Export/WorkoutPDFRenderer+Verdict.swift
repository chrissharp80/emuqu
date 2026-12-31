// The session verdict (what kind of session it was, read from alpha-1, heart rate or
// recovery) and the hero block and status arrow that show it.

import CoreGraphics
import CoreLocation
import Foundation
import MapKit
import PDFKit
import UIKit

extension WorkoutPDFRenderer {
    /// Status colour for a metric — drives the colored "→" arrow.
    /// Mirrors the recovery-PDF pattern (sage = good, dustyRose = mid,
    /// terracotta primary = caution).
    enum Verdict {
        case good, neutral, caution
        var color: UIColor {
            switch self {
            case .good: UIColor(red: 0.20, green: 0.55, blue: 0.35, alpha: 1.0) // deeper sage
            case .neutral: UIColor(red: 0.55, green: 0.45, blue: 0.30, alpha: 1.0) // amber
            case .caution: UIColor(red: 0.79, green: 0.33, blue: 0.25, alpha: 1.0) // terracotta
            }
        }
    }

    /// One-line plain-English report.session verdict — "easy aerobic", "tempo",
    /// "threshold work", "VO2max session", or a fatigue/freshness note.
    /// Puts the effort (`SessionEffort`) and the HRR drop into a single phrase
    /// the reader can grasp in 2 seconds.
    func sessionVerdict() -> (label: String, blurb: String, kind: Verdict) {
        let bundle = LanguageManager.appBundle
        let stats = alpha1Stats()
        let peakHR = report.session.workoutMetadata?.samples?.compactMap { $0.heartRate }.max()
        let pctMax = peakHR.map { report.userMaxHR > 0 ? Double($0) / Double(report.userMaxHR) : 0 } ?? 0
        // Graded only from Stop, the reference the 12 bpm convention was set on.
        let hrr = report.hrrReadings?.gradedAtOneMinute?.drop ?? 0
        let durationMin = Int((report.session.activeWorkoutSeconds ?? 0) / 60)
        if let verdict = alphaVerdict(stats: stats, durationMin: durationMin, bundle: bundle) {
            return verdict
        }
        return heartRateVerdict(pctMax: pctMax, hrr: hrr, durationMin: durationMin, bundle: bundle)
    }

    /// α1 is the sharper signal when it is available — it distinguishes the
    /// three training bands directly rather than inferring them from HR, so a
    /// single HR peak does not override an easy α1 (page 2's α1 reading says
    /// the same). The session is named by its effort (`SessionEffort`), as
    /// the summary's chip is.
    private func alphaVerdict(stats: Alpha1Stats, durationMin: Int, bundle: Bundle) -> (label: String, blurb: String, kind: Verdict)? {
        switch stats.effort {
        case .easy?:
            return easyAlphaVerdict(stats: stats, bundle: bundle)
        case .threshold?:
            return (
                String(localized: "Threshold work — productive load", bundle: bundle),
                String(localized: "\(durationMin)-min session, \(stats.secondsBetween / 60) min of it in the LT1–LT2 band. Targeted lactate-clearance adaptation.", bundle: bundle),
                .good
            )
        case .hard?:
            return (
                String(localized: "Hard intervals — VO2max territory", bundle: bundle),
                String(localized: "\(durationMin)-min session, \(stats.secondsAboveAT2 / 60) min of it above LT2. High-cost work — recover hard tomorrow.", bundle: bundle),
                .caution
            )
        case nil:
            return nil
        }
    }

    /// The easy band's verdict, named by what α1 measured: the minutes below
    /// AT1 (α1 ≥ 0.75) out of the minutes α1 was read. "Every minute" only
    /// when no α1 time fell below 0.75. The %HRmax zones are page 3's.
    private func easyAlphaVerdict(stats: Alpha1Stats, bundle: Bundle) -> (label: String, blurb: String, kind: Verdict) {
        let wholeWay = stats.secondsBetween == 0 && stats.secondsAboveAT2 == 0
        let easyMin = stats.secondsBelowAT1 / 60
        return (
            String(localized: "Easy aerobic — building base", bundle: bundle),
            wholeWay
                ? String(localized: "\(easyMin) min easy, below AT1 (α1 ≥ 0.75) every minute α1 was read. Body absorbed the load cleanly.", bundle: bundle)
                : String(localized: "\(easyMin) of \(stats.totalSec / 60) min easy, below AT1 (α1 ≥ 0.75). Body absorbed the load cleanly.", bundle: bundle),
            .good
        )
    }

    /// Fallback when α1 was not computed: heart rate against max, then HRR.
    private func heartRateVerdict(pctMax: Double, hrr: Int, durationMin: Int, bundle: Bundle) -> (label: String, blurb: String, kind: Verdict) {
        let effort = MeasuredEffort(samples: report.session.workoutMetadata?.samples ?? [], userMaxHR: report.userMaxHR)?.effort
        if effort == .hard {
            return (
                String(localized: "Hard effort — quality session", bundle: bundle),
                String(localized: "\(durationMin)-min session, peak HR at \(Int((pctMax * 100).rounded()))% max. High internal load — needs full recovery.", bundle: bundle),
                .caution
            )
        }
        if effort == .threshold {
            return (
                String(localized: "Tempo — moderate-hard", bundle: bundle),
                String(localized: "\(durationMin)-min session at sub-threshold intensity. Balanced load.", bundle: bundle),
                .good
            )
        }
        return recoveryVerdict(hrr: hrr, durationMin: durationMin, bundle: bundle)
    }

    /// Nothing in the effort signals stood out, so read the recovery drop.
    private func recoveryVerdict(hrr: Int, durationMin: Int, bundle: Bundle) -> (label: String, blurb: String, kind: Verdict) {
        if hrr < 12, hrr > 0 {
            return (
                String(localized: "Easy effort — but HRR low", bundle: bundle),
                String(localized: "Recovery drop only \(hrr) bpm — could be fatigue, dehydration, or stale baseline.", bundle: bundle),
                .neutral
            )
        }
        return (
            String(localized: "Easy effort", bundle: bundle),
            String(localized: "\(durationMin)-min session at sub-tempo intensity.", bundle: bundle),
            .good
        )
    }

    /// Draw the hero verdict block — colored bar, big label, supporting
    /// blurb. Mirrors the recovery PDF's "63 ms · Excellent" pattern but
    /// adapted to a workout's effort-classification axis.
    func drawHeroVerdict(at y: inout CGFloat, contentW: CGFloat) {
        let v = sessionVerdict()
        let boxRect = CGRect(x: report.config.margin, y: y, width: contentW, height: 76)
        fillVerdictCard(boxRect, colour: v.kind.color, tint: 0.10)
        drawText(v.label,
                 at: CGPoint(x: boxRect.minX + 18, y: boxRect.minY + 12),
                 font: UIFont.systemFont(ofSize: 18, weight: .heavy),
                 color: v.kind.color)
        _ = drawWrappedText(v.blurb,
                            at: CGPoint(x: boxRect.minX + 18, y: boxRect.minY + 38),
                            width: boxRect.width - 36,
                            font: UIFont.systemFont(ofSize: 11, weight: .regular),
                            color: report.config.textPrimary,
                            lineHeight: 14)
        y += boxRect.height + 14
    }

    /// "→ Plain-English status" line in colored text. Used after key
    /// metrics on the autonomic / cardiopulmonary / splits pages so the
    /// reader gets one-line interpretation without having to guess.
    func drawStatusArrow(_ text: String, kind: Verdict, at y: inout CGFloat) {
        let arrow = PDFReadingDirection.bullet + " " + text
        drawText(arrow,
                 at: CGPoint(x: report.config.margin, y: y),
                 font: UIFont.systemFont(ofSize: 10, weight: .medium),
                 color: kind.color)
        y += 14
    }
}

/// Rounded tinted card with a solid accent bar down its left edge. Shared by
/// the hero verdict and the "What This Means" primary assessment, which drew
/// the same shape at two different tints.
func fillVerdictCard(_ rect: CGRect, colour: UIColor, tint: CGFloat) {
    colour.withAlphaComponent(tint).setFill()
    UIBezierPath(roundedRect: rect, cornerRadius: 10).fill()
    colour.setFill()
    UIBezierPath(rect: CGRect(x: rect.minX, y: rect.minY, width: 5, height: rect.height)).fill()
}

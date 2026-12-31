// The "What this means" page: the primary assessment and the working, watch and
// tomorrow bullets.

import CoreGraphics
import CoreLocation
import Foundation
import MapKit
import PDFKit
import UIKit

extension WorkoutPDFRenderer {
    /// A plain-English bridge between the dense clinical pages and an
    /// athlete who doesn't read sports-physiology papers. Mirrors the
    /// recovery PDF's "What This Means" page layout: colored verdict
    /// callout, numbered "What's working", "Watch", and arrow-bulleted
    /// "Tomorrow" sections. Empty sections are skipped so we never pad
    /// with noise.
    func drawWhatThisMeansPage(ctx: UIGraphicsPDFRendererContext) {
        PDFReadingDirection.beginPage(ctx)
        let contentW = report.config.pageSize.width - 2 * report.config.margin
        let bundle = LanguageManager.appBundle
        var y = drawWhatThisMeansTitle(y: report.config.margin, contentW: contentW, bundle: bundle)
        y = drawPrimaryAssessmentCallout(y: y, contentW: contentW, bundle: bundle)
        y = drawWhatThisMeansBullets(y: y, contentW: contentW, bundle: bundle)
        drawWhatThisMeansDisclaimer(y: y, contentW: contentW, bundle: bundle)
        drawFooter()
    }

    private func drawWhatThisMeansTitle(y: CGFloat, contentW: CGFloat, bundle: Bundle) -> CGFloat {
        var y = y
        // Page title
        drawText(String(localized: "WHAT THIS MEANS", bundle: bundle),
                 at: CGPoint(x: report.config.margin, y: y),
                 font: UIFont.systemFont(ofSize: 22, weight: .heavy),
                 color: report.config.textPrimary)
        y += 32
        drawDivider(at: y, width: contentW, strong: true)
        y += 16
        return y
    }

    private func drawPrimaryAssessmentCallout(y: CGFloat, contentW: CGFloat, bundle: Bundle) -> CGFloat {
        // Primary assessment callout (mirrors recovery PDF's green box)
        let v = sessionVerdict()
        let callRect = CGRect(x: report.config.margin, y: y, width: contentW, height: 92)
        fillVerdictCard(callRect, colour: v.kind.color, tint: 0.12)
        drawText(v.label,
                 at: CGPoint(x: callRect.minX + 18, y: callRect.minY + 12),
                 font: UIFont.systemFont(ofSize: 16, weight: .heavy),
                 color: v.kind.color)
        drawText(String(localized: "Primary Assessment", bundle: bundle),
                 at: CGPoint(x: callRect.minX + 18, y: callRect.minY + 34),
                 font: UIFont.systemFont(ofSize: 9, weight: .regular),
                 color: report.config.textTertiary)
        _ = drawWrappedText(v.blurb,
                            at: CGPoint(x: callRect.minX + 18, y: callRect.minY + 50),
                            width: callRect.width - 36,
                            font: UIFont.systemFont(ofSize: 11, weight: .regular),
                            color: report.config.textPrimary,
                            lineHeight: 14)
        return y + callRect.height + 18
    }

    /// The three bullet runs, in reading order.
    ///
    /// One parameterised run rather than three near-identical blocks differing
    /// only in title, colour, bullet glyph and cap. The cap ("What's working"
    /// shows five points where the other two show three) is a parameter
    /// rather than a transcription, so it cannot drift.
    private func drawWhatThisMeansBullets(y: CGFloat, contentW: CGFloat, bundle: Bundle) -> CGFloat {
        var y = drawBulletSection(
            title: String(localized: "WHAT'S WORKING", bundle: bundle),
            points: whatsWorkingPoints(), limit: 5, colour: Verdict.good.color,
            glyph: nil, y: y, contentW: contentW
        )
        y = drawBulletSection(
            title: String(localized: "WATCH", bundle: bundle),
            points: whatToWatchPoints(), limit: 3, colour: Verdict.caution.color,
            glyph: nil, y: y, contentW: contentW
        )
        return drawBulletSection(
            title: String(localized: "FOR TOMORROW", bundle: bundle),
            points: forTomorrowPoints(), limit: 3, colour: Verdict.good.color,
            glyph: PDFReadingDirection.bullet, y: y, contentW: contentW
        )
    }

    private func drawWhatThisMeansDisclaimer(y: CGFloat, contentW: CGFloat, bundle: Bundle) {
        // Disclaimer (mirrors recovery PDF)
        let disclaimer = String(localized: "Note: This analysis is for informational purposes only and should not be used as a substitute for professional medical or coaching advice.", bundle: bundle)
        _ = drawWrappedText(disclaimer,
                            at: CGPoint(x: report.config.margin, y: y + 6),
                            width: contentW,
                            font: report.config.captionFont,
                            color: report.config.textTertiary,
                            lineHeight: 11)

    }

    /// One titled run of bullets. `glyph` nil draws a filled dot; a non-nil glyph
    /// (the "→" of the Tomorrow section) is drawn as text instead. Returns the y
    /// it was handed when there is nothing to say, so an empty section pads with
    /// nothing rather than a bare heading.
    private func drawBulletSection(
        title: String,
        points: [String],
        limit: Int,
        colour: UIColor,
        glyph: String?,
        y: CGFloat,
        contentW: CGFloat
    ) -> CGFloat {
        guard !points.isEmpty else { return y }
        drawText(title,
                 at: CGPoint(x: report.config.margin, y: y),
                 font: UIFont.systemFont(ofSize: 11, weight: .bold),
                 color: report.config.primary)
        var y = y + 18
        for point in points.prefix(limit) {
            y = drawBullet(point, colour: colour, glyph: glyph, y: y, contentW: contentW)
        }
        return y + 8
    }

    private func drawBullet(
        _ point: String,
        colour: UIColor,
        glyph: String?,
        y: CGFloat,
        contentW: CGFloat
    ) -> CGFloat {
        let inset: CGFloat = glyph == nil ? 16 : 20
        let markX = report.config.margin + 2
        if let glyph {
            drawText(glyph, at: CGPoint(x: markX, y: y), font: UIFont.systemFont(ofSize: 11, weight: .bold), color: colour)
        } else {
            colour.setFill()
            UIBezierPath(ovalIn: CGRect(x: markX, y: y + 6, width: 5, height: 5)).fill()
        }
        let textX = report.config.margin + inset
        return drawWrappedText(point,
                               at: CGPoint(x: textX, y: y),
                               width: contentW - inset,
                               font: UIFont.systemFont(ofSize: 11, weight: .regular),
                               color: report.config.textPrimary,
                               lineHeight: 14) + 4
    }

    /// "What's working" bullets — pull genuinely positive signals only.
    /// Order: HRR, α1, decoupling, EF.
    func whatsWorkingPoints() -> [String] {
        let bundle = LanguageManager.appBundle
        let meta = report.session.workoutMetadata
        var out: [String] = []
        if let line = hrrWorkingPoint(report.hrrReadings, bundle: bundle) { out.append(line) }
        if let line = alphaWorkingPoint(bundle: bundle) { out.append(line) }
        if let dec = meta?.driftDecouplingPercent, dec <= WorkoutPDFReport.decouplingDriftPercent {
            out.append(String(localized: "Pa:Hr decoupling at \(String(format: "%+.1f%%", locale: LanguageManager.appLocale, dec)) — well coupled, fitness held the workload through the whole session.", bundle: bundle))
        }
        if let ef = meta?.efficiencyFactor, ef * 60 >= Self.strongRunningEfficiency,
           let sport = meta?.sport, [Sport.run, .trailRun, .treadmill].contains(sport) {
            out.append(String(localized: "Efficiency factor \(Self.efficiencyFactorText(ef)) — strong pace-per-beat output, aerobic economy in good shape.", bundle: bundle))
        }
        return out
    }

    private func alphaWorkingPoint(bundle: Bundle) -> String? {
        var out: [String] = []
        let stats = alpha1Stats()
        if stats.totalSec > 60 {
            if stats.secondsAboveAT2 == 0, stats.secondsBetween == 0 {
                out.append(String(localized: "DFA α1 stayed at or above 0.75, below AT1, every minute it was read — easy aerobic-base work.", bundle: bundle))
            } else if stats.effort == .hard {
                let hardMin = stats.secondsAboveAT2 / 60
                out.append(String(localized: "Spent \(hardMin) min above LT2 (α1 < 0.50) — banking VO2max-stimulus minutes.", bundle: bundle))
            } else if stats.effort == .threshold {
                let thrMin = stats.secondsBetween / 60
                out.append(String(localized: "\(thrMin) min in the LT1–LT2 band — productive threshold work.", bundle: bundle))
            }
        }
        return out.first
    }

    /// "Watch" bullets — only fire when there's a real concern. Empty
    /// for textbook-clean sessions. Don't pad.
    func whatToWatchPoints() -> [String] {
        let bundle = LanguageManager.appBundle
        var out: [String] = []
        let meta = report.session.workoutMetadata

        if let dec = meta?.driftDecouplingPercent, dec > WorkoutPDFReport.decouplingDriftPercent {
            if dec >= 7 {
                out.append(String(localized: "Pa:Hr decoupling \(String(format: "%+.1f%%", locale: LanguageManager.appLocale, dec)) is past the 7% threshold — meaningful cardiac drift. Most likely cause: dehydration, heat, or under-fueling for this duration.", bundle: bundle))
            } else {
                out.append(String(localized: "Pa:Hr decoupling \(String(format: "%+.1f%%", locale: LanguageManager.appLocale, dec)) is borderline — fitness mostly held but the second half cost more cardiac output than the first. Worth checking hydration on similar efforts.", bundle: bundle))
            }
        }
        if let one = report.hrrReadings?.gradedAtOneMinute, one.drop < 12, one.drop > 0 {
            out.append(String(localized: "HRR drop only \(one.drop) bpm — sub-threshold for normal vagal reactivation. If you see this across multiple sessions, look at sleep, hydration, or accumulated fatigue.", bundle: bundle))
        }
        if report.userMaxHR > 0,
           let peak = meta?.samples?.compactMap({ $0.heartRate }).max(),
           Double(peak) / Double(report.userMaxHR) > 1.02 {
            out.append(String(localized: "Peak HR \(peak) bpm exceeded your configured max (\(report.userMaxHR)) — consider updating HRmax in Settings. With the max set too low, TRIMP is over-counted and HRSS is distorted.", bundle: bundle))
        }
        return out
    }

    /// "For tomorrow" — specific actions only. Don't lecture. Don't
    /// give generic "rest" advice when the report.session was easy.
    func forTomorrowPoints() -> [String] {
        let bundle = LanguageManager.appBundle
        let meta = report.session.workoutMetadata
        let stats = alpha1Stats()
        var out: [String] = []
        if stats.totalSec > 60 { out.append(tomorrowEffortAdvice(stats: stats, bundle: bundle)) }
        if let dec = meta?.driftDecouplingPercent, dec > WorkoutPDFReport.decouplingDriftPercent {
            out.append(String(localized: "Decoupling was elevated — front-load fluids and carbs earlier in the next long effort. If heat was a factor, shift the start time earlier.", bundle: bundle))
        }
        // Same gate as the "Watch" bullet: a zero or negative drop is a
        // capture problem, not a low recovery.
        if let one = report.hrrReadings?.gradedAtOneMinute, one.drop < 12, one.drop > 0 {
            out.append(String(localized: "Low HRR worth a check — sleep, hydration, alcohol the night before? Pattern over 3+ sessions matters more than any single reading.", bundle: bundle))
        }
        return out
    }

    /// What tomorrow should look like, given how hard today actually was.
    private func tomorrowEffortAdvice(stats: Alpha1Stats, bundle: Bundle) -> String {
        if stats.effort == .hard {
            return String(localized: "Hard interval work today — tomorrow is recovery. Easy 30-45 min Z2 or full rest; let HRV reset before the next quality session.", bundle: bundle)
        }
        if stats.effort == .threshold {
            return String(localized: "Threshold session today — tomorrow easy aerobic only (Z1-Z2, 30-60 min). Two consecutive threshold days rarely produces extra adaptation.", bundle: bundle)
        }
        if stats.secondsBelowAT1 > Self.longAerobicSeconds {
            return longAerobicAdvice(bundle: bundle)
        }
        return String(localized: "Light session — no recovery debt. Train as planned tomorrow.", bundle: bundle)
    }

    /// More than 20 minutes below AT1 counts as a long aerobic session: a
    /// product rule, not a published cut-off.
    static let longAerobicSeconds = 1_200

    /// Tomorrow after a long easy session, from the training-load balance
    /// with this session counted (`balanceAfterWorkout`), shown with its
    /// value: below the heavy-fatigue line (`TrainingAdviceGate.heavyFatigueTSB`)
    /// tomorrow stays easy; otherwise either an easy day or a quality session
    /// fits. The line is judged on the whole number shown. Without a saved
    /// snapshot it says so instead of naming a TSB.
    func longAerobicAdvice(bundle: Bundle) -> String {
        guard let tsb = balanceAfterWorkout(), tsb.isFinite else {
            return String(localized: "Long aerobic session — no training-load balance (TSB) was saved with it, so let tomorrow morning's reading choose between another easy day and a quality session.", bundle: bundle)
        }
        let whole = tsb.rounded()
        let shown = String(format: "%+.0f", locale: LanguageManager.appLocale, whole)
        if whole < TrainingAdviceGate.heavyFatigueTSB {
            return String(localized: "Long aerobic session; with it counted, your training-load balance (TSB) is \(shown) — heavy accumulated fatigue, so keep tomorrow easy.", bundle: bundle)
        }
        return String(localized: "Long aerobic session; with it counted, your training-load balance (TSB) is \(shown) — either another easy day or a quality session tomorrow is sustainable.", bundle: bundle)
    }

    /// The balance tomorrow starts from (`TrainingLoadSeries.afterWorkout`);
    /// nil without a saved snapshot.
    func balanceAfterWorkout() -> Double? {
        report.session.trainingSnapshot.map { TrainingLoadSeries.afterWorkout($0, load: report.workoutLoad).tsb }
    }
}

/// Read against the bands only when measured from Stop (`gradedAtOneMinute`).
private func hrrWorkingPoint(_ hrr: [HRRSample]?, bundle: Bundle) -> String? {
    var out: [String] = []
    if let one = hrr?.gradedAtOneMinute {
        if one.drop >= 25 {
            out.append(String(localized: "HRR drop of \(one.drop) bpm in the first minute — a fast recovery, typical of well-trained aerobic athletes.", bundle: bundle))
        } else if one.drop >= 18 {
            out.append(String(localized: "HRR drop of \(one.drop) bpm in 60 s — strong vagal reactivation, in line with a fit aerobic athlete.", bundle: bundle))
        } else if one.drop >= 12 {
            out.append(String(localized: "HRR drop of \(one.drop) bpm in 60 s — at or above the 12 bpm convention.", bundle: bundle))
        }
    }
    return out.first
}

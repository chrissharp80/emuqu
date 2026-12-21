// The methodology appendix page and the sections it lists.

import CoreGraphics
import CoreLocation
import Foundation
import MapKit
import PDFKit
import UIKit

extension WorkoutPDFPhysiologyPages {
    func drawMethodologyPage(ctx: UIGraphicsPDFRendererContext) {
        PDFReadingDirection.beginPage(ctx)
        var y = report.config.margin
        let contentW = report.config.pageSize.width - 2 * report.config.margin
        drawPageTitle(String(localized: "METHODOLOGY", bundle: LanguageManager.appBundle), at: &y)
        let bodyFont = UIFont.systemFont(ofSize: 9, weight: .regular)
        for (title, body) in methodologySections(bundle: LanguageManager.appBundle) {
            ensureRoom(14 + PDFPagePrimitives.wrappedTextHeight(body, width: contentW, font: bodyFont, lineHeight: 12) + 12, y: &y, ctx: ctx)
            renderer.drawSectionHeading(title.uppercased(), at: &y)
            y = renderer.drawWrappedText(
                body,
                at: CGPoint(x: report.config.margin, y: y),
                width: contentW,
                font: bodyFont,
                color: report.config.textPrimary,
                lineHeight: 12
            )
            y += 8
        }
        renderer.drawFooter()
    }

    /// Every formula the report uses, cited — and the ones it deliberately
    /// does not, with the reason.
    func methodologySections(bundle: Bundle) -> [(String, String)] {
        methodologyLoadSections(bundle: bundle) + methodologyAnchorSections(bundle: bundle)
    }

    /// Training load, threshold proxy and drift.
    private func methodologyLoadSections(bundle: Bundle) -> [(String, String)] {
        [
            (String(localized: "TRIMP — Banister (1991)", bundle: bundle),
             String(localized: "Continuous training-impulse integration on heart-rate reserve.\nTRIMP = Σ (duration_min × HRR × A·e^(b·HRR))\nwhere HRR = (HR − HR_rest) / (HR_max − HR_rest); A = 0.64, b = 1.92 (male) or A = 0.86, b = 1.67 (female) from Banister's sex-split lactate–HR regressions. Range 0–4.37 TRIMP/min (male), 0–4.57 (female).", bundle: bundle)),
            (String(localized: "HRSS — heart-rate stress score", bundle: bundle),
             String(localized: """
                 HRSS = session_TRIMP / TRIMP_1hr_at_LTHR × 100.
                 One hour at lactate-threshold heart rate scores 100, the same scale as the power- and MET-based \
                 loads, so they share one training-load series. Reference implementation in fellrnr.com and intervals.icu.
                 """, bundle: bundle)),
            (String(localized: "DFA α1 — Rogers & Gronwald", bundle: bundle),
             String(localized: "Detrended Fluctuation Analysis short-term scaling exponent (Peng 1995) computed on a rolling 2-minute RR window, recomputed every 20 s with Kubios-style ectopic-beat filtering + linear interpolation before DFA. α1 ≈ 0.75 is a proxy for the first ventilatory threshold (LT1/VT1), with individual error of roughly ±10 bpm; the ≈ 0.50 link to the second threshold is weaker. Evidence: Rogers 2021 (PMC7845545); later cohorts agree less closely.", bundle: bundle)),
            (String(localized: "Pa:Hr decoupling", bundle: bundle),
             String(localized: "First-half vs second-half ratio of (pace ÷ HR). Values < 5 % indicate aerobic stability; > 7 % suggests cardiac drift from hydration / fuel / heat demand.", bundle: bundle))
        ]
    }

    /// Elevation, anchors, filters, and what is deliberately left out.
    private func methodologyAnchorSections(bundle: Bundle) -> [(String, String)] {
        [
            (String(localized: "Elevation", bundle: bundle),
             String(localized: """
                 Primary source: CMAltimeter barometric altitude (±0.5 m). Fallback for retroactive \
                 computation on GPS-only sessions: OpenTopoData terrain models (USGS NED 10 m in the US, \
                 SRTM 30 m elsewhere) with a 15 m sustained-climb threshold.
                 """, bundle: bundle)),
            (String(localized: "LTHR estimation", bundle: bundle),
             String(localized: """
                 User-override preferred (Friel 30-min time-trial protocol). Default fallback 0.88 × HRmax — \
                 midpoint of Friel's 85–90 % band for fit endurance athletes. α1-derived LT1 estimate \
                 (Rogers 2021) is shown each session as a separate aerobic-threshold marker; it does not set LTHR.
                 """, bundle: bundle))
        ] + methodologyFilterSections(bundle: bundle)
    }

    /// The cadence filter, and the methods deliberately not used.
    private func methodologyFilterSections(bundle: Bundle) -> [(String, String)] {
        [
            (String(localized: "Cadence filter", bundle: bundle),
             String(localized: "Sport-aware physiological cap: walks / hikes 125 spm, runs 220, bikes 140 RPM. Below cap, trailing-15-sample check against preceding 30-sample median with 1.5× threshold drops foot-pod artefacts.", bundle: bundle)),
            (String(localized: "Methods not used, and why", bundle: bundle),
             String(localized: """
                 Lucia TRIMP (2003) — published but no dose-response validation. Stagno modified TRIMP — validated for team sports only. \
                 Individualized TRIMP (Manzi 2009) — requires incremental blood-lactate testing; out of reach without lab access.
                 """, bundle: bundle))
        ]
    }
}

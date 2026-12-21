import Charts
import CoreLocation
import MapKit
import SwiftUI

/// The α1 report card of the post-workout summary: the α1 chart with its
/// ectopic-shadow marks, the plain-English summary, the band totals and the
/// α1-banded route map.
///
/// Deliberately not a `View`: it returns view trees into
/// `FitnessPostSummaryView`'s body, so SwiftUI view identity, animation and
/// `@State` stay those of the host view.
@MainActor
struct Alpha1ReportCards {
    /// The session, kept on the heap: held inline it is several kilobytes,
    /// copied into every Debug frame that builds one of these, and a screen
    /// that builds several at once can run out the main-thread stack
    /// (`ViewSizeTests`).
    private let sessionBox: HeapValue<HRVSession>
    /// Where computed α1 stats are kept between renders.
    let statsCache: Alpha1StatsCache

    init(session: HRVSession, statsCache: Alpha1StatsCache) {
        sessionBox = HeapValue(session)
        self.statsCache = statsCache
    }

    var session: HRVSession { sessionBox.value }
}

// MARK: - The α1 card: hero line, chart with threshold rules and ectopic-shadow marks, stats row,
// plain-English summary and explainer
//
// Design contract: every card degrades gracefully. If the source data is
// missing, the card returns an empty view — so a short indoor walk doesn't
// get peppered with "— — —" placeholders.

extension Alpha1ReportCards {
    /// The α1 timeline is the physiological centerpiece of this report.
    /// Renders:
    ///   • A HERO line: this session's aerobic-threshold story in plain
    ///     English ("all easy" / LT1 reached at minute 14 / above AT2 for
    ///     12 min) so the meaning is immediate, no physiology lookup needed.
    ///   • The α1 curve over time with AT1 (0.75, aerobic threshold) and
    ///     AT2 (0.50, anaerobic threshold) reference lines. Y domain
    ///     auto-scales to the actual data range — a hardcoded 0.2-1.3
    ///     silently clips any α1 reading above 1.3 (very common for easy
    ///     walks where α1 runs 1.5-2.0+).
    ///   • Average / max / min α1 stats so the reader can see not just
    ///     distribution but variability.
    ///
    /// Band interpretation validated against lab lactate by
    /// Rogers & Gronwald 2021 (PMC7845545): α1 ≈ 0.75 ≈ LT1; α1 ≈ 0.50
    /// ≈ LT2. We surface α1 as the primary fitness-tab readout because
    /// it's the single number that captures "what was the physiological
    /// cost of this effort" — HR tells you "how hard did it feel in
    /// bpm terms," α1 tells you "which metabolic regime were you in."
    @ViewBuilder
    var alpha1ReportCard: some View {
        let samples = session.workoutMetadata?.samples ?? []
        let alphaPoints = alpha1Points(samples)
        if alphaPoints.count >= 3 {
            alpha1ReportBody(samples: samples, alphaPoints: alphaPoints)
        }
    }

    private func alpha1ReportBody(
        samples: [WorkoutSample],
        alphaPoints: [(x: Double, y: Double)]
    ) -> some View {
        let stats = alpha1Stats(samples: samples)
        let ectopicShadows = Self.ectopicShadows(in: samples)
        return VStack(alignment: .leading, spacing: 10) {
            alpha1Hero(stats: stats)
            alpha1StatsRow(stats: stats, sampleCount: alphaPoints.count)
            alpha1Chart(alphaPoints: alphaPoints, ectopicShadows: ectopicShadows)
            // Time-distribution summary.
            Text(stats.distributionLabel)
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
            ectopicShadowFooter(ectopicShadows)
            alpha1Explainer
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func alpha1Hero(stats: Alpha1Stats) -> some View {
        let plain = alpha1PlainEnglishSummary(stats: stats)
        return VStack(alignment: .leading, spacing: 4) {
            Text(String(localized: "DFA α1 — aerobic-threshold story", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            Text(plain)
                .font(.body.weight(.medium))
                .foregroundStyle(AppTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Auto-scale the Y domain to include the data range PLUS headroom for the
    /// AT1 line at 0.75 and the AT2 line at 0.50 even if the user never crossed
    /// them. Lower bound clamps at 0.3 (well below AT2), upper at 1.3 (so the
    /// AT1 annotation has space), growing as needed.
    ///
    /// X is clamped to the session duration — otherwise Chart auto-scales to
    /// round-number ticks (75 min on a 63 min walk) and the curve floats in dead
    /// space on the right.
    private func alpha1Chart(
        alphaPoints: [(x: Double, y: Double)],
        ectopicShadows: [EctopicShadow]
    ) -> some View {
        // From every plotted point, artifact dips included: a range built from
        // the cleaned stats clipped the dips the chart still draws.
        let minY = min(0.3, (alphaPoints.map(\.y).min() ?? 0.5) - 0.1)
        let maxY = max(1.3, (alphaPoints.map(\.y).max() ?? 1.0) + 0.15)
        return Chart {
            thresholdRules
            alpha1Line(alphaPoints)
            ectopicShadowMarks(ectopicShadows)
        }
        .chartYScale(domain: minY ... maxY)
        .chartXScale(domain: 0 ... max(1, alphaPoints.last?.x ?? 1))
        .chartYAxis {
            AxisMarks(position: .leading)
        }
        .frame(height: 150)
        .summaryChartAccessibility(String(localized: "DFA α1 — aerobic-threshold story", bundle: LanguageManager.appBundle))
    }

    @ChartContentBuilder
private var thresholdRules: some ChartContent {
        RuleMark(y: .value("AT1", HRVConstants.DFA.alpha1AerobicThreshold))
            .foregroundStyle(AppTheme.sage.opacity(0.9))
            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            .annotation(position: .top, alignment: .leading) {
                Text(String(localized: "AT1 · aerobic threshold", bundle: LanguageManager.appBundle))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AppTheme.sageText)
            }
        RuleMark(y: .value("AT2", HRVConstants.DFA.alpha1AnaerobicThreshold))
            .foregroundStyle(.orange.opacity(0.9))
            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            .annotation(position: .top, alignment: .leading) {
                Text(String(localized: "AT2 · anaerobic threshold", bundle: LanguageManager.appBundle))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.orange)
            }
}

    /// Beat-artifact markers. Previous iteration put a
    /// PointMark at the deepest point of the dip with a
    /// `.bottom` annotation, which collided with the AT2
    /// threshold line and rendered the label unreadable.
    /// Put the mark at the TOP of the chart with a thin
    /// neutral rule dropping to the dip value — visually
    /// unambiguous ("this dip is labelled"), no collision
    /// with the threshold lines.
    ///
    /// Neutral grey and a plain word, not an orange warning triangle: the
    /// mark is a data-cleaning note (one beat the analysis set aside), and a
    /// timestamped warning glyph reads as heart-rhythm event detection, which
    /// this app does not do.
    private func ectopicShadowMarks(_ ectopicShadows: [EctopicShadow]) -> some ChartContent {
        ForEach(Array(ectopicShadows.enumerated()), id: \.offset) { _, event in
            RuleMark(x: .value("Beat artifact", Double(event.offsetSec) / 60.0))
                .foregroundStyle(AppTheme.textTertiary.opacity(0.5))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 2]))
                .annotation(position: .top, alignment: .center, spacing: 2) { ectopicTag }
        }
    }

    private var ectopicTag: some View {
        Text(String(localized: "beat artifact", bundle: LanguageManager.appBundle))
            .font(.caption2.weight(.medium))
            .foregroundStyle(AppTheme.textSecondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(AppTheme.sectionTint)
            )
    }

    /// What α1 is and why it matters — right on the card, so the user doesn't
    /// have to hunt through the Help Center.
    private var alpha1Explainer: some View {
        Text(String(localized: "α1 reflects how organised your heartbeat variability is during exercise. Higher = more parasympathetic / below aerobic threshold; lower = more sympathetic / above threshold. The 0.75 crossing closely matches lab-measured LT1 (Rogers & Gronwald 2021).", bundle: LanguageManager.appBundle))
            .font(.caption2)
            .foregroundStyle(AppTheme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Turn the raw stats into a sentence a non-physiologist understands.
    private func alpha1PlainEnglishSummary(stats: Alpha1Stats) -> String {
        let totalMin = stats.totalSec / 60
        guard stats.totalSec >= 60 else {
            return String(localized: "Not enough clean RR data to characterise your α1 this session.", bundle: LanguageManager.appBundle)
        }
        let easyMin = stats.secondsBelowAT1 / 60
        let threshMin = stats.secondsBetween / 60
        let hardMin = stats.secondsAboveAT2 / 60
        // Purely easy (α1 stayed ≥ 0.75 the whole time) — most likely for a walk.
        if stats.secondsBetween == 0, stats.secondsAboveAT2 == 0 {
            return String(localized: "You stayed below aerobic threshold for the full \(totalMin) min — pure Zone-2 base work, α1 never crossed 0.75. Ideal aerobic-base session.", bundle: LanguageManager.appBundle)
        }
        // Purely hard (α1 never recovered above AT2).
        if stats.secondsBelowAT1 == 0, stats.secondsBetween == 0 {
            return String(localized: "You were above anaerobic threshold the entire session (\(totalMin) min at α1 < 0.50). Very hard physiological cost — short, intense efforts only.", bundle: LanguageManager.appBundle)
        }
        // First AT1 crossing tells the transition story.
        if let cross = stats.firstAT1Crossing {
            return alpha1CrossingSentence(cross: cross, easyMin: easyMin, threshMin: threshMin, hardMin: hardMin)
        }
        return String(localized: "Easy \(easyMin)m · Threshold \(threshMin)m · Above AT2 \(hardMin)m.", bundle: LanguageManager.appBundle)
    }

    /// The transition story, told from the first sustained AT1 crossing.
    private func alpha1CrossingSentence(cross: (offsetSec: Int, hr: Int?), easyMin: Int, threshMin: Int, hardMin: Int) -> String {
        let mm = cross.offsetSec / 60, ss = cross.offsetSec % 60
        let hrPhrase = cross.hr.map { String(localized: " at HR \($0) bpm", bundle: LanguageManager.appBundle) } ?? ""
        // The minutes are session totals, not one stretch after the crossing,
        // so the sentence says "in all" rather than "stayed".
        let secs = String(format: "%02d", ss)
        if hardMin > 0 {
            return String(localized: "You crossed aerobic threshold at \(mm):\(secs)\(hrPhrase). In all, \(threshMin + hardMin) min at threshold or above, \(hardMin) min of it above anaerobic threshold.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "You crossed aerobic threshold at \(mm):\(secs)\(hrPhrase). In all, \(easyMin) min easy and \(threshMin) min at threshold.", bundle: LanguageManager.appBundle)
    }
}

/// Don't hide the first ~2 minutes of α1
/// even though the rolling DFA buffer is still filling — it's real
    /// data, the user lived through it, hiding it would be dishonest. Instead
/// we LABEL the short-lived dips as beat-artifact events (a neutral
/// "beat artifact" tag on the chart,
/// plus a one-line footer explaining what that means). The
/// threshold-crossing detectors (LT1 card, narrative, band stats)
/// already have a warmup + 180 s sustain guard so those dips can
/// never drive a lie like "you crossed LT1 at 4:00 on a 120 bpm
/// walk." The chart shows the truth; the analysis is still robust.
private func alpha1Points(_ samples: [WorkoutSample]) -> [(x: Double, y: Double)] {
    samples.compactMap { s in
        guard let a = s.alpha1 else { return nil }
        return (Double(s.offsetSec) / 60.0, a)
    }
}

@MainActor
private func alpha1StatsRow(stats: Alpha1ReportCards.Alpha1Stats, sampleCount: Int) -> some View {
    HStack(spacing: 18) {
        alpha1StatBlock(
            label: String(localized: "avg", bundle: LanguageManager.appBundle),
            value: stats.avgAlpha1.map { String(format: "%.2f", locale: LanguageManager.appLocale, $0) } ?? "—"
        )
        alpha1StatBlock(
            label: String(localized: "max", bundle: LanguageManager.appBundle),
            value: stats.maxAlpha1.map { String(format: "%.2f", locale: LanguageManager.appLocale, $0) } ?? "—"
        )
        alpha1StatBlock(
            label: String(localized: "min", bundle: LanguageManager.appBundle),
            value: stats.minAlpha1.map { String(format: "%.2f", locale: LanguageManager.appLocale, $0) } ?? "—"
        )
        alpha1StatBlock(
            label: String(localized: "samples", bundle: LanguageManager.appBundle),
            value: "\(sampleCount)"
        )
    }
}

/// One line per run of readings (`SeriesRuns`): a stretch whose α1 was
/// cleared (a dropout, a rejected window) is left open rather than bridged.
private func alpha1Line(_ alphaPoints: [(x: Double, y: Double)]) -> some ChartContent {
    let runs = SeriesRuns.runs(of: alphaPoints.map(\.x), maxGap: SeriesRuns.workoutMaxGapMinutes)
    return ForEach(Array(alphaPoints.enumerated()), id: \.offset) { index, pt in
        LineMark(
            x: .value("Minutes", pt.x),
            y: .value("α1", pt.y),
            series: .value("Run", runs[index])
        )
        .foregroundStyle(AppTheme.dustyRose)
        .interpolationMethod(.monotone)
    }
}

/// Beat-artifact footer — tells the user what the grey
/// marks on the chart mean, in plain English, without burying
/// the info in a help article.
@ViewBuilder
@MainActor
private func ectopicShadowFooter(_ ectopicShadows: [Alpha1ReportCards.EctopicShadow]) -> some View {
    if !ectopicShadows.isEmpty {
        let count = ectopicShadows.count
        let timeList = ectopicShadows
            .prefix(3)
            .map { String(format: "%d:%02d", $0.offsetSec / 60, $0.offsetSec % 60) }
            .joined(separator: ", ")
        let countLabel = count == 1
            ? String(localized: "1 beat-artifact dip", bundle: LanguageManager.appBundle)
            : String(localized: "\(count) beat-artifact dips", bundle: LanguageManager.appBundle)
        let timeLabel = count <= 3 ? timeList : "\(timeList)…"
        Text(String(localized: "\(countLabel) at \(timeLabel). One irregular or mis-detected beat left in the data pulls α1's 120-second rolling window down for about the window's length, producing a short dip that isn't a real threshold crossing. These dips are a data-cleaning note, not a heart-rhythm finding: they are excluded from LT1 / threshold detection and marked here so you can see where they were.", bundle: LanguageManager.appBundle))
            .font(.caption2)
            .foregroundStyle(AppTheme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
private func alpha1StatBlock(label: String, value: String) -> some View {
    VStack(alignment: .leading, spacing: 1) {
        Text(label.uppercased())
            .font(.caption2.weight(.semibold))
            .foregroundStyle(AppTheme.textTertiary)
        Text(value)
            .font(.title3.monospacedDigit().weight(.semibold))
            .foregroundStyle(AppTheme.textPrimary)
    }
}

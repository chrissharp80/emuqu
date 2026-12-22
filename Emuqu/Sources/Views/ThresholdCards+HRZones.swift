// The HR-zone distribution card: time in Zones 1-5 against the user's max
// HR as a stacked bar, a legend and a one-line reading of the dominant zone.

import SwiftUI

extension ThresholdCards {
    /// Time spent in each of Zones 1-5 as a stacked horizontal bar. Uses the
    /// USER's max HR (not session peak) so the same walk gives a consistent
    /// zone readout across sessions. The seconds are the exported PDF's
    /// (`WorkoutPDFRenderer.hrZoneSeconds`), so a dropout is not credited as
    /// zone time and the card and the PDF show the same minutes.
    @ViewBuilder
    var hrZoneDistributionCard: some View {
        let zoneSecs = WorkoutPDFRenderer.hrZoneSeconds(samples: session.workoutMetadata?.samples ?? [],
                                                        maxHR: settings.userMaxHR)
        let total = zoneSecs.reduce(0, +)
        if total > 0 {
            zoneDistributionBody(zoneSecs: zoneSecs, total: total)
        }
    }

    private func zoneDistributionBody(zoneSecs: [Int], total: Int) -> some View {
        let dominantZone = (zoneSecs.enumerated().max(by: { $0.element < $1.element })?.offset ?? 0) + 1
        return VStack(alignment: .leading, spacing: 10) {
            zoneCardHeader(dominantZone: dominantZone,
                           dominantPct: Int((Double(zoneSecs[dominantZone - 1]) / Double(total) * 100).rounded()))
            zoneStackedBar(zoneSecs: zoneSecs, total: total)
            zoneLegend(zoneSecs: zoneSecs)
            // Narrative: what the zone distribution means
            Text(zoneNarrative(zoneSecs: zoneSecs, dominant: dominantZone))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
    }

    private func zoneStackedBar(zoneSecs: [Int], total: Int) -> some View {
        GeometryReader { geo in
            zoneBarSegments(zoneSecs: zoneSecs, total: total, width: geo.size.width)
        }
        .frame(height: 14)
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    /// Only zones with time in them get a segment, and the gaps between
    /// segments come out of the width first, so the bar fills its frame
    /// exactly.
    private func zoneBarSegments(zoneSecs: [Int], total: Int, width: CGFloat) -> some View {
        let active = zoneSecs.indices.filter { zoneSecs[$0] > 0 }
        let usable = max(0, width - CGFloat(max(0, active.count - 1)) * 2)
        return HStack(spacing: 2) {
            ForEach(active, id: \.self) { idx in
                Rectangle()
                    .fill(zoneColor(idx: idx))
                    .frame(width: total > 0 ? usable * Double(zoneSecs[idx]) / Double(total) : 0)
            }
        }
    }

    /// Per-zone labels — zones with no time in them are omitted.
    private func zoneLegend(zoneSecs: [Int]) -> some View {
        let maxHR = settings.userMaxHR
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(0 ..< 5, id: \.self) { idx in
                zoneLegendRow(idx: idx, secs: zoneSecs[idx], maxHR: maxHR)
            }
        }
    }

    @ViewBuilder
    private func zoneLegendRow(idx: Int, secs: Int, maxHR: Int) -> some View {
        if secs > 0 {
            HStack(spacing: 6) {
                Circle().fill(zoneColor(idx: idx)).frame(width: 8, height: 8)
                Text("Z\(idx + 1)")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textSecondary)
                Text(zoneRangeLabel(idx: idx, maxHR: maxHR))
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textTertiary)
                Spacer()
                Text(String(localized: "\(secs / 60)m \(secs % 60)s", bundle: LanguageManager.appBundle))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(AppTheme.textSecondary)
            }
        }
    }

    /// Plain-English interpretation of the zone distribution — matches
    /// the morning cards' pattern of "big number + what it means".
    func zoneNarrative(zoneSecs: [Int], dominant: Int) -> String {
        switch dominant {
        case 1: return String(localized: "Recovery or warm-up effort. Zone 1 builds aerobic base without fatigue cost.", bundle: LanguageManager.appBundle)
        case 2: return String(localized: "Zone-2 base endurance work — improves mitochondrial density and fat oxidation.", bundle: LanguageManager.appBundle)
        case 3: return String(localized: "Tempo work — moderately hard, 70–80% of your max heart rate.", bundle: LanguageManager.appBundle)
        case 4: return String(localized: "Hard, sustained work near race pace — 80–90% of your max heart rate.", bundle: LanguageManager.appBundle)
        case 5: return String(localized: "VO₂max territory. High physiological cost — short efforts only.", bundle: LanguageManager.appBundle)
        default: return ""
        }
    }

    /// The app's colour for the zone at index `idx` (0 = Z1), the one every
    /// other zone display uses (`HRZone.color`).
    func zoneColor(idx: Int) -> Color {
        (HRZone(rawValue: idx + 1) ?? .z5).color
    }

    /// Z5 is open-ended (90 % of max HR and up), so it reads "≥ N bpm".
    func zoneRangeLabel(idx: Int, maxHR: Int) -> String {
        let lows = [0.50, 0.60, 0.70, 0.80, 0.90]
        let highs = [0.60, 0.70, 0.80, 0.90]
        let lo = Int((lows[idx] * Double(maxHR)).rounded())
        guard idx < highs.count else { return "≥\(lo) bpm" }
        let hi = Int((highs[idx] * Double(maxHR)).rounded())
        return "\(lo)–\(hi) bpm"
    }
}

/// Morning-parity header: all-caps tracked label + trailing badge.
@MainActor
private func zoneCardHeader(dominantZone: Int, dominantPct: Int) -> some View {
    HStack {
        Image(systemName: "chart.bar.fill")
            .font(.caption.weight(.semibold))
            .foregroundStyle(AppTheme.terracotta)
        Text(String(localized: "HR ZONE DISTRIBUTION", bundle: LanguageManager.appBundle))
            .font(.caption.weight(.bold))
            .tracking(1.2)
            .foregroundStyle(AppTheme.textTertiary)
        Spacer()
        Text(String(localized: "mostly Z\(dominantZone) · \(dominantPct)%", bundle: LanguageManager.appBundle))
            .font(.caption.weight(.semibold))
            .foregroundStyle(AppTheme.textSecondary)
    }
}

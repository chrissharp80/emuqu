import SwiftUI

/// Training readiness gauge showing how ready the athlete is for today's
/// session, combining recovery score with current day's accumulated load.
struct TrainingReadinessCard: View {
    let recoveryScore: Double
    let trainingContext: TrainingContext?
    /// The load the shared training advice gate reads for the label and the
    /// message. The caller passes the same load the recovery card above reads
    /// (`TrainingAdviceGate.Load.preferring(live:frozen:)`), so a live load
    /// that differs from the frozen context cannot make the two cards give
    /// contradicting advice.
    let adviceLoad: TrainingAdviceGate.Load?
    /// Frozen readiness (0-10 scale) from acceptance. When provided, the card
    /// displays this value directly instead of recomputing from training metrics.
    /// This ensures history always matches the dashboard's acceptance-time value.
    var frozenReadiness: Double?

    private func label(_ readiness: Double) -> String {
        ReadinessScoring.displayReadinessLabel(for: readiness, recoveryScore: recoveryScore, load: adviceLoad)
    }

    /// Readiness on 0-10 scale (frozen or computed). The recompute is the
    /// morning one: no TRIMP yet today and the context's ATL as the morning
    /// ATL, so no fatigue-dissipation gain.
    private var computedReadiness: Double {
        Self.readiness(recoveryScore: recoveryScore, trainingContext: trainingContext, frozenReadiness: frozenReadiness)
    }

    /// The card's readiness, for the dashboard's Readiness chip to show the
    /// same number.
    static func readiness(recoveryScore: Double, trainingContext: TrainingContext?, frozenReadiness: Double?) -> Double {
        if let frozen = frozenReadiness { return frozen }
        let ctl = trainingContext?.ctl ?? 0
        let atlVal = trainingContext?.atl ?? 0
        let r100 = ReadinessScoring.calculateReadiness(
            recoveryScore: recoveryScore,
            todayTrimp: 0,
            ctl: ctl,
            atl: atlVal,
            morningATL: atlVal,
            acuteChronicRatio: trainingContext?.acuteChronicRatio
        )
        return RecoveryScoreCalculator.toTenScale(r100)
    }

    var body: some View {
        let readiness = computedReadiness
        let readiness100 = readiness * 10.0
        let readinessColor = AppTheme.readinessColor(readiness)
        return VStack(alignment: .leading, spacing: 10) {
            readinessHeader(readiness, readinessColor)
            readinessGauge(readiness, readiness100, readinessColor)
            readinessMessage(readiness)
        }
        .padding()
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Training readiness: \(String(format: "%.1f", locale: LanguageManager.appLocale, readiness)) out of 10, \(label(readiness))", bundle: LanguageManager.appBundle))
    }

    private func readinessHeader(_ readiness: Double, _ readinessColor: Color) -> some View {
        HStack {
            Image(systemName: "bolt.fill")
                .foregroundColor(readinessColor)
            Text(String(localized: "TRAINING READINESS", bundle: LanguageManager.appBundle))
                .font(.caption.weight(.semibold))
                .foregroundColor(AppTheme.textTertiary)
                .tracking(1)
            Spacer()
            Text(verbatim: label(readiness))
                .font(.subheadline.weight(.bold))
                .foregroundColor(AppTheme.readinessColor(
                    label: ReadinessScoring.readinessLabel(for: readiness, recoveryScore: recoveryScore, load: adviceLoad)
                ))
        }
    }

    /// Score + gauge (FITIV-style — big number + thick gradient bar).
    private func readinessGauge(
        _ readiness: Double,
        _ readiness100: Double,
        _ readinessColor: Color
    ) -> some View {
        HStack(spacing: 14) {
            Text(String(format: "%.1f", locale: LanguageManager.appLocale, readiness))
                .scaledFont(size: 38, weight: .bold, design: .default)
                .foregroundColor(readinessColor)
            readinessBarColumn(readiness100)
        }
    }

    private func readinessBarColumn(_ readiness100: Double) -> some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                readinessBar(geo: geo, readiness100: readiness100)
            }
            .frame(height: 20)
            zoneLabels
        }
    }

    /// Zone boundaries aligned with the label thresholds (0–100 scale):
    /// Rest 0–20, Fatigued 20–45, Moderate 45–70, Ready 70–100.
    private func readinessBar(geo: GeometryProxy, readiness100: Double) -> some View {
        ZStack(alignment: .leading) {
            zoneBackground(geo: geo)
            zoneFill(geo: geo, readiness100: readiness100)
            indicatorDot(geo: geo, readiness100: readiness100)
        }
    }

    /// The four bands as shares of the 0-100 bar, for the card and the
    /// dashboard's readiness strip: Rest, Fatigued, Moderate, Ready.
    static let zoneShares: [Double] = [0.20, 0.25, 0.25, 0.30]
    @MainActor static var zoneColors: [Color] { [AppTheme.dustyRose, AppTheme.terracotta, AppTheme.softGold, AppTheme.sage] }

    /// Background zones, widths 20% / 25% / 25% / 30%.
    private func zoneBackground(geo: GeometryProxy) -> some View {
        HStack(spacing: 0) {
            ForEach(Self.zoneShares.indices, id: \.self) { index in
                Rectangle().fill(Self.zoneColors[index].opacity(0.3))
                    .frame(width: geo.size.width * Self.zoneShares[index])
            }
        }
        .frame(height: 14)
        .cornerRadius(7)
    }

    /// Coloured fill, positioned on the same 0–100 scale as the labels.
    private func zoneFill(geo: GeometryProxy, readiness100: Double) -> some View {
        let fill = min(max(readiness100, 0), 100) / 100.0
        return HStack(spacing: 0) {
            zoneFillSegment(geo: geo, fill: fill, from: 0, width: 0.20, color: AppTheme.dustyRose)
            zoneFillSegment(geo: geo, fill: fill, from: 0.20, width: 0.25, color: AppTheme.terracotta)
            zoneFillSegment(geo: geo, fill: fill, from: 0.45, width: 0.25, color: AppTheme.softGold)
            zoneFillSegment(geo: geo, fill: fill, from: 0.70, width: 0.30, color: AppTheme.sage)
        }
        .frame(height: 14)
        .cornerRadius(7)
    }

    @ViewBuilder
    private func zoneFillSegment(
        geo: GeometryProxy,
        fill: Double,
        from: Double,
        width: Double,
        color: Color
    ) -> some View {
        if fill > from {
            Rectangle().fill(color)
                .frame(width: geo.size.width * min(fill - from, width))
        }
    }

    private func indicatorDot(geo: GeometryProxy, readiness100: Double) -> some View {
        let position = min(max(readiness100, 0), 100) / 100.0
        return Circle()
            .fill(.white)
            .frame(width: 20, height: 20)
            .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
            .offset(x: geo.size.width * position - 10)
    }

    /// Zone labels (bigger, bolder).
    private var zoneLabels: some View {
        HStack {
            Text(String(localized: "Rest", bundle: LanguageManager.appBundle)).font(.caption.weight(.medium)).foregroundColor(AppTheme.dustyRoseText)
            Spacer()
            Text(String(localized: "Fatigued", bundle: LanguageManager.appBundle)).font(.caption.weight(.medium)).foregroundColor(AppTheme.terracottaText)
            Spacer()
            Text(String(localized: "Moderate", bundle: LanguageManager.appBundle)).font(.caption.weight(.medium)).foregroundColor(AppTheme.softGoldText)
            Spacer()
            Text(String(localized: "Ready", bundle: LanguageManager.appBundle)).font(.caption.weight(.medium)).foregroundColor(AppTheme.sageText)
        }
    }

    private func readinessMessage(_ readiness: Double) -> some View {
        Text(verbatim: ReadinessScoring.readinessMessage(for: readiness, recoveryScore: recoveryScore, load: adviceLoad))
            .font(.caption)
            .foregroundColor(AppTheme.textSecondary)
    }
}

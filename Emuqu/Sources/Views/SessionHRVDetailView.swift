import Charts
import SwiftUI

/// Detailed single-session HRV analysis — drills in from the HRV card on the
/// morning results screen.
/// Shows heart rate stats, peak capacity, trend comparison, charts (tachogram, Poincaré, frequency),
/// and full Kubios-style technical metrics.
struct SessionHRVDetailView: View {
    @Environment(\.dependencies) var dependencies
    let session: HRVSession
    let result: HRVAnalysisResult
    var recentSessions: [HRVSession] = []
    /// The scoring baseline the morning HRV card rates against. When given,
    /// the hero rates RMSSD against it and the trend rows compare with it, so
    /// this screen says what the card that opened it said; without it, fixed
    /// cut-offs and the prior nights' plain average stand in.
    var baselineStats: BaselineTracker.RecoveryBaselineStats?

    /// The user's settings, for the age- and sex-adjusted HRV tier.
    private var settings: UserSettings { dependencies.app.settingsManager.settings }

    // MARK: - Body

    var body: some View {
        ScrollView {
            detailSections
                .padding()
        }
        .background(AppTheme.background)
        .navigationTitle(String(localized: "HRV Analysis", bundle: LanguageManager.appBundle))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var detailSections: some View {
        // Sections and cards are held in AnyView so the body stays small; see `HeapState`.
        VStack(spacing: 20) {
            AnyView(summarySections)
            AnyView(chartSections)
        }
    }

    @ViewBuilder
    private var summarySections: some View {
        // HRV Hero
        AnyView(hrvHeroSection)

        // Heart Rate Stats
        AnyView(hrStatsRow)

        // Peak Capacity
        if let peak = result.peakCapacity {
            PeakCapacityCard(capacity: peak, showInfoButton: true, describesSleep: session.sessionType == .overnight || session.sessionType == .nap)
        }

        // Heart Rate Chart (non-overnight)
        if session.sessionType != .overnight {
            AnyView(heartRateChartSection)
        }

        // Trend Comparison: overnight only, like the readings it compares to
        if session.sessionType == .overnight, !recentSessions.isEmpty {
            AnyView(trendSection)
        }
    }

    @ViewBuilder
    private var chartSections: some View {
        // Tachogram
        AnyView(tachogramSection)

        // Poincaré Plot
        AnyView(poincarePlotSection)

        // Frequency Analysis
        if result.frequencyDomain != nil {
            AnyView(frequencySection)
        }

        // All Metrics
        AnyView(metricsGridSection)
    }

    // MARK: - HRV Hero

    private var hrvHeroSection: some View {
        VStack(spacing: 8) {
            heroRMSSDValue
            heroRMSSDCaption
            heroHRVLabel
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
    }

    /// The RMSSD baseline (geometric mean of the scoring window), or nil.
    var hrvBaseline: Double? {
        baselineStats.map { exp($0.lnRmssdMean) }
    }

    /// Why the score replaced this reading with the baseline; nil when it
    /// scored the reading (`HRVReadingSetAside.replacedByBaseline`). A
    /// replaced reading is named as not used, never graded.
    var hrvReplacedByBaseline: HRVReadingSetAside? {
        HRVReadingSetAside.replacedByBaseline(session.hrvDataQuality, baselineKnown: baselineStats != nil)
    }

    private var heroTierLabel: String {
        guard hrvReplacedByBaseline == nil else { return ScoreBreakdownCopy.setAsideLabel }
        return AppTheme.hrvLabel(result.timeDomain.rmssd, baselineStats: baselineStats, settings: settings)
    }

    private var heroTierTextColor: Color {
        guard hrvReplacedByBaseline == nil else { return AppTheme.textSecondary }
        return AppTheme.hrvTextColor(result.timeDomain.rmssd, baselineStats: baselineStats, settings: settings)
    }

    private var heroTierColor: Color {
        guard hrvReplacedByBaseline == nil else { return AppTheme.textTertiary }
        return AppTheme.hrvColor(result.timeDomain.rmssd, baselineStats: baselineStats, settings: settings)
    }

    private var heroRMSSDValue: some View {
        HStack(alignment: .lastTextBaseline, spacing: 4) {
            Text(String(format: "%.0f", locale: LanguageManager.appLocale, result.timeDomain.rmssd))
                .scaledFont(size: 56, weight: .bold)
                .foregroundColor(heroTierTextColor)
            Text(String(localized: "ms", bundle: LanguageManager.appBundle))
                .font(.title3)
                .foregroundColor(AppTheme.textTertiary)
        }
    }

    private var heroRMSSDCaption: some View {
        Text(String(localized: "RMSSD", bundle: LanguageManager.appBundle))
            .font(.caption.weight(.semibold))
            .foregroundColor(AppTheme.textTertiary)
            .tracking(1)
    }

    private var heroHRVLabel: some View {
        Text(heroTierLabel)
            .font(.subheadline.weight(.medium))
            .foregroundColor(heroTierTextColor)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(heroTierColor.opacity(0.15))
            .cornerRadius(12)
    }

    // MARK: - Heart Rate Stats Row

    private var hrStatsRow: some View {
        HStack(spacing: 8) {
            hrStatCard(title: result.markingEstimate(String(localized: "Min", bundle: LanguageManager.appBundle), for: .hrRange), value: result.recordingMinHR, unit: Self.bpmUnit, color: AppTheme.sage)
            hrStatCard(title: String(localized: "Avg", bundle: LanguageManager.appBundle), value: result.recordingMeanHR, unit: Self.bpmUnit, color: AppTheme.terracotta)
            hrStatCard(title: result.markingEstimate(String(localized: "Max", bundle: LanguageManager.appBundle), for: .hrRange), value: result.recordingMaxHR, unit: Self.bpmUnit, color: AppTheme.dustyRose)
            hrStatCard(title: result.markingEstimate(String(localized: "SDNN", bundle: LanguageManager.appBundle), for: .sdnn), value: result.timeDomain.sdnn, unit: Self.msUnit, color: AppTheme.sdnnColor)
        }
    }

    private func hrStatCard(title: String, value: Double, unit: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundColor(AppTheme.textTertiary)
            HStack(alignment: .lastTextBaseline, spacing: 2) {
                Text(String(format: "%.0f", locale: LanguageManager.appLocale, value))
                    .font(.system(.headline, design: .rounded).bold())
                    .foregroundColor(color)
                Text(unit)
                    .font(.caption2)
                    .foregroundColor(AppTheme.textTertiary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(AppTheme.sectionTint)
        .cornerRadius(AppTheme.smallCornerRadius)
    }

    // MARK: - Heart Rate Chart (non-overnight)

    private var heartRateChartSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(String(localized: "Heart Rate Over Time", bundle: LanguageManager.appBundle))
                    .font(.headline)
                    .foregroundColor(AppTheme.textPrimary)
                Spacer()
                Text(String(localized: "\(minHRRounded)-\(maxHRRounded) bpm", bundle: LanguageManager.appBundle))
                    .font(.caption.bold())
                    .foregroundColor(AppTheme.terracottaText)
            }

            HeartRateChartView(session: session, result: result)
                .frame(height: 150)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(localized: "Heart rate over time chart", bundle: LanguageManager.appBundle))
                .accessibilityValue(String(
                    localized: "Range \(minHRRounded) to \(maxHRRounded) beats per minute, mean \(Int(result.recordingMeanHR.rounded()))", bundle: LanguageManager.appBundle
                ))
        }
        .zenCard()
    }

    /// The whole recording's range, as the chart below it plots and the stat
    /// tiles above show, rounded like the tiles ("%.0f") so the same screen
    /// never shows 54 here and 55 there. The metrics grid's "HR Range" is the
    /// analysis window's and is labelled as part of that grid.
    private var minHRRounded: Int {
        Int(result.recordingMinHR.rounded())
    }

    private var maxHRRounded: Int {
        Int(result.recordingMaxHR.rounded())
    }

    // MARK: - Tachogram

    private var tachogramSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(String(localized: "Heart Rate Variability", bundle: LanguageManager.appBundle))
                    .font(.headline)
                    .foregroundColor(AppTheme.textPrimary)
                Spacer()
                Text(String(localized: "RR Intervals", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .foregroundColor(AppTheme.textTertiary)
            }

            TachogramView(session: session, result: result)
                .frame(height: 120)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(localized: "RR interval tachogram", bundle: LanguageManager.appBundle))
                .accessibilityValue(result.markingEstimate(String(
                    localized: "RMSSD \(Int(result.timeDomain.rmssd.rounded())) milliseconds, SDNN \(Int(result.timeDomain.sdnn.rounded())) milliseconds", bundle: LanguageManager.appBundle
                ), for: .sdnn))
        }
        .zenCard()
    }

    // MARK: - Poincaré Plot

    private var poincarePlotSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            poincareHeader
            poincarePlot
            poincareLegend
        }
        .zenCard()
    }

    private var poincareHeader: some View {
        HStack {
            Text(String(localized: "Poincaré Plot", bundle: LanguageManager.appBundle))
                .font(.headline)
                .foregroundColor(AppTheme.textPrimary)
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(result.markingEstimate(String(localized: "SD1: \(String(format: "%.1f", locale: LanguageManager.appLocale, result.nonlinear.sd1)) ms", bundle: LanguageManager.appBundle), for: .sd1))
                    .font(.caption)
                Text(result.markingEstimate(String(localized: "SD2: \(String(format: "%.1f", locale: LanguageManager.appLocale, result.nonlinear.sd2)) ms", bundle: LanguageManager.appBundle), for: .sd2))
                    .font(.caption)
            }
            .foregroundColor(AppTheme.textSecondary)
        }
    }

    private var poincarePlot: some View {
        PoincarePlotView(session: session, result: result)
            .frame(height: 250)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "Poincaré plot", bundle: LanguageManager.appBundle))
            .accessibilityValue(result.markingEstimate(String(
                localized: "SD1 \(String(format: "%.1f", locale: LanguageManager.appLocale, result.nonlinear.sd1)) milliseconds, SD2 \(String(format: "%.1f", locale: LanguageManager.appLocale, result.nonlinear.sd2)) milliseconds", bundle: LanguageManager.appBundle
            ), for: .sd2))
    }

    private var poincareLegend: some View {
        HStack(spacing: 20) {
            sd1Legend
            sd2Legend
        }
    }

    private var sd1Legend: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(AppTheme.primary).frame(width: 8, height: 8)
                Text(String(localized: "SD1", bundle: LanguageManager.appBundle)).font(.caption.bold()).foregroundColor(AppTheme.textPrimary)
            }
            Text(String(localized: "Short-term variability", bundle: LanguageManager.appBundle))
                .font(.caption2).foregroundColor(AppTheme.textTertiary)
        }
    }

    private var sd2Legend: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(AppTheme.dustyRose).frame(width: 8, height: 8)
                Text(String(localized: "SD2", bundle: LanguageManager.appBundle)).font(.caption.bold()).foregroundColor(AppTheme.textPrimary)
            }
            Text(String(localized: "Long-term variability", bundle: LanguageManager.appBundle))
                .font(.caption2).foregroundColor(AppTheme.textTertiary)
        }
    }

    // MARK: - Frequency Analysis

    private var frequencySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "Frequency Analysis", bundle: LanguageManager.appBundle))
                .font(.headline)
                .foregroundColor(AppTheme.textPrimary)

            lfHfRatioSection
        }
        .zenCard()
    }

    @ViewBuilder
    private var lfHfRatioSection: some View {
        if let fd = result.frequencyDomain {
            FrequencyBandsView(frequencyDomain: fd)
                .frame(height: 100)

            LFHFRatioRow(fd: fd)
        }
    }
}

/// LF/HF ratio readout beside its sympathovagal-balance interpretation —
/// the row under the frequency-band bars on the session HRV detail page.
struct LFHFRatioRow: View {
    let fd: FrequencyDomainMetrics

    var body: some View {
        HStack {
            ratioReadout

            Spacer()

            balanceSection
        }
    }

    private var ratioReadout: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(localized: "LF/HF Ratio", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.textTertiary)
            Text(fd.lfHfRatio.map { String(format: "%.2f", locale: LanguageManager.appLocale, $0) } ?? "\u{2014}")
                .font(.title3.bold())
                .foregroundColor(AppTheme.textPrimary)
        }
    }

    private var balanceSection: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(String(localized: "Dominant band", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.textTertiary)
            Text(AppTheme.balanceInterpretation(fd.lfHfRatio))
                .font(.subheadline.weight(.medium))
                .foregroundColor(AppTheme.balanceColor(fd.lfHfRatio))
        }
    }
}

// The Load & Trajectory link card with its inline 45-day fitness, fatigue
// and form sparkline.

import Charts
import CoreLocation
import SwiftUI

extension FitnessStrapSection {
    /// Trajectory entry point #2.
    /// Lives between the hero recap and the summary tile grid. Pushes
    /// the same Surface-2 destination as the Dashboard's Load chip so
    /// users on the Fitness tab can jump to fitness/fatigue/form
    /// without bouncing back to Dashboard.
    var trajectoryLinkCard: some View {
        // Show the actual fitness/fatigue/form trend inline,
        // not just a link. Reads the warmed daily training-load series;
        // when it's empty (cold cache / no workouts yet) the card degrades
        // to the original link-only label.
        let cutoff = Calendar.current.date(byAdding: .day, value: -45, to: Date()) ?? Date()
        let samples = trainingCache.samplesSince(cutoff)
        return NavigationLink {
            LoadTrajectoryLoader()
                .environment(collector)
        } label: {
            trajectoryCardLabel(samples)
        }
        .buttonStyle(.plain)
    }

    private func trajectoryCardLabel(_ samples: [TrainingMetricsCache.DaySample]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            trajectoryCardHeader
            if TrainingLoadVisibility.isPaused(settings) {
                Text(String(localized: "Training load paused", bundle: LanguageManager.appBundle))
                    .scaledFont(size: 12)
                    .foregroundStyle(AppTheme.textSecondary)
            } else if samples.count >= 2 {
                trajectorySparkline(samples)
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var trajectoryCardTitles: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(localized: "Load & Trajectory", bundle: LanguageManager.appBundle))
                .scaledFont(size: 15, weight: .semibold)
                .foregroundStyle(AppTheme.textPrimary)
            Text(String(localized: "Fitness, fatigue, form — your training arc", bundle: LanguageManager.appBundle))
                .scaledFont(size: 12)
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    private var trajectoryCardHeader: some View {
        HStack(spacing: 12) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .scaledFont(size: 18, weight: .semibold)
                .foregroundStyle(AppTheme.primary)
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(AppTheme.primary.opacity(0.12))
                )
            trajectoryCardTitles
            Spacer()
            Image(systemName: "chevron.forward")
                .scaledFont(size: 13, weight: .semibold)
                .foregroundStyle(AppTheme.textTertiary)
                .accessibilityHidden(true)
        }
    }

    /// Compact 45-day CTL (fitness) / ATL (fatigue) lines over a TSB (form)
    /// area — the inline exercise trend on the Fitness home.
    func trajectorySparkline(_ samples: [TrainingMetricsCache.DaySample]) -> some View {
        Chart(samples, id: \.date) { sample in
            AreaMark(
                x: .value("Date", sample.date),
                yStart: .value("Zero", 0),
                yEnd: .value("TSB", sample.tsb)
            )
            .foregroundStyle(
                (sample.tsb >= 0 ? AppTheme.wongOptimal : AppTheme.textTertiary).opacity(0.15)
            )
            trajectoryLine(sample: sample, value: sample.atl, series: "ATL", tint: AppTheme.wongCaution, width: 1.5)
            trajectoryLine(sample: sample, value: sample.ctl, series: "CTL", tint: AppTheme.wongGood, width: 2)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 56)
        .accessibilityLabel(Text(String(localized: "Training load trend, last 45 days", bundle: LanguageManager.appBundle)))
    }
}

private func trajectoryLine(sample: TrainingMetricsCache.DaySample, value: Double, series: String, tint: Color, width: CGFloat) -> some ChartContent {
    LineMark(
        x: .value("Date", sample.date),
        y: .value(series, value),
        series: .value("Series", series)
    )
    .foregroundStyle(tint)
    .lineStyle(StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    .interpolationMethod(.monotone)
}

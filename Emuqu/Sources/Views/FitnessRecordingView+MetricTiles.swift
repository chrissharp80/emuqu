// The live workout's metric tile grid: elapsed time, the core, body,
// conditional and live-trend tiles, and the tile they are all drawn with.

import CoreLocation
import MapKit
import SwiftUI

extension FitnessRecordingView {
    var metricTileGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            elapsedTile
            coreMetricTiles
            bodyMetricTiles
            conditionalMetricTiles
            liveTrendTiles
        }
    }

    /// The recorder publishes `elapsedSeconds` (Int) once per
    /// tick (1 Hz), and on a busy main thread the tick can slip — the display
    /// freezes for 2-3s and the user feels lag. TimelineView pulls its OWN
    /// clock at 0.5s cadence; while recording and not paused, elapsed is the
    /// time since `currentSession.startDate` minus every finished pause. A
    /// pause keeps the phase at `.recording` (it is the lifecycle's
    /// `isPaused` flag), so while paused, idle or finalizing the tile shows
    /// the published pause-aware `elapsedSeconds`, the value the average
    /// pace and the saved session use.
    private var elapsedTile: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let elapsed = elapsedInterval(at: context.date)
            metricTile(icon: "timer", label: labels.elapsed, value: CoachReportGenerator.formatDuration(elapsed))
        }
    }

    private func elapsedInterval(at now: Date) -> TimeInterval {
        let lifecycle = recorder.lifecycle
        if case .recording = recorder.lifecycle.phase, !lifecycle.isPaused,
           let start = recorder.lifecycle.currentSession?.startDate {
            let paused = lifecycle.pauseTimeline.spans.reduce(0) { $0 + $1.seconds }
            return max(0, now.timeIntervalSince(start) - paused)
        }
        return TimeInterval(recorder.lifecycle.elapsedSeconds)
    }

    @ViewBuilder
    private var coreMetricTiles: some View {
        metricTile(
            icon: usesGPS ? "location.fill" : "figure.walk",
            label: labels.distance,
            value: distanceLabel,
            caption: nil
        )
        metricTile(
            icon: "speedometer",
            label: labels.pace,
            value: currentPaceLabel,
            caption: avgPaceCaption
        )
    }

    @ViewBuilder
    private var bodyMetricTiles: some View {
        metricTile(
            icon: "heart.fill",
            label: labels.avgHR,
            value: avgHRLabel,
            caption: peakHRCaption
        )
        metricTile(
            icon: "shoe.2",
            label: labels.steps,
            value: recorder.motion.stepCount > 0 ? "\(recorder.motion.stepCount)" : "—",
            caption: cadenceCaption
        )
        metricTile(icon: "mountain.2", label: labels.elevation, value: elevationLabel)
    }

    /// Only rendered when their source has data, so the grid does not plaster
    /// "—" everywhere on a short indoor walk.
    @ViewBuilder
    private var conditionalMetricTiles: some View {
        // Conditional tiles — only render when their source has data, so
        if recorder.motion.footPodActive, let w = recorder.motion.powerWatts {
            metricTile(
                icon: "bolt.fill",
                label: labels.power,
                value: String(localized: "\(w) W", bundle: LanguageManager.appBundle),
                caption: labels.footPod
            )
        }
        if let mets = currentMETs {
            metricTile(
                icon: "flame.fill",
                label: String(localized: "METs", bundle: LanguageManager.appBundle),
                value: String(format: "%.1f", locale: LanguageManager.appLocale, mets),
                caption: labels.est
            )
        }
    }

    /// Live trend tiles, so the drift metrics the assistant reads are on the
    /// recording screen too. HR drift = how much HR has
    /// crept up vs the first quartile; decoupling = first-half vs second-half
    /// pace/HR efficiency. Both stay hidden until enough samples accumulate so
    /// they do not show "—" all session.
    @ViewBuilder
    private var liveTrendTiles: some View {
        if let drift = liveTally.hrDriftPercent {
            metricTile(
                icon: "waveform.path.ecg",
                label: labels.hrDrift,
                value: String(format: "%+.1f%%", locale: LanguageManager.appLocale, drift),
                caption: drift > 5 ? labels.fatiguing : labels.stable
            )
        }
        decouplingTile
        vo2MaxLiveTile
    }

    /// The live VO2max estimate (section 10), for sports the estimate reads.
    @ViewBuilder
    private var vo2MaxLiveTile: some View {
        if recorder.lifecycle.currentSession?.workoutMetadata.flatMap(VO2ArchiveInput.activity) != nil {
            VO2LiveTile(recorder: recorder) { reading in
                metricTile(icon: "lungs", label: VO2MaxCopy.liveLabel, value: VO2MaxCopy.liveValue(reading), caption: VO2MaxCopy.liveCaption(reading))
            }
        }
    }

    @ViewBuilder
    private var decouplingTile: some View {
        if let dec = liveTally.aerobicDecouplingPercent {
            metricTile(
                icon: "arrow.down.right.circle",
                label: labels.decoupling,
                value: String(format: "%+.1f%%", locale: LanguageManager.appLocale, dec),
                caption: dec > 5 ? labels.decoupled : labels.coupled
            )
        }
    }

    func metricTile(icon: String, label: String, value: String, caption: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            metricTileHeader(icon: icon, label: label)
            metricTileValue(value)
            if let caption {
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textTertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AppTheme.cardBackground))
    }

    /// 48pt SF Pro Rounded Bold monospaced.
    /// minimumScaleFactor 0.5 lets the value shrink to ~24pt when the tile
    /// narrows on smaller phones / accessibility text scaling, so a 4-digit
    /// pace ("9:42") never truncates.
    private func metricTileValue(_ value: String) -> some View {
        Text(value)
            .scaledFont(size: 48, weight: .bold, design: .rounded)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .contentTransition(.numericText())
    }

    private func metricTileHeader(icon: String, label: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundStyle(AppTheme.primary)
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(AppTheme.textSecondary)
        }
    }
}

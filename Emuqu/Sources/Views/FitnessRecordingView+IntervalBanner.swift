// The interval-plan banner: the current step, its target, progress and the
// skip button.

import CoreLocation
import MapKit
import SwiftUI
import UIKit

extension FitnessRecordingView {
    /// Live interval banner. Shows the step number, label, target, and a
    /// progress bar for time-based steps. Tap the ⏭ button to skip ahead.
    var intervalBanner: some View {
        HStack(alignment: .center, spacing: 10) {
            intervalStepLabel
            Spacer()
            skipIntervalButton
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AppTheme.cardBackground))
    }

    private var intervalStepLabel: some View {
        let step = intervals.currentStep
        return VStack(alignment: .leading, spacing: 2) {
            Text(String(localized: "Step \(intervals.stepNumber) of \(intervals.totalSteps)", bundle: LanguageManager.appBundle))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.textTertiary)
            Text(step.map { "\($0.displayLabel) · \(intervalTargetLabel($0.target))" } ?? "—")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
            intervalStepProgress(step)
        }
    }

    /// Only timed steps get a progress bar — a distance or HR target has no
    /// meaningful fraction to show.
    @ViewBuilder
    private func intervalStepProgress(_ step: IntervalStep?) -> some View {
        if let step, step.durationSec != nil {
            ProgressView(value: intervals.stepProgress)
                .tint(AppTheme.primary)
                .frame(height: 4)
        }
    }

    private var skipIntervalButton: some View {
        Button {
            intervals.skip()
        } label: {
            Image(systemName: "forward.end.fill")
                .foregroundStyle(AppTheme.primary)
                .padding(8)
                .background(Circle().fill(AppTheme.primary.opacity(0.15)))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Skip interval step", bundle: LanguageManager.appBundle))
    }

    private func intervalTargetLabel(_ target: IntervalStep.Target) -> String {
        switch target {
        case .zone(let z): return String(localized: "Zone \(z)", bundle: LanguageManager.appBundle)
        case .hrRange(let lo, let hi): return String(localized: "\(lo)–\(hi) bpm", bundle: LanguageManager.appBundle)
        case .paceSecPerKm(let p): return paceTargetLabel(secPerKm: p)
        case .effort(let cue): return Self.effortLabel(cue)
        }
    }

    /// Respect the user's units (not a hardcoded /km). `p` is
    /// seconds per km; `formatPace` takes seconds per meter and renders /mi or
    /// /km per preference.
    private func paceTargetLabel(secPerKm p: Int) -> String {
        units.formatPace(secondsPerMeter: Double(p) / 1000.0) ?? "—"
    }

    private static func effortLabel(_ cue: IntervalStep.Target.EffortCue) -> String {
        switch cue {
        case .recovery: return String(localized: "recovery", bundle: LanguageManager.appBundle)
        case .easy: return String(localized: "easy", bundle: LanguageManager.appBundle)
        case .moderate: return String(localized: "moderate", bundle: LanguageManager.appBundle)
        case .hard: return String(localized: "hard", bundle: LanguageManager.appBundle)
        case .allOut: return String(localized: "all-out", bundle: LanguageManager.appBundle)
        }
    }
}

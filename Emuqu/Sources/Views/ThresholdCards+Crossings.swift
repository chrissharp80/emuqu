// The threshold-crossings card: detecting sustained α1 crossings of AT1
// (0.75) and AT2 (0.50) and the row each crossing shows.

import SwiftUI

extension ThresholdCards {
    /// Surfaces moments when α1 crossed AT1 (0.75) or AT2 (0.50) — each row
    /// shows time, HR, pace, and grade at the crossing. This is what a
    /// physiology-minded coach actually looks at: not "your avg α1 was
    /// 0.64", but "your α1 dropped through AT1 at minute 18 on that hill".
    @ViewBuilder
    var alpha1CrossingsCard: some View {
        let samples = session.workoutMetadata?.samples ?? []
        let crossings = detectAlpha1Crossings(samples: samples)
        if crossings.isEmpty {
            EmptyView()
        } else {
            crossingsList(crossings)
        }
    }

    private func crossingsList(_ crossings: [Alpha1Crossing]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Threshold crossings", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            ForEach(Array(crossings.enumerated()), id: \.offset) { _, c in
                alpha1CrossingRow(c)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    struct Alpha1Crossing {
        enum Kind: String { case downAT1, upAT1, downAT2, upAT2 }
        let kind: Kind
        let offsetSec: Int
        let alpha1: Double
        let hr: Int?
        let paceSecPerKm: Double?
    }

    /// Detect α1 threshold crossings, skipping the first `alpha1WarmupSec` of
    /// the session (buffer fill) and requiring a downward crossing to
    /// persist for `alpha1SustainSec` before it commits.
    ///
    /// Sustain is 180 s — deliberately longer than α1's 120 s rolling
    /// window. A single ectopic beat contaminates the window for the
    /// window's length, so any sub-0.75 dip caused by an isolated
    /// ectopic maxes out at ~120 s. Requiring 180 s of continuous
    /// sub-0.75 means only efforts where the user is genuinely at or
    /// above LT1 for multiple consecutive α1 windows can commit a
    /// crossing. Matches the ≥ 3-min ramp-phase length Rogers &
    /// Gronwald's validation protocol uses.
    ///
    /// So one ectopic beat cannot drive a crossing event (an LT1 of 121 bpm
    /// on a 120 bpm walk): the dip expires before the sustain counter
    /// matures.
    ///
    /// Readings come from `Alpha1ReportCards.timedCleanAlpha1`, the walk the
    /// α1 report times its bands and its crossing with: beat-artifact dips
    /// are left out, and each reading stands for at most 5 s, so the first
    /// reading after a strap dropout cannot carry the whole gap into the
    /// sustain. Readings before the warm-up are not fed in at all, so a
    /// crossing needs α1 at or above the threshold after it first, as the
    /// report's `AT1CrossDetector` does; the first "Through AT1" here is the
    /// report's first crossing.
    func detectAlpha1Crossings(samples: [WorkoutSample]) -> [Alpha1Crossing] {
        var out: [Alpha1Crossing] = []
        var last: Double?
        var at1 = BandTracker(threshold: HRVConstants.DFA.alpha1AerobicThreshold, downKind: .downAT1, upKind: .upAT1)
        var at2 = BandTracker(threshold: HRVConstants.DFA.alpha1AnaerobicThreshold, downKind: .downAT2, upKind: .upAT2)
        let readings = Alpha1ReportCards.timedCleanAlpha1(samples: samples, shadows: Alpha1ReportCards.ectopicShadows(in: samples))
        for r in readings where r.sample.offsetSec >= Self.alpha1WarmupSec {
            defer { last = r.alpha1 }
            guard let prev = last else { continue }
            advance(&at1, prev: prev, current: r.alpha1, sample: r.sample, dt: r.dt, into: &out)
            advance(&at2, prev: prev, current: r.alpha1, sample: r.sample, dt: r.dt, into: &out)
        }
        // Cap at 6 events so the card doesn't turn into a log
        return Array(out.prefix(6))
    }

    private static let alpha1WarmupSec = 120

    private static let alpha1SustainSec = 180

    /// Pending/sustain state for one α1 band. AT1 (0.75) and AT2 (0.50) run the
    /// same machine against different thresholds and event kinds.
    struct BandTracker {
        let threshold: Double
        let downKind: Alpha1Crossing.Kind
        let upKind: Alpha1Crossing.Kind
        var pending: Alpha1Crossing?
        var sustained = 0
    }

    /// Feed one sample to one band.
    private func advance(_ tracker: inout BandTracker, prev: Double, current: Double,
                         sample s: WorkoutSample, dt: Int, into out: inout [Alpha1Crossing]) {
        if current < tracker.threshold {
            arm(&tracker, current: current, sample: s, dt: dt, crossedNow: prev >= tracker.threshold)
        } else {
            // Back above the threshold — emit an up-crossing if we'd committed a
            // sustained down-crossing, and clear pending state either way.
            release(&tracker, current: current, sample: s, into: &out)
        }
        commitIfSustained(&tracker, into: &out)
    }

    private func release(_ tracker: inout BandTracker, current: Double,
                         sample s: WorkoutSample, into out: inout [Alpha1Crossing]) {
        // The down-crossing itself was already emitted by `commitIfSustained`.
        if tracker.pending != nil, tracker.sustained >= Self.alpha1SustainSec {
            out.append(Alpha1Crossing(kind: tracker.upKind, offsetSec: s.offsetSec,
                                      alpha1: current, hr: s.heartRate,
                                      paceSecPerKm: s.paceSecPerKm))
        }
        tracker.pending = nil
        tracker.sustained = 0
    }

    /// Commit a pending down-cross once it's been sustained long enough.
    private func commitIfSustained(_ tracker: inout BandTracker, into out: inout [Alpha1Crossing]) {
        guard let committed = tracker.pending, tracker.sustained >= Self.alpha1SustainSec,
              !out.contains(where: { $0.kind == tracker.downKind && $0.offsetSec == committed.offsetSec })
        else { return }
        out.append(committed)
    }

    @ViewBuilder
    func alpha1CrossingRow(_ c: Alpha1Crossing) -> some View {
        HStack(spacing: 8) {
            Circle().fill(Self.crossingColor(c.kind)).frame(width: 8, height: 8)
            Text(Self.crossingLabel(c.kind))
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("\(c.offsetSec / 60):\(String(format: "%02d", c.offsetSec % 60))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(AppTheme.textSecondary)
            crossingDetail(c)
        }
        .padding(.vertical, 2)
    }

    /// HR and pace at the crossing, when the sample carried them.
    @ViewBuilder
    private func crossingDetail(_ c: Alpha1Crossing) -> some View {
        if let hr = c.hr {
            Text(String(localized: "\(hr) bpm", bundle: LanguageManager.appBundle))
                .font(.caption.monospacedDigit())
                .foregroundStyle(AppTheme.textSecondary)
        }
        if let pace = c.paceSecPerKm,
           let formatted = unitsPref.formatPace(secondsPerMeter: pace / 1_000) {
            Text(formatted)
                .font(.caption.monospacedDigit())
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    private static func crossingLabel(_ kind: Alpha1Crossing.Kind) -> String {
        switch kind {
        case .downAT1: String(localized: "Through AT1 ↓", bundle: LanguageManager.appBundle)
        case .upAT1: String(localized: "Back above AT1 ↑", bundle: LanguageManager.appBundle)
        case .downAT2: String(localized: "Through AT2 ↓ (hard)", bundle: LanguageManager.appBundle)
        case .upAT2: String(localized: "Back above AT2 ↑", bundle: LanguageManager.appBundle)
        }
    }

    private static func crossingColor(_ kind: Alpha1Crossing.Kind) -> Color {
        switch kind {
        case .downAT1: .yellow
        case .upAT1: AppTheme.sage
        case .downAT2: .orange
        case .upAT2: .yellow
        }
    }
}

/// Arm a pending down-crossing on the sample that crosses, then keep
/// accumulating time below the threshold on every sample after it.
private func arm(_ tracker: inout ThresholdCards.BandTracker, current: Double,
                 sample s: WorkoutSample, dt: Int, crossedNow: Bool) {
    if crossedNow, tracker.pending == nil {
        tracker.pending = ThresholdCards.Alpha1Crossing(kind: tracker.downKind, offsetSec: s.offsetSec,
                                         alpha1: current, hr: s.heartRate,
                                         paceSecPerKm: s.paceSecPerKm)
    }
    tracker.sustained += dt
}

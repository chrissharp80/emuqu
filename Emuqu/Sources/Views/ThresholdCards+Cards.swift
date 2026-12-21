import SwiftUI

// LT1 estimation, threshold crossings, the derived-metrics block, HR-zone
// distribution and the settings bridge. The α1 report itself, ectopic-shadow
// detection and the α1-banded route are in `Alpha1ReportCards`.

// There is deliberately no LTHR update suggestion here.
//
// It invited the user to replace their configured LTHR with this session's
// α1-estimated LT1. Those are different anchors: LT1 is the aerobic threshold
// α1 ≈ 0.75 proxies, while LTHR follows Friel's much harder time-trial
// protocol and is the denominator `WorkoutAnalyzer` divides by for hrTSS.
// LT1 sits well below LTHR, so taking the advice shrank the denominator and
// inflated every later training-load figure. The estimate is still shown,
// correctly labelled; only the recommendation is gone. See docs/ARCHITECTURE.md.

extension ThresholdCards {
    // MARK: - α1-derived aerobic threshold (LT1) estimate

    /// Uses the first sustained downward α1 = 0.75 crossing to estimate
    /// the user's aerobic threshold (LT1 / VT1) in HR terms.
    ///
    /// Validity: Rogers & Gronwald 2021 found α1 crossing 0.75 lands within
    /// ~2 bpm of gas-exchange VT1 on average (15 men, ICC 0.96 for HR, limits
    /// −12 to +8 bpm). Later cohorts agree less tightly — about ±10 bpm for
    /// an individual, and not at all once fatigued (Van Hooren 2023). This
    /// card surfaces that information without
    /// injecting it into TRIMP / hrTSS (which use published, validated
    /// formulas anchored to the user's configured LTHR). LT1 is not LTHR, so
    /// the card shows the estimate without suggesting it replace the setting
    /// (see the note at the top of this file).
    ///
    /// Sources: Rogers & Gronwald 2021 (PMC7845545); Schaffarczyk 2022
    /// (PMC9894976); Van Hooren 2023 (PMID 37916488); Sempere-Ruiz 2024
    /// (10.3389/fphys.2024.1329360).
    ///
    /// The crossing is the α1 report's own first sustained AT1 crossing
    /// (`Alpha1ReportCards.alpha1BandTotals`), so this card, the report, the
    /// stored snapshot and the PDF name the same moment. Requires HR data at
    /// that moment; otherwise there is no bpm value to report.
    @ViewBuilder
    var alpha1LT1EstimateCard: some View {
        let samples = session.workoutMetadata?.samples ?? []
        let bands = Alpha1ReportCards.alpha1BandTotals(samples: samples, shadows: Alpha1ReportCards.ectopicShadows(in: samples))
        if let firstDown = bands.firstCrossing, let lt1HR = firstDown.1 {
            VStack(alignment: .leading, spacing: 8) {
                lt1CardHeader
                lt1Readout(lt1HR: lt1HR, offsetSec: firstDown.0)
                Text(String(localized: "HR at which your α1 crossed 0.75. In lab comparisons this lands within about ±10 bpm of the gas-exchange aerobic threshold (Rogers & Gronwald 2021; Schaffarczyk 2022; Van Hooren 2023).", bundle: LanguageManager.appBundle))
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private var lt1CardHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(String(localized: "α1-estimated aerobic threshold (LT1)", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            Spacer()
            Text(String(localized: "estimate", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    // MARK: - Threshold crossings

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

    var unitsPref: UnitsPreference { UnitsPreferenceStore.current }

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

    // MARK: - Derived metrics block

    /// A scalar-readouts card that surfaces every useful derivation we have
    /// the inputs for — moving time, VAM, grade-adjusted pace, calories/hr,
    /// stride length, power:HR ratio. Each row renders only when the source
    /// data is present, so an indoor walk doesn't see "VAM: —" rows.
    @ViewBuilder
    var derivedMetricsCard: some View {
        let samples = session.workoutMetadata?.samples ?? []
        let bodyRows = samples.isEmpty ? [] : derivedMetricRows(samples: samples)
        if !bodyRows.isEmpty {
            derivedMetricsList(bodyRows)
        }
    }

    struct DerivedRow {
        let label: String
        let value: String
        let sub: String?
    }

    /// The rates (VAM, grade-adjusted pace, calories an hour, stride) are
    /// over moving time (`HRVSession.activeWorkoutSeconds`), as the analysis
    /// snapshot's are; the moving-time share is of the whole session.
    func derivedMetricRows(samples: [WorkoutSample]) -> [DerivedRow] {
        let wallClock = session.duration ?? 0
        let moving = session.activeWorkoutSeconds ?? wallClock
        let meta = session.workoutMetadata
        return [
            movingTimeRow(samples: samples, duration: wallClock),
            vamRow(meta: meta, duration: moving),
            gradeAdjustedPaceRow(samples: samples, meta: meta, duration: moving),
            calorieRateRow(meta: meta, duration: moving),
            strideLengthRow(samples: samples, meta: meta, duration: moving),
            powerToHRRow(meta: meta)
        ].compactMap { $0 }
    }

    /// VAM (vertical ascent metres per hour). Classic uphill cycling metric but
    /// useful for hill walks / trail runs. gain ÷ duration-hours. Units render
    /// as m/h or ft/h per preference.
    private func vamRow(meta: WorkoutMetadata?, duration: Double) -> DerivedRow? {
        guard let gain = meta?.elevationGainMeters, gain > WorkoutFigureMinimums.climbMeters, duration > WorkoutFigureMinimums.rateSeconds else { return nil }
        let vam = gain / (duration / 3600.0)
        let display: String
        switch unitsPref.resolved {
        case .imperial:
            display = String(format: "%.0f ft/h", locale: LanguageManager.appLocale, vam * UnitConstants.feetPerMeter)
        case .metric, .auto:
            display = String(format: "%.0f m/h", locale: LanguageManager.appLocale, vam)
        }
        return .init(label: "VAM", value: display, sub: String(localized: "vertical ascent rate", bundle: LanguageManager.appBundle))
    }

    /// Grade-adjusted pace: the per-kilometre GAP the analysis snapshot and the
    /// assistant use (`WorkoutLiveTrends.sessionGradeAdjustedPaceSecPerKm`,
    /// each kilometre adjusted for its own grade), so this row shows the same
    /// figure. Without a completed kilometre, the net-climb estimate below.
    private func gradeAdjustedPaceRow(samples: [WorkoutSample], meta: WorkoutMetadata?, duration: Double) -> DerivedRow? {
        guard let gap = WorkoutLiveTrends.sessionGradeAdjustedPaceSecPerKm(samples: samples),
              let formatted = unitsPref.formatPace(secondsPerMeter: gap / 1_000)
        else { return netClimbAdjustedPaceRow(samples: samples, meta: meta, duration: duration) }
        return .init(label: String(localized: "Grade-adj pace", bundle: LanguageManager.appBundle), value: formatted, sub: nil)
    }

    /// Average moving pace adjusted for the route's NET climb (gain − loss) at
    /// 2 s/km per 1 % grade — between the ~3 s/km running and ~1.5 s/km walking
    /// heuristics. A hilly loop (net ≈ 0) shows close to its plain average
    /// pace, so this is only the fallback for a workout without a completed
    /// kilometre. The pace is over moving time (the Moving time row's), so a
    /// stop does not slow it.
    private func netClimbAdjustedPaceRow(samples: [WorkoutSample], meta: WorkoutMetadata?, duration: Double) -> DerivedRow? {
        let pacedSamples = samples.filter { ($0.paceSecPerKm ?? 0) > 0 }
        guard pacedSamples.count >= WorkoutFigureMinimums.gradeAdjustedPacedSamples, duration > WorkoutFigureMinimums.gradeAdjustedSeconds,
              let dist = meta?.distanceMeters, dist > WorkoutFigureMinimums.gradeAdjustedMeters else { return nil }
        let moving = min(duration, Double(movingSeconds(samples: samples)))
        guard moving > 0 else { return nil }
        let adjusted = gradeAdjustedSecondsPerMetre(distanceMetres: dist, duration: moving, meta: meta)
        guard let formatted = unitsPref.formatPace(secondsPerMeter: adjusted) else { return nil }
        return .init(
            label: String(localized: "Grade-adj pace", bundle: LanguageManager.appBundle),
            value: formatted,
            sub: String(localized: "adjusted for net climb", bundle: LanguageManager.appBundle)
        )
    }

    /// The workout's active energy (`WorkoutEnergy.activeKilocalories(of:)`,
    /// the figure written to Apple Health) per hour of the workout.
    private func calorieRateRow(meta: WorkoutMetadata?, duration: Double) -> DerivedRow? {
        guard duration > WorkoutFigureMinimums.rateSeconds,
              let kcal = WorkoutEnergy.activeKilocalories(of: meta, settingsWeightKg: settings.weightKg) else { return nil }
        let kcalPerHour = kcal / (duration / 3_600.0)
        return .init(
            label: String(localized: "Calorie rate", bundle: LanguageManager.appBundle),
            value: String(format: "%.0f kcal/h", locale: LanguageManager.appLocale, kcalPerHour),
            sub: nil
        )
    }

    /// Distance per step (one footfall), the length Apple Health and Garmin
    /// report — about 1.1 m at an easy run. Steps are cadence integrated over
    /// each sample's interval, so standing still (no cadence) adds none.
    /// Meaningful only for foot-based sports with a cadence signal.
    private func strideLengthRow(samples: [WorkoutSample], meta: WorkoutMetadata?, duration: Double) -> DerivedRow? {
        guard let dist = meta?.distanceMeters, dist > WorkoutFigureMinimums.paceMeters, duration > WorkoutFigureMinimums.rateSeconds else { return nil }
        let totalSteps = stepCount(samples: samples)
        guard totalSteps > 0 else { return nil }
        let metresPerStep = dist / totalSteps
        let display: String
        switch unitsPref.resolved {
        case .imperial:
            display = LocalizedUnit.format(metresPerStep * UnitConstants.feetPerMeter, UnitLength.feet, fractionDigits: 1)
        case .metric, .auto:
            display = LocalizedUnit.format(metresPerStep, UnitLength.meters, fractionDigits: 2)
        }
        return .init(label: String(localized: "Stride length", bundle: LanguageManager.appBundle), value: display, sub: String(localized: "avg", bundle: LanguageManager.appBundle))
    }

    /// Running aerobic-efficiency metric: watts produced per bpm of effort.
    /// Higher is more economical. Only meaningful when power AND HR are present,
    /// over a long-enough steady block.
    private func powerToHRRow(meta: WorkoutMetadata?) -> DerivedRow? {
        guard let avgPower = meta?.averagePowerWatts, avgPower > 0, let avgHR = session.meanHR, avgHR > 0 else { return nil }
        return .init(
            label: String(localized: "Power : HR", bundle: LanguageManager.appBundle),
            value: String(format: "%.2f W/bpm", locale: LanguageManager.appLocale, avgPower / avgHR),
            sub: String(localized: "running economy proxy", bundle: LanguageManager.appBundle)
        )
    }

    // MARK: - HR zone distribution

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
        case 3: return String(localized: "Tempo work. Sits between aerobic and anaerobic thresholds.", bundle: LanguageManager.appBundle)
        case 4: return String(localized: "Threshold intensity. Develops lactate clearance at race-pace efforts.", bundle: LanguageManager.appBundle)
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

// MARK: - Settings bridge
//
// Thin snapshot accessor so the extension file doesn't have to import
// everything SettingsManager depends on. A plain value type, NOT a
// singleton: `snapshot()` returns a fresh copy on each call.
struct UserSettingsBridge {
    let userMaxHR: Int
    let weightKg: Double
    /// The FTPs a workout's load is scored with (`preferredTrainingLoad`).
    let ftp: TrainingLoadPrecedence.FTPAnchors

    /// Snapshot `settingsManager`'s current state.
    static func snapshot(of settingsManager: SettingsManager) -> UserSettingsBridge {
        let s = settingsManager.settingsSnapshot
        return UserSettingsBridge(
            userMaxHR: s.effectiveMaxHR,
            weightKg: s.effectiveBodyWeightKg,
            ftp: .current(s)
        )
    }
}

/// Process-wide LRU(1) cache for `alpha1Stats` results.
/// SwiftUI re-renders the post-summary's alpha1 card 50+ times per
/// second on a slow scroll; the underlying compute walks every sample
/// in the workout (1975 in the user's report). With this cache the
/// second through 50th re-renders return in O(1) instead of repeating
/// the MAD outlier pass every time.
///
/// Single-slot cache is intentional — only the currently-displayed
/// summary needs caching; switching workouts swaps the slot. Larger
/// caches just keep stale entries around. Thread-safe via
/// `@MainActor` (the post-summary is main-actor only).
@MainActor
final class Alpha1StatsCache {
    static let shared = Alpha1StatsCache()

    /// The session id keeps two workouts with matching sample shapes from
    /// sharing an entry. `alphaValuesHash` covers the α1 values themselves,
    /// so a re-analysis that rewrites them in place misses the cache even
    /// when no writer clears it.
    struct Key: Equatable {
        let sessionId: UUID
        let count: Int
        let firstAlphaOffset: Int?
        let lastAlphaOffset: Int?
        let alphaSampleCount: Int
        let alphaValuesHash: Int
    }

    var cachedKey: Key?
    var cachedValue: FitnessPostSummaryView.Alpha1Stats?

    func lookup(key: Key) -> FitnessPostSummaryView.Alpha1Stats? {
        cachedKey == key ? cachedValue : nil
    }

    func store(key: Key, value: FitnessPostSummaryView.Alpha1Stats) {
        cachedKey = key
        cachedValue = value
    }
}

/// Average pace with net climb treated as an uphill penalty of +2 s/km per
/// percent of average grade, expressed in seconds per metre.
///
/// Every value is annotated: as chained untyped `Double` arithmetic with
/// optional coalescing, the expression takes seconds to type-check.
///
/// File scope rather than a method: it needs no part of the view.
private func gradeAdjustedSecondsPerMetre(
    distanceMetres dist: Double,
    duration: Double,
    meta: WorkoutMetadata?
) -> Double {
    let kilometres: Double = dist / 1_000
    let avgPace: Double = duration / kilometres
    let gain: Double = meta?.elevationGainMeters ?? 0
    let loss: Double = meta?.elevationLossMeters ?? 0
    let netGainRatio: Double = (gain - loss) / dist
    let elevAdjSecPerKm: Double = 2.0 * (netGainRatio * 100.0)
    return (avgPace - elevAdjSecPerKm) / 1_000
}

// MARK: - File-scope helpers
//
// Moved out of the view. Each touches none of the view's 165
// members — including its private statics —
// and calls nothing that stayed behind. `private` at file scope is
// fileprivate, so every call site in this file resolves as before.

@MainActor
private func lt1Readout(lt1HR: Int, offsetSec: Int) -> some View {
    HStack(alignment: .lastTextBaseline) {
        Text("\(lt1HR)")
            .scaledFont(size: 32, weight: .semibold)
            .foregroundStyle(AppTheme.sageText)
        Text(String(localized: "bpm", bundle: LanguageManager.appBundle))
            .font(.caption)
            .foregroundStyle(AppTheme.textSecondary)
        Spacer()
        Text(String(localized: "at \(offsetSec / 60):\(String(format: "%02d", offsetSec % 60))", bundle: LanguageManager.appBundle))
            .font(.caption.monospacedDigit())
            .foregroundStyle(AppTheme.textSecondary)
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

@MainActor
private func derivedMetricsList(_ rows: [ThresholdCards.DerivedRow]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
        Text(String(localized: "Derived metrics", bundle: LanguageManager.appBundle))
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AppTheme.textSecondary)
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            derivedMetricRow(row)
        }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(AppTheme.cardBackground)
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
}

@MainActor
private func derivedMetricRow(_ row: ThresholdCards.DerivedRow) -> some View {
    HStack {
        Text(row.label)
            .font(.caption)
            .foregroundStyle(AppTheme.textSecondary)
        Spacer()
        Text(row.value)
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(AppTheme.textPrimary)
        derivedMetricSublabel(row.sub)
    }
    .padding(.vertical, 2)
}

@ViewBuilder
@MainActor
private func derivedMetricSublabel(_ sub: String?) -> some View {
    if let sub {
        Text(sub)
            .font(.caption2)
            .foregroundStyle(AppTheme.textTertiary)
    }
}

/// OR-of-three-signals "moving" detector: pace, cadence or power.
///
/// Pace alone is too strict at walk speeds (upstream GPS pace requires a
/// 2.5-m-per-1-s distance delta, which a casual 3 mph walk can't hit) →
/// "Moving time 32 %" on a 100 %-active 71-minute walk. Cadence ≥ 50 spm is
/// the most reliable "you are walking" signal at slow speed; power covers a
/// pod or meter with neither. Heart rate is not a movement signal — with the
/// strap on, α1 is computed while standing still — so a workout that never
/// recorded pace, cadence or power gets no row. Accumulated in seconds via
/// `dt` then normalised against duration — sample-count normalisation
/// drifts when samples arrive at irregular intervals.
private func movingTimeRow(samples: [WorkoutSample], duration: Double) -> ThresholdCards.DerivedRow? {
    guard samples.count >= WorkoutFigureMinimums.movingTimeSamples, duration > WorkoutFigureMinimums.paceSeconds,
          samples.contains(where: hasMovementSignal) else { return nil }
    let movingSec = movingSeconds(samples: samples)
    let pct = Int(min(100, max(0, Double(movingSec) / duration * 100.0)).rounded())
    return .init(
        label: String(localized: "Moving time", bundle: LanguageManager.appBundle),
        value: "\(pct)%",
        sub: String(localized: "\(movingSec / 60) min active", bundle: LanguageManager.appBundle)
    )
}

/// Steps taken: each sample's cadence (steps per minute) over the seconds it
/// stands for (`Alpha1ReportCards.sampleSeconds`: 1 to 5, 1 for the first),
/// so a dropout gap is not credited with steps.
private func stepCount(samples: [WorkoutSample]) -> Double {
    var steps = 0.0
    var lastOff: Int?
    for s in samples {
        let dt = Alpha1ReportCards.sampleSeconds(at: s.offsetSec, previous: lastOff)
        lastOff = s.offsetSec
        if let cadence = s.cadenceStepsPerMin, cadence > 0 { steps += cadence * Double(dt) / 60 }
    }
    return steps
}

/// Seconds spent moving, each sample standing for the seconds
/// `Alpha1ReportCards.sampleSeconds` gives it (the stored snapshot's timing),
/// so a dropout or a pause between samples is not moving time.
private func movingSeconds(samples: [WorkoutSample]) -> Int {
    var movingSec = 0
    var lastOff: Int?
    for s in samples {
        let dt = Alpha1ReportCards.sampleSeconds(at: s.offsetSec, previous: lastOff)
        lastOff = s.offsetSec
        if isMoving(s) { movingSec += dt }
    }
    return movingSec
}

private func isMoving(_ s: WorkoutSample) -> Bool {
    (s.paceSecPerKm ?? 0) > 0 || (s.cadenceStepsPerMin ?? 0) >= 50 || (s.powerWatts ?? 0) > 0
}

/// Whether the sample carries any of the signals `isMoving` reads.
private func hasMovementSignal(_ s: WorkoutSample) -> Bool {
    s.paceSecPerKm != nil || s.cadenceStepsPerMin != nil || s.powerWatts != nil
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

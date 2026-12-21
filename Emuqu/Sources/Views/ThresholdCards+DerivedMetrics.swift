// The derived-metrics card: moving time, VAM, grade-adjusted pace, calorie
// rate, stride length and power to HR, each shown only when its inputs exist.

import SwiftUI

extension ThresholdCards {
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

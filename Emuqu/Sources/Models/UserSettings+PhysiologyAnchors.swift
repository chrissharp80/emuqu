// The resolved heart-rate, power, weight, age and RMSSD anchors: the user's
// entry when set, else the estimate.

import Foundation

extension UserSettings {
    /// Resolved body weight: the user's entry when set, else the population
    /// baseline (labelled "est" in the UI so no one mistakes it for a
    /// measurement). A workout saved with its energy used the weight in
    /// effect on its date instead (`BodyWeightInEffect`).
    var effectiveBodyWeightKg: Double {
        if let kg = bodyWeightKg, kg > 0 { return kg }
        return BodyWeightInEffect.populationBaselineKg
    }

    /// Resolved LTHR — user override, else `effectiveMaxHR` times
    /// `TrainingLoadSeries.HeartRateAnchors.estimatedLTHRFractionOfMaxHR`, with a 120
    /// floor.
    ///
    /// The 120 floor binds only for a max HR under 137: a low user-entered
    /// value, or the formula's 130 bpm floor (about age 111 and over). The
    /// derived max is clamped to 130-220 (180 without a birthday), so without
    /// an override the result lands at 120-193.
    /// Deliberately not raised to 160, because LTHR is the denominator hrTSS
    /// divides by and raising it would shift every historical training-load
    /// figure.
    var effectiveLTHR: Int {
        if hasUserLTHR, let user = lactateThresholdHR { return user }
        let fromMax = Int(Double(effectiveMaxHR) * TrainingLoadSeries.HeartRateAnchors.estimatedLTHRFractionOfMaxHR)
        return max(120, fromMax)
    }

    /// True when `effectiveLTHR` is the user's own entry, not the estimate.
    /// Under the field's 80 bpm minimum reads as unset, as for max HR.
    var hasUserLTHR: Bool {
        (lactateThresholdHR ?? 0) >= MaxHeartRate.minimumUserEntered
    }

    /// Resolved running FTP. User-entered value wins; otherwise
    /// falls back to the archive-derived auto-estimate so users
    /// with a Stryd but no FTP test still get power-based TSS.
    /// Returns nil only when neither path has a value — that's
    /// when callers render "set FTP to unlock power-TSS" guidance.
    ///
    /// Auto-estimate fallback convention: 0.95 × the best 20-minute
    /// mean power from the last 90 days of running-family workouts
    /// (TrainingPeaks / Coggan). See `FTPAutoEstimator`.
    @MainActor
    var effectiveRunningFTP: Int? {
        if let ftp = runningFTPWatts, ftp > 0 { return ftp }
        return FTPAutoEstimator.cachedRunningFTP
    }

    var effectiveCyclingFTP: Int? {
        guard let ftp = cyclingFTPWatts, ftp > 0 else { return nil }
        return ftp
    }

    /// Resting HR for HRR / Karvonen-style calculations. Preference order:
    /// user override → HRV-derived baseline → 60 bpm typical-adult default.
    /// Never returns 0 so TRIMP math never divides into nonsense.
    var effectiveRestingHR: Int {
        if let user = userRestingHR, user >= 30 { return user }
        if let baseline = baselineHR, baseline > 30 {
            return Int(baseline.rounded())
        }
        return 60
    }

    /// Resolved max HR — user override if set (80 bpm or more), else
    /// Tanaka 2001 (208 − 0.7 × age) from the birthday, else 180. Always
    /// returns a usable number so downstream zone math never divides by nil
    /// or zero.
    var effectiveMaxHR: Int {
        MaxHeartRate.effective(
            userEntered: maxHR,
            birthday: birthday,
            reference: Date(),
            calendar: Calendar.current
        )
    }

    /// Computed age from birthday, today, in the current calendar.
    var age: Int? {
        age(on: Date())
    }

    /// Age on `date` from the birthday, in the current calendar.
    func age(on date: Date) -> Int? {
        guard let birthday else { return nil }
        return MaxHeartRate.age(from: birthday, to: date, calendar: Calendar.current)
    }

    /// Population baseline RMSSD by age (approximate values)
    var populationBaselineRMSSD: Double {
        guard let age else { return 35.0 }

        let baselineByAge = switch age {
        case ..<20: 55.0
        case 20 ..< 30: 45.0
        case 30 ..< 40: 38.0
        case 40 ..< 50: 32.0
        case 50 ..< 60: 27.0
        case 60 ..< 70: 22.0
        default: 18.0
        }

        let multiplier = fitnessLevel?.rmssdBaselineMultiplier ?? 1.0
        return baselineByAge * multiplier
    }
}

/// Where each heart-rate anchor came from, so a report that prints one can
/// say whether it was measured, entered or estimated.
struct HeartRateAnchorSources: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        /// The user's own entry in Settings.
        case entered
        /// Tanaka's 208 − 0.7 × age from the birthday (`MaxHeartRate.tanaka`).
        case ageFormula
        /// No entry and no birthday (`MaxHeartRate.defaultWithoutBirthday`).
        case noBirthdayDefault
        /// The resting HR of the user's recent nights (`baselineHR`).
        case overnightBaseline
        /// No entry and no nights yet: the typical-adult 60 bpm.
        case typicalAdultDefault
        /// A share of max HR (`estimatedLTHRFractionOfMaxHR`).
        case estimatedFromMaxHR
        /// The estimate's floor, where the share of a low max HR falls under
        /// it (`effectiveLTHR`).
        case estimateFloor
    }

    let maxHR: Source
    let restingHR: Source
    let lthr: Source
}

extension UserSettings {
    /// The sources of `effectiveMaxHR`, `effectiveRestingHR` and
    /// `effectiveLTHR`, by the same rules.
    var heartRateAnchorSources: HeartRateAnchorSources {
        HeartRateAnchorSources(maxHR: maxHRSource, restingHR: restingHRSource, lthr: lthrSource)
    }

    private var lthrSource: HeartRateAnchorSources.Source {
        if hasUserLTHR { return .entered }
        let fromMax = Int(Double(effectiveMaxHR) * TrainingLoadSeries.HeartRateAnchors.estimatedLTHRFractionOfMaxHR)
        return effectiveLTHR > fromMax ? .estimateFloor : .estimatedFromMaxHR
    }

    private var maxHRSource: HeartRateAnchorSources.Source {
        if (maxHR ?? 0) >= MaxHeartRate.minimumUserEntered { return .entered }
        return birthday == nil ? .noBirthdayDefault : .ageFormula
    }

    private var restingHRSource: HeartRateAnchorSources.Source {
        if let user = userRestingHR, user >= 30 { return .entered }
        if let baseline = baselineHR, baseline > 30 { return .overnightBaseline }
        return .typicalAdultDefault
    }
}

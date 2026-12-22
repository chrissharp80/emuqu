// The recovery-score detail screen's "Most likely explanations": which HRV,
// sleep and vitals explanations apply to this night, and their cards.

import Charts
import SwiftUI

extension RecoveryScoreDetailView {
    var mostLikelyExplanationsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading(String(localized: "Most likely explanations", bundle: LanguageManager.appBundle))
            explanationCards
        }
    }

    private var explanationCards: some View {
        VStack(spacing: 8) {
            ForEach(Array(buildExplanations().enumerated()), id: \.offset) { idx, item in
                explanationCard(index: idx + 1, title: item.title, body: item.body, badge: item.badge, badgeColor: item.badgeColor)
            }
        }
    }

    struct Explanation {
        let title: String
        let body: String
        let badge: String
        let badgeColor: Color
    }

    func buildExplanations() -> [Explanation] {
        let out = [hrvExplanation(), sleepExplanation(), vitalsExplanation()].compactMap { $0 }
        return Array(out.prefix(3))
    }

    /// A reading the score replaced with the baseline is not graded: the
    /// card says what happened to it. Otherwise above, within or below is
    /// the score's own band (`hrvBand`); the percent quoted is against the
    /// GEOMETRIC baseline exp(mean) (percent-of-ln is meaningless).
    func hrvExplanation() -> Explanation? {
        if let reason = hrvReplacedByBaseline { return RecoveryDetailCopy.replacedByBaselineExplanation(reason) }
        guard let pct = hrvPercentVsBaseline, let band = hrvBand else { return nil }
        let rmssd = Int(result.timeDomain.rmssd.rounded())
        switch band {
        case .above: return hrvAboveBaseline(rmssd: rmssd, pct: pct)
        case .below: return hrvBelowBaseline(rmssd: rmssd, pct: pct)
        case .within: return hrvWithinBaseline(rmssd: rmssd)
        }
    }

    /// Why the score replaced this night's HRV reading with the baseline;
    /// nil when it scored the reading (`HRVReadingSetAside.replacedByBaseline`).
    var hrvReplacedByBaseline: HRVReadingSetAside? {
        HRVReadingSetAside.replacedByBaseline(session.hrvDataQuality, baselineKnown: baselineStats != nil)
    }

    /// Today's HRV against the baseline on the score's own bands. Nil when
    /// the score replaced the reading, so nothing grades a value it did not
    /// use. Shared by the explanation and the action list, so they can never
    /// disagree with the score about whether HRV is "below baseline".
    var hrvBand: HRVBaselineBand? {
        guard hrvReplacedByBaseline == nil else { return nil }
        return RecoveryScoreCalculator.hrvBaselineBand(rmssd: result.timeDomain.rmssd, stats: baselineStats)
    }

    /// Today's RMSSD against the GEOMETRIC baseline exp(mean), in percent,
    /// for the explanation, the finding and the delta badge. Nil when the
    /// score replaced the reading.
    var hrvPercentVsBaseline: Double? {
        guard hrvReplacedByBaseline == nil, let mean = baselineStats?.lnRmssdMean, mean > 0 else { return nil }
        let baseline = exp(mean)
        return ((result.timeDomain.rmssd - baseline) / baseline) * 100
    }

    func hrvWithinBaseline(rmssd: Int) -> Explanation {
        Explanation(
            title: String(localized: "Within your usual range", bundle: LanguageManager.appBundle),
            body: String(format: String(localized: "Today's HRV (%dms) is in your usual band. Body is in a normal recovery window.", bundle: LanguageManager.appBundle), rmssd),
            badge: String(localized: "Stable", bundle: LanguageManager.appBundle),
            badgeColor: AppTheme.wongGood
        )
    }

    func hrvAboveBaseline(rmssd: Int, pct: Double) -> Explanation {
        Explanation(
            title: String(localized: "Above your baseline", bundle: LanguageManager.appBundle),
            body: String(format: String(localized: "Today's HRV (%dms) is %.0f%% above your average. Your body is well-recovered.", bundle: LanguageManager.appBundle), rmssd, pct),
            badge: String(localized: "Excellent", bundle: LanguageManager.appBundle),
            badgeColor: AppTheme.wongOptimal
        )
    }

    func hrvBelowBaseline(rmssd: Int, pct: Double) -> Explanation {
        Explanation(
            title: String(localized: "Below your baseline", bundle: LanguageManager.appBundle),
            // `pct` is negative here; the sentence already says "below".
            body: String(format: String(localized: "Today's HRV (%dms) is %.0f%% below your average. Recovery is reduced.", bundle: LanguageManager.appBundle), rmssd, abs(pct)),
            badge: String(localized: "Pay attention", bundle: LanguageManager.appBundle),
            badgeColor: AppTheme.wongCaution
        )
    }

    /// Locale-aware h/m abbreviations. Nil when the night's efficiency was
    /// not measured, since every explanation here is graded on it.
    func sleepExplanation() -> Explanation? {
        guard let sleep = session.sleepSnapshot, sleep.nightSleepMinutes > 0,
              let efficiency = sleep.measuredSleepEfficiency else { return nil }
        let dur = LocalizedDuration.hoursMinutes(minutes: sleep.nightSleepMinutes)
        let pct = Int(efficiency.rounded())
        if efficiency >= 95 {
            return Explanation(
                title: String(localized: "Excellent sleep quality", bundle: LanguageManager.appBundle),
                body: String(localized: "\(dur) at \(pct)% efficiency — minimal awakenings let your nervous system fully restore.", bundle: LanguageManager.appBundle),
                badge: String(localized: "Contributing factor", bundle: LanguageManager.appBundle),
                badgeColor: AppTheme.wongOptimal
            )
        }
        if efficiency >= 85 { return solidSleepExplanation(dur: dur, pct: pct) }
        return disruptedSleepExplanation(dur: dur, pct: pct)
    }

    func solidSleepExplanation(dur: String, pct: Int) -> Explanation {
        Explanation(
            title: String(localized: "Solid sleep", bundle: LanguageManager.appBundle),
            body: String(localized: "\(dur) at \(pct)% efficiency — enough to support recovery.", bundle: LanguageManager.appBundle),
            badge: String(localized: "Contributing factor", bundle: LanguageManager.appBundle),
            badgeColor: AppTheme.wongGood
        )
    }

    /// `RecoveryVitals.status` looks at breathing, temperature and SpO₂ only,
    /// so on its own it would let "All vitals at baseline … resting heart rate
    /// … within your usual range" sit under a key finding of "Sleep HR 69 bpm
    /// (+13 vs baseline)". The HR comparison the score itself uses — the strap's
    /// analysis-window mean HR (`result.timeDomain.meanHR`, the same signal
    /// `meanHRBaseline` is built from) against `meanHRBaseline`, in SD
    /// units — gates that wording.
    func sleepHRAboveBaselineExplanation() -> Explanation? {
        guard let baseline = baselineStats?.meanHRBaseline, baseline > 0,
              let sd = baselineStats?.meanHRSD, sd > 0 else { return nil }
        let delta = result.timeDomain.meanHR - baseline
        guard delta >= max(sd, 3) else { return nil }
        return Explanation(
            title: String(localized: "Sleep heart rate above baseline", bundle: LanguageManager.appBundle),
            body: String(format: RecoveryDetailCopy.sleepHRAboveBaselineFormat(effectiveVitals), Int(result.timeDomain.meanHR.rounded()), Int(delta.rounded())),
            badge: String(localized: "Pay attention", bundle: LanguageManager.appBundle),
            badgeColor: AppTheme.wongCaution
        )
    }

    func disruptedSleepExplanation(dur: String, pct: Int) -> Explanation {
        Explanation(
            title: String(localized: "Disrupted sleep", bundle: LanguageManager.appBundle),
            body: String(localized: "\(dur) at \(pct)% efficiency. Awakenings are pulling efficiency down — try to get to bed earlier tonight.", bundle: LanguageManager.appBundle),
            badge: String(localized: "Pulling score down", bundle: LanguageManager.appBundle),
            badgeColor: AppTheme.wongCaution
        )
    }

    /// "Within your usual range" is said only of vitals that were compared
    /// (`everyMeasuredVitalCompared`); with nothing to compare against, no
    /// card. Low SpO₂ alone is a low value, not one above baseline.
    func vitalsExplanation() -> Explanation? {
        guard let v = effectiveVitals, !v.isEmpty else { return nil }
        if v.status == .normal, let hr = sleepHRAboveBaselineExplanation() { return hr }
        if v.status == .elevated, !v.isRespiratoryElevated, !v.isTemperatureElevated {
            return RecoveryDetailCopy.lowSpO2Explanation
        }
        switch v.status {
        case .normal:
            guard everyMeasuredVitalCompared(v) else { return nil }
            return RecoveryDetailCopy.normalVitalsExplanation(effectiveVitals)
        case .elevated, .warning:
            return Explanation(
                title: String(localized: "Vitals above baseline", bundle: LanguageManager.appBundle),
                body: String(localized: "One or more of your overnight vitals are above your usual range. Common causes are hard training, alcohol, a warm room, dehydration or stress, and sometimes the start of an illness — worth noting.", bundle: LanguageManager.appBundle),
                badge: v.status == .warning ? String(localized: "Pay attention", bundle: LanguageManager.appBundle) : String(localized: "Watch", bundle: LanguageManager.appBundle),
                badgeColor: v.status == .warning ? AppTheme.wongAttention : AppTheme.wongCaution
            )
        }
    }

    /// Breathing and temperature are compared only with a baseline; sleep
    /// HR only with `meanHRBaseline` and its SD (as in
    /// `sleepHRAboveBaselineExplanation`); SpO₂ always, against its floor.
    private func everyMeasuredVitalCompared(_ v: RecoveryVitals) -> Bool {
        let hrBaselineKnown = (baselineStats?.meanHRBaseline ?? 0) > 0 && (baselineStats?.meanHRSD ?? 0) > 0
        return (v.restingHeartRate == nil || hrBaselineKnown)
            && (v.respiratoryRate == nil || v.respiratoryDeviation != nil)
            && (v.wristTemperature == nil || v.wristTemperatureDeviation != nil)
    }

    func explanationCard(index: Int, title: String, body: String, badge: String, badgeColor: Color) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(verbatim: "\(index).")
                .font(.system(size: dt17, weight: .semibold, design: .rounded))
                .foregroundStyle(AppTheme.textTertiary)
                .frame(width: 22, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                explanationHeader(title: title, badge: badge, badgeColor: badgeColor)
                Text(verbatim: body)
                    .font(.system(size: dt13))
                    .foregroundStyle(AppTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(AppTheme.cardBackground)
        )
    }

    func explanationHeader(title: String, badge: String, badgeColor: Color) -> some View {
        HStack {
            Text(verbatim: title)
                .font(.system(size: dt15, weight: .semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Spacer()
            Text(verbatim: badge)
                .font(.system(size: dt11, weight: .semibold))
                .foregroundStyle(badgeColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(badgeColor.opacity(0.15)))
        }
    }
}

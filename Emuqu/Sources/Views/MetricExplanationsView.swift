// The metric explanations screen: what each HRV metric measures and its
// typical range, personalized by age.

import SwiftUI
import UIKit

struct MetricExplanationsView: View {
    @Environment(SettingsManager.self) var settingsManager

    private var age: Int? {
        settingsManager.settings.age
    }

    var body: some View {
        List {
            ageBanner

            timeDomainMetrics
            timeDomainMetricsMore

            frequencyDomainMetrics
            frequencyDomainMetricsMore

            nonlinearMetrics

            derivedMetrics
        }
        .zenFormBackground()
        .navigationTitle(String(localized: "Metric Guide", bundle: LanguageManager.appBundle))
    }

    @ViewBuilder
    private var ageBanner: some View {
        if let age {
            Section {
                ageBannerRow(age)
            }
        }
    }

    private func ageBannerRow(_ age: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "person.fill")
                .foregroundStyle(AppTheme.primaryGradient)
            Text(String(localized: "Ranges shown for age \(age)", bundle: LanguageManager.appBundle))
                .font(.subheadline)
                .foregroundColor(AppTheme.textSecondary)
        }
    }

    /// Below the baseline is the score's own band (±0.5 SD of the user's
    /// ln(RMSSD) spread), as every screen calls it, not a fixed percentage.
    private var rmssdAction: String {
        String(localized: """
            The app calls a reading below your baseline once it falls more than half your usual \
            night-to-night spread under it, the same band the score uses, not a fixed percentage. Weigh a \
            drop against training, sleep and how you feel. Consistently above your average is the pattern \
            usually linked with being well recovered.
            """, bundle: LanguageManager.appBundle)
    }

    private var timeDomainMetrics: some View {
        Section {
            MetricExplanationRow(
                metric: "RMSSD",
                fullName: String(localized: "Root Mean Square of Successive Differences", bundle: LanguageManager.appBundle),
                description: rmssdDescription,
                interpretation: rmssdInterpretation,
                action: rmssdAction
            )

            MetricExplanationRow(
                metric: "SDNN",
                fullName: String(localized: "Standard Deviation of NN Intervals", bundle: LanguageManager.appBundle),
                description: String(localized: "Captures TOTAL heart rate variability — both your sympathetic (fight-or-flight) and parasympathetic (rest-and-recover) branches working together. SDNN is the big picture; RMSSD zooms into the recovery side.", bundle: LanguageManager.appBundle),
                interpretation: String(localized: "Short-term (5 min): typically 50-100+ ms. Only compare between recordings of similar duration — SDNN depends heavily on recording length. RMSSD is more consistent across different windows.", bundle: LanguageManager.appBundle),
                action: String(localized: "A declining SDNN trend alongside declining RMSSD reinforces that you need more recovery. If SDNN drops while RMSSD stays stable, your sympathetic system may be withdrawing.", bundle: LanguageManager.appBundle)
            )

        } header: {
            Text(String(localized: "Time Domain", bundle: LanguageManager.appBundle))
        }
    }

    private var timeDomainMetricsMore: some View {
        Section {
            MetricExplanationRow(
                metric: "pNN50",
                fullName: String(localized: "Recovery Fraction", bundle: LanguageManager.appBundle),
                description: String(localized: "What fraction of your heartbeats show strong parasympathetic influence? pNN50 counts successive intervals differing by >50ms — think of it as your \"recovery fraction\" per beat.", bundle: LanguageManager.appBundle),
                interpretation: pnn50Interpretation,
                action: String(localized: "Chronically below 5%? The same interventions that boost RMSSD apply: better sleep, more aerobic base training, stress reduction. Above 15% at rest means your recovery system is firing well.", bundle: LanguageManager.appBundle)
            )
        }
    }

    private var frequencyDomainMetrics: some View {
        Section {
            MetricExplanationRow(
                metric: String(localized: "LF Power", bundle: LanguageManager.appBundle),
                fullName: String(localized: "Blood Pressure Regulation (0.04-0.15 Hz)", bundle: LanguageManager.appBundle),
                description: String(
                    localized: "Often incorrectly called \"sympathetic activity\" in older references. Modern research shows LF primarily reflects your baroreceptor loop — the system that fine-tunes blood pressure — using BOTH nervous system branches.",
                    bundle: LanguageManager.appBundle
                ),
                interpretation: String(localized: "High LF at rest means active blood pressure regulation, not stress. Very low LF is uncommon at rest. Don't interpret LF in isolation — read it next to your other metrics.", bundle: LanguageManager.appBundle)
            )

            hfPowerRow
        } header: {
            Text(String(localized: "Frequency Domain", bundle: LanguageManager.appBundle))
        }
    }

    /// The HF Power row of the Frequency Domain section.
    private var hfPowerRow: some View {
        MetricExplanationRow(
            metric: String(localized: "HF Power", bundle: LanguageManager.appBundle),
            fullName: String(localized: "Vagal Signature (0.15-0.4 Hz)", bundle: LanguageManager.appBundle),
            description: String(
                localized: "This band is the one most closely associated with parasympathetic activity. HF oscillations come from respiratory sinus arrhythmia — your heart speeds up when you inhale and slows when you exhale. The stronger this coupling, the more vagal tone you have.",
                bundle: LanguageManager.appBundle
            ),
            interpretation: String(
                localized: "Higher at rest generally means stronger vagal tone. Slow breathing, like the mandala's 5.5 breaths/min (about 0.09 Hz), moves breathing-linked power into the LF band, so expect LF, not HF, to rise during those sessions.",
                bundle: LanguageManager.appBundle
            ),
            action: String(
                localized: "A rising resting HF trend over weeks usually goes with improving recovery capacity. Read it alongside RMSSD rather than on its own.",
                bundle: LanguageManager.appBundle
            )
        )
    }

    private var frequencyDomainMetricsMore: some View {
        Section {
            MetricExplanationRow(
                metric: String(localized: "LF/HF Ratio", bundle: LanguageManager.appBundle),
                fullName: String(localized: "Low- to high-frequency power ratio", bundle: LanguageManager.appBundle),
                description: String(localized: "A ratio of two frequency bands. Emuqu uses it only to help choose the analysis window; it is not read as a stress or recovery measure.", bundle: LanguageManager.appBundle),
                interpretation: String(localized: "Older references read it as a stress or recovery measure; current evidence does not support that. Rely on RMSSD and DFA \u{03B1}1.", bundle: LanguageManager.appBundle)
            )
        }
    }

    private var nonlinearMetrics: some View {
        Section {
            MetricExplanationRow(
                metric: "SD1 & SD2",
                fullName: String(localized: "Poincar\u{00E9} Plot Geometry", bundle: LanguageManager.appBundle),
                description: String(localized: "Your heart's visual fingerprint. SD1 (cloud width) captures rapid beat-to-beat variation — your parasympathetic signature. SD2 (cloud length) captures slower rhythms — the combined output of both ANS branches.", bundle: LanguageManager.appBundle),
                interpretation: String(localized: "Wide, spread-out comet shape = flexible, recovered nervous system. Tight, narrow cluster = rigid, stressed. Over time you'll recognize YOUR patterns in the Poincar\u{00E9} plot at a glance.", bundle: LanguageManager.appBundle)
            )

            dfaAlpha1Row
        } header: {
            Text(String(localized: "Nonlinear Analysis", bundle: LanguageManager.appBundle))
        }
    }

    /// The DFA α1 row, a function of its own so `nonlinearMetrics` stays
    /// under the 20-line declaration limit.
    ///
    /// This row deliberately omits the fixed resting interpretation the Help
    /// Center also omits: "separates real recovery from noise", "~0.5: Random
    /// noise — high RMSSD here is a mirage", and an action line telling the
    /// reader not to trust their own RMSSD. See
    /// `HelpScienceCatalog.dfaExplainedSections` for why none of that is
    /// supportable.
    private var dfaAlpha1Row: some View {
        MetricExplanationRow(
            metric: "DFA \u{03B1}1",
            fullName: String(localized: "Fractal Correlation (\u{03B1}1)", bundle: LanguageManager.appBundle),
            description: String(localized: "Describes the PATTERN of your beat-to-beat variation, not its size — whether successive intervals are correlated or drift independently. RMSSD misses this, so two readings with the same RMSSD can differ in \u{03B1}1.", bundle: LanguageManager.appBundle),
            interpretation: String(
                localized: "0.75-1.0: the app's resting reference range, where most resting readings sit. 0.60-0.75: below it. ~0.5: intervals close to uncorrelated. >1.0: more correlated than the range — seen with stress, and with slow breathing.",
                bundle: LanguageManager.appBundle
            ),
            action: String(localized: "The reference range is a convention, not a validated readiness scale — the published 0.75 figure comes from graded-exercise testing. Best Recovery prefers \u{03B1}1 in that range to pick a stable stretch of the night.", bundle: LanguageManager.appBundle)
        )
    }

    private var derivedMetrics: some View {
        Section {
            stressIndexRow
            readinessRow
        } header: {
            Text(String(localized: "Composite Metrics", bundle: LanguageManager.appBundle))
        }
    }

    private var stressIndexRow: some View {
        MetricExplanationRow(
            metric: String(localized: "Stress Index", bundle: LanguageManager.appBundle),
            fullName: String(localized: "Baevsky's Sympathetic Pressure Index", bundle: LanguageManager.appBundle),
            description: String(
                localized: "From Russian space medicine. Measures how rigidly your heart beats by analyzing your RR interval distribution. When stress rises, your heart rhythm narrows and becomes uniform — the Stress Index captures that compression.",
                bundle: LanguageManager.appBundle
            ),
            interpretation: stressIndexInterpretation,
            action: String(localized: "Stress Index rising while RMSSD falls is a pattern of accumulated training or life stress, short sleep, or sometimes the start of an illness. If both move in the wrong direction for 2+ days, take a rest day.", bundle: LanguageManager.appBundle)
        )
    }

    private var readinessRow: some View {
        MetricExplanationRow(
            metric: String(localized: "Readiness", bundle: LanguageManager.appBundle),
            fullName: String(localized: "Daily Quick Check (1-10)", bundle: LanguageManager.appBundle),
            description: String(
                localized: """
                    Built from this one reading. Today's RMSSD scores best when it sits close to your usual level \
                    (your own baseline of up to 60 nights once there is one, raised for a high VO2max); a large swing \
                    either way scores lower. DFA \u{03B1}1 and the balance of the stress and rest indices then adjust \
                    it, and recent hard training lifts it, since low HRV is expected then. Available from day one.
                    """,
                bundle: LanguageManager.appBundle
            ),
            interpretation: String(localized: "7+: Today's reading is close to your usual pattern — green light for intensity. 5-7: Some signals are off — listen to your body. Below 5: Several signals are well away from your usual — prioritize recovery.", bundle: LanguageManager.appBundle),
            action: String(localized: """
                When Readiness and Recovery Score disagree, that's information: Readiness sees only this reading's \
                HRV, Recovery Score adds sleep and vitals. High Readiness + low Recovery = your HRV looks fine but \
                poor sleep or elevated breathing rate is showing up.
                """, bundle: LanguageManager.appBundle)
        )
    }

    // MARK: - Age-Personalized Strings

    private var rmssdDescription: String {
        let bundle = LanguageManager.appBundle
        guard let age else {
            return String(localized: "Your core recovery metric. RMSSD measures beat-to-beat heart rate variation driven by your parasympathetic nervous system — your body's brake pedal. It is the most widely studied HRV measure for day-to-day tracking.", bundle: bundle)
        }
        let ctx = rmssdContextForExplanations(age: age)
        return String(localized: "Your core recovery metric. RMSSD measures beat-to-beat heart rate variation driven by your parasympathetic nervous system — your body's brake pedal. At \(age), typical resting RMSSD falls between \(ctx.range) (median \(ctx.median)). \(ctx.brief)", bundle: bundle)
    }

    private var rmssdInterpretation: String {
        let bundle = LanguageManager.appBundle
        guard let age else {
            return String(localized: "Highly individual — ranges from 10-120+ ms depending on age and fitness. Set your birthday in Settings to see your age-specific range. Your personal trend matters more than any single number.", bundle: bundle)
        }
        let ctx = rmssdContextForExplanations(age: age)
        return String(localized: "Around \(ctx.median) is typical for your age band. \(ctx.athleteNote). What matters most: your personal trend over weeks, not any single reading.", bundle: bundle)
    }

    private var pnn50Interpretation: String {
        let bundle = LanguageManager.appBundle
        if let age, age >= 50 {
            return String(
                localized: "At \(age), a resting pNN50 above 5% indicates active parasympathetic modulation. Above 10% is strong. Lower values are more common with age — it doesn't mean the metric is broken, it means fewer heartbeats cross the 50ms threshold as overall variability decreases.",
                bundle: bundle
            )
        }
        return String(localized: "0-5%: Low parasympathetic activity. 5-15%: Moderate — typical resting range. 15-25%+: Strong recovery tone. Tracks closely with RMSSD but is easier to intuit: \"15% of my heartbeats show strong recovery activity.\"", bundle: bundle)
    }

    /// The bands the app labels a reading with (`HRVThresholds`), so the
    /// glossary and the score screen agree: an index of 120 is "normal" in
    /// both.
    private var stressIndexInterpretation: String {
        let bundle = LanguageManager.appBundle
        let bands = String(localized: "Below 50: very low. 50-100: low. 100-150: normal. 150-200: elevated. Above 200: high, and above 300 a clear signal to recover.", bundle: bundle)
        guard let age, age >= 50 else { return bands }
        return bands + " " + String(localized: "At \(age), some baseline elevation compared to younger adults is expected — compare to YOUR average, not population norms.", bundle: bundle)
    }

    /// The age-band copy the RMSSD explainer quotes.
    struct RMSSDAgeContext {
        let range: String
        let median: String
        let brief: String
        let athleteNote: String
    }

    private func rmssdContextForExplanations(age: Int) -> RMSSDAgeContext {
        let band = Self.ageBand(age)
        return RMSSDAgeContext(range: band.range, median: band.median, brief: ageBrief(age), athleteNote: athleteNote(age))
    }

    private static func ageBand(_ age: Int) -> (range: String, median: String) {
        switch age {
        case ..<20: ("30-120 ms", "~55 ms")
        case 20 ..< 30: ("25-105 ms", "~42 ms")
        case 30 ..< 40: ("20-80 ms", "~35 ms")
        case 40 ..< 50: ("15-60 ms", "~25 ms")
        case 50 ..< 60: ("10-50 ms", "~22 ms")
        case 60 ..< 70: ("8-40 ms", "~18 ms")
        default: ("6-35 ms", "~15 ms")
        }
    }

    private func ageBrief(_ age: Int) -> String {
        let b = LanguageManager.appBundle
        switch age {
        case ..<20: return String(localized: "Your ANS is at peak dynamism.", bundle: b)
        case 20 ..< 30: return String(localized: "Your ANS is near peak capacity — sleep and fitness pay off directly.", bundle: b)
        case 30 ..< 40: return String(localized: "Aerobic fitness and sleep quality are increasingly important levers.", bundle: b)
        case 40 ..< 50: return String(localized: "An RMSSD of 25ms at \(age) reflects the same autonomic health as 42ms at 25 — the app accounts for this.", bundle: b)
        case 50 ..< 60: return String(localized: "Lower absolute numbers are expected. Consistent aerobic exercise is your strongest lever.", bundle: b)
        case 60 ..< 70: return String(localized: "What matters is YOUR baseline and trend. Many active people your age maintain strong relative tone.", bundle: b)
        default: return String(localized: "Relative patterns still carry the same meaning. A rising trend is still improving recovery.", bundle: b)
        }
    }

    private func athleteNote(_ age: Int) -> String {
        let b = LanguageManager.appBundle
        switch age {
        case ..<20: return String(localized: "Young athletes often see 70-130+ ms", bundle: b)
        case 20 ..< 30: return String(localized: "Endurance athletes your age often reach 60-120+ ms", bundle: b)
        case 30 ..< 40: return String(localized: "Active athletes your age often maintain 45-90+ ms", bundle: b)
        case 40 ..< 50: return String(localized: "Athletes your age often reach 30-75+ ms", bundle: b)
        case 50 ..< 60: return String(localized: "Active individuals your age often maintain 25-55+ ms", bundle: b)
        case 60 ..< 70: return String(localized: "Fit individuals your age often see 20-45+ ms", bundle: b)
        default: return String(localized: "Active individuals your age often maintain 15-35+ ms", bundle: b)
        }
    }
}

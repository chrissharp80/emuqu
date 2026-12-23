// The Recovery Vitals help category.

import SwiftUI

extension HelpScienceCatalog {
    static let vitals = HelpCategory(
        id: "vitals",
        title: "Recovery Vitals",
        icon: "stethoscope",
        color: AppTheme.mist,
        articles: [
            HelpArticle(
                id: "vitals-overview",
                title: "What Vitals Tell You",
                icon: "heart.circle.fill",
                summary: "Respiratory rate, SpO2, temperature, and resting HR as recovery signals",
                sections: [
                    .text("Recovery vitals from your Apple Watch add context that HRV alone can miss — overnight breathing, temperature and resting heart rate, which shift with hard training, alcohol, heat, altitude, and sometimes the start of an illness."),
                    .heading("The Vitals"),
                    .keyValue([
                        (label: "Respiratory Rate", value: "Breaths per minute during sleep. Typical during sleep: 12-18. More than 2 above your 7-day baseline is a notable deviation."),
                        (label: "Blood Oxygen (SpO2)", value: "The average of your readings over the 24 hours before the recording ends. Typical range: 95-100%. Sustained readings below 95% are worth raising with a clinician."),
                        (label: "Wrist Temperature", value: "Actual temperature with deviation from your 7-day baseline. More than 0.5°C (0.9°F) above baseline is a notable deviation."),
                        (label: "Resting Heart Rate", value: "Your overnight heart rate from the strap's analysis window, or Apple's resting heart rate when there's no strap recording. Elevated relative to your baseline often accompanies incomplete recovery.")
                    ]),
                    .heading("When Two Signals Move Together"),
                    .text("""
                        When BOTH respiratory rate AND wrist temperature sit above your baseline, the app surfaces that combination rather than letting either pass unremarked. Two signals moving together is more informative \
                        than one. It is a prompt to pay attention, not a finding — plenty of ordinary things move both numbers, including a warm bedroom, alcohol, and a hard session the day before.
                        """),
                    .note("""
                        How well this works, in numbers — and the numbers are humbling. In CONTROLLED studies, where volunteers were deliberately inoculated with flu or a cold while wearing research sensors, models on these signals separated \
                        infected from uninfected at roughly 88-92%. The often-quoted "detects it a day before symptoms" figure from that work is about something narrower: distinguishing MILD from MODERATE illness, not detecting that an \
                        infection was present at all.
                        """),
                    .warning("""
                        The real-world number is the one that matters. A prospective study of health-care workers wearing consumer smartwatches generated 665 alerts, of which 512 were acted on with a test. Across the study there were 80 \
                        infection events in total, but only 63 of them had an alert before them — 17 arrived with no warning at all. On the paper's own intent-to-treat definition the positive predictive value was 4% for SARS-CoV-2 and 9% for \
                        respiratory infections generally.
                        """),
                    .warning("""
                        Both halves of that matter. Nine or more alerts in ten were not a confirmed infection, so an alert is weak evidence on its own. And roughly one infection in five produced no alert, so silence is not reassurance. A low \
                        daily false-positive rate and a useful alert are not the same thing: on any given day infection is rare, so most positives are false even when the daily error rate looks small.
                        """),
                    .note("""
                        Two more things worth knowing about that evidence. It used a trained convolutional model over resting heart rate, respiratory rate, RMSSD, HRV entropy, a five-day history and demographics — not hand-set thresholds like \
                        the ones here. And the widely repeated "43% sensitivity, 95% specificity" pair did not come from that prospective study at all; it came from earlier retrospective work based on self-reported illness with no laboratory \
                        confirmation. Emuqu's own rule has never been tested by either method.
                        """),
                    .tip("""
                        Vitals are a 15% weighted factor in your recovery score (Tier 3). SpO2 is handled separately: when your average over the 24 hours before the recording ends is below 95%, a flat -10 applies. That is a deliberately blunt product rule for a signal with one \
                        threshold and no baseline comparison — not a clinical assessment. Apple states that Apple Watch blood-oxygen measurements are for general fitness and wellness, and are not intended for medical use.
                        """),
                    .note("""
                        Why that threshold is blunt on purpose. Across validation studies the Apple Watch averages very close to a reference oximeter — pooled bias near zero — but INDIVIDUAL readings in the 90-100% range can sit up to about \
                        six percentage points either side of the true value. A single 93% could be a true 93%, or a true 99%. Accuracy is poorer at genuinely low saturation, and optical oximetry is documented to over-read in people with \
                        darker skin. One night below 95% is a reason to look again, not a finding.
                        """),
                    .note("""
                        Tap the Vitals chip on your Dashboard to see your vitals; they also appear on the Sleep screen. Breathing rate, wrist temperature and blood oxygen need an Apple Watch. Without one, the strap's overnight heart rate still \
                        counts as your resting heart rate, so once you have a heart-rate baseline the vitals part of the score uses that alone — and sleep stages still work via HRV classification from your chest strap.
                        """)
                ]
            )
        ]
    )
}

// The HRV Science category's Metrics Reference article: one section per
// metric, the readiness entry, and the article that assembles them.

import SwiftUI

extension HelpScienceCatalog {
    /// The metrics that are not age-dependent — SDNN, pNN50, heart rate, LF/HF
    /// power and the rest — as shared copy with actionable guidance. Each metric
    /// keeps its own factory so the copy for one never crowds out the others.
    private static func metricsGuideSharedSections() -> [ArticleSection] {
        [
            sdnnSection(),
            pnn50Section(),
            heartRateSection(),
            lfPowerSection(),
            hfPowerSection(),
            lfhfRatioSection(),
            poincareSection(),
            dfaAlpha1Section(),
            stressIndexSection(),
            readinessSection()
        ].flatMap { $0 }
    }

    /// SDNN
    private static func sdnnSection() -> [ArticleSection] {
        [
                .heading("SDNN — Total Autonomic Power"),
                .text("Standard Deviation of all NN intervals. Unlike RMSSD which only captures beat-to-beat changes, SDNN reflects TOTAL heart rate variability — both your sympathetic (fight-or-flight) and parasympathetic (rest-and-recover) branches working together."),
                .keyValue([
                    (label: "What it measures", value: "Overall autonomic nervous system capacity — both branches combined"),
                    (label: "Higher means", value: "Greater overall ANS flexibility — your body can respond to diverse demands"),
                    (label: "Lower means", value: "Less overall variability than usual — common after poor sleep, hard training or stress"),
                    (label: "Typical range", value: "Short-term (5 min): 50-100+ ms. Depends heavily on recording duration.")
                ]),
                .tip("Compare SDNN only between recordings of similar duration. A 5-minute and 8-hour recording aren't comparable because slower rhythms need time to express. RMSSD is more consistent across different recording lengths — that's why it's the primary recovery metric."),
                .divider
        ]
    }

    /// pNN50
    private static func pnn50Section() -> [ArticleSection] {
        [
                .heading("pNN50 — Recovery Fraction"),
                .text("The percentage of successive heartbeats that differ by more than 50ms. Think of it as: \"What fraction of my heartbeats are showing strong parasympathetic influence right now?\""),
                .keyValue([
                    (label: "What it measures", value: "The proportion of heartbeats with significant vagal modulation"),
                    (label: "0-5%", value: "Low. Common during stress, after poor sleep, or after hard training"),
                    (label: "5-15%", value: "Moderate — a typical resting range"),
                    (label: "15-25%+", value: "High — at rest, usually seen alongside a high RMSSD"),
                    (label: "Why it matters", value: "Sometimes easier to intuit than RMSSD: \"15% of my heartbeats show strong recovery activity\" is tangible")
                ]),
                .divider
        ]
    }

    /// Heart Rate
    private static func heartRateSection() -> [ArticleSection] {
        [
                .heading("Heart Rate — The Essential Context"),
                .text("Mean HR, Min HR, and Max HR aren't just side numbers — they're essential context for interpreting everything else. HRV without heart rate is only half the picture."),
                .keyValue([
                    (label: "Mean HR", value: "Your average during the 5-min analysis window. Lower at rest = fitter cardiovascular system. Typical resting: 50-80 bpm."),
                    (label: "Min HR", value: "Lowest rate in the full recording. During overnight sessions, this typically occurs in deep sleep — it's a marker of your deepest recovery state."),
                    (label: "Max HR", value: "Highest rate in the full recording. Overnight spikes may indicate disrupted sleep, movement, or stress dreams.")
                ]),
                .text("Your overnight heart rate, against your own baseline, moves the HRV part of the recovery score by up to 10 points: lower than usual adds, higher subtracts. On a night with sleep data the HRV part is one weighted share of the score, so the effect on the final number is smaller. A rise of 5+ bpm over your usual level suggests incomplete recovery even if RMSSD looks normal."),
                .note("Resting HR above baseline with RMSSD below baseline is a pattern worth watching. It commonly follows hard training, short sleep, alcohol or stress, and sometimes illness. If it lasts several days, an easier day is reasonable."),
                .divider
        ]
    }

    /// LF Power
    private static func lfPowerSection() -> [ArticleSection] {
        [
                .heading("LF Power — Not What You Think"),
                .text("""
                    Low Frequency power (0.04-0.15 Hz). Often incorrectly called \"sympathetic activity\" in older references. Modern research has debunked this — LF actually reflects your baroreceptor loop, the system that constantly fine-tunes blood \
                    pressure, using BOTH nervous system branches.
                    """),
                .keyValue([
                    (label: "What it actually measures", value: "Baroreceptor-mediated blood pressure regulation — a mixed signal"),
                    (label: "High LF at rest", value: "Active blood pressure regulation. Not necessarily stress."),
                    (label: "Very low LF", value: "Uncommon at rest. Read it next to your other metrics rather than on its own"),
                    (label: "Bottom line", value: "Don't interpret LF in isolation. It's context for other metrics, not a standalone verdict.")
                ]),
                .note("The \"LF = sympathetic\" myth was debunked by Billman (2013) and Reyes del Paso (2013). LF power during rest is substantially mediated by vagal activity. The app includes it for completeness but never uses it as a primary recovery indicator."),
                .divider
        ]
    }

    /// HF Power
    ///
    /// This section must not say slow breathing "directly increases
    /// HF power" or that the mandala's ~5.5 breaths/minute shows up
    /// there. It does not, under the bands this app uses. HF is 0.15-0.40 Hz,
    /// which is 9-24 breaths/minute. 5.5 breaths/minute is 0.092 Hz, and 0.092
    /// falls inside LF (0.04-0.15). Slow breathing does amplify respiratory
    /// sinus arrhythmia — but with fixed spectral bands
    /// the enlarged peak MOVES OUT of HF and into LF. Users following such a tip
    /// would watch HF drop while doing the thing the tip said would
    /// raise it, and conclude the reading was broken.
    private static func hfPowerSection() -> [ArticleSection] {
        [
                .heading("HF Power — Your Vagal Signature"),
                .text("""
                    High Frequency power (0.15-0.4 Hz), the band most closely tied to parasympathetic activity. These oscillations come from respiratory sinus arrhythmia — your heart speeds up when you inhale and slows \
                    when you exhale. That band corresponds to breathing between about 9 and 24 breaths per minute, which is where normal resting breathing sits.
                    """),
                .keyValue([
                    (label: "What it measures", value: "Parasympathetic (vagal) activity via your breathing-heart rate coupling"),
                    (label: "Higher means", value: "Strong vagal tone — your recovery system is engaged and responsive"),
                    (label: "Lower means", value: "Reduced vagal activity, or simply that you were breathing more slowly than the band covers"),
                    (label: "Key insight", value: "HF depends on your breathing RATE, not just your vagal tone. Breathe slower than ~9 per minute and the signal moves to a different band.")
                ]),
                .tip("""
                    If you used the breathing mandala, expect LF power to rise and HF to FALL — that is the expected result, not a bad reading. The mandala paces you at ~5.5 breaths/minute (0.092 Hz), and that sits \
                    inside the LF band (0.04-0.15 Hz), below HF's 0.15 Hz floor. The breathing is amplifying respiratory sinus arrhythmia exactly as intended; the enlarged peak simply lands in LF. This is also why LF/HF \
                    climbs during a paced-breathing reading, and why that particular rise says nothing about stress.
                    """),
                .divider
        ]
    }

    /// LF/HF Ratio
    ///
    /// The bands here must not read "Parasympathetic dominant",
    /// "Balanced", "Sympathetically shifted". Thirty lines above, `lfPowerSection`
    /// correctly tells the reader that the LF-equals-sympathetic idea was
    /// debunked, citing Billman 2013 — whose paper is titled, in full, "The
    /// LF/HF ratio does not accurately measure cardiac sympatho-vagal balance".
    /// Citing the refutation and then printing the conclusion it refutes is wrong.
    ///
    /// The bands are described by what they are: positions in a ratio's
    /// range. The four rows stay, and the ratio is still charted and
    /// trended; no autonomic verdict is attached to them.
    ///
    /// Note this does NOT touch `HRVSleepStageClassifier`, which uses LF/HF as
    /// a REM-versus-N2 discriminator. "This ratio separates two sleep stages"
    /// is a different and better-supported claim than "this ratio measures
    /// autonomic balance" (Vanoli 1995, Herzig 2017).
    private static func lfhfRatioSection() -> [ArticleSection] {
        [
                .heading("LF/HF Ratio — A Trend, Not a Verdict"),
                .text("The ratio of Low Frequency to High Frequency power. Its value is in how it moves for YOU across days, not in where a single reading lands. Both bands move with breathing rate as much as with autonomic state, so a single number carries less than it appears to."),
                .keyValue([
                    (label: "< 1.0", value: "HF power exceeds LF. Common at rest, and expected when breathing normally rather than slowly."),
                    (label: "1.0-2.0", value: "The most common resting range."),
                    (label: "2.0-5.0", value: "LF clearly exceeds HF. Seen with stress and caffeine — and also, reliably, with slow or paced breathing."),
                    (label: "> 5.0", value: "Well above the usual resting range. Read it next to your RMSSD, sleep and recent training before drawing a conclusion.")
                ]),
                .warning("""
                    This is the most debated metric in HRV, and the debate is settled enough to say plainly: the ratio does not measure the balance between your sympathetic and parasympathetic systems. Billman (2013) took that interpretation apart \
                    directly, and it fails for the reason given in the LF section above — LF is not a sympathetic signal. Watch the ratio's trend if you find it useful, but rely on RMSSD for recovery decisions.
                    """),
                .divider
        ]
    }

    /// SD1 / SD2
    private static func poincareSection() -> [ArticleSection] {
        [
                .heading("SD1 & SD2 — Your Heart's Fingerprint"),
                .text("From the Poincar\u{00E9} scatter plot — each heartbeat interval plotted against the next one. The resulting cloud of points creates a visual fingerprint of your autonomic state that numbers alone can't convey."),
                .keyValue([
                    (label: "SD1", value: "Width of the cloud. Captures rapid beat-to-beat variation — mathematically equivalent to RMSSD/\u{221A}2. This is your parasympathetic signature."),
                    (label: "SD2", value: "Length of the cloud. Captures slower rhythms and overall variability — the combined output of both ANS branches."),
                    (label: "The shape tells the story", value: "A wide, spread-out comet means more beat-to-beat variation; a tight, narrow cluster means less. Compare it with your own past plots rather than a fixed ideal.")
                ]),
                .text("Look at the Poincar\u{00E9} plot in your reports. Over time you'll develop an intuition for what YOUR recovered and stressed patterns look like — it's often more immediately insightful than any single number."),
                .divider
        ]
    }

    /// DFA α1
    ///
    /// No fixed resting interpretation here either — the same rule as
    /// `dfaExplainedSections`, in shorter form. See that comment
    /// for why; the short version is that the 0.75 anchor is an exercise
    /// finding, and measured deep sleep (N3, PMC4100066) sits around
    /// \u{03B1}1 0.78 with a wide spread, so a "white noise, not real
    /// recovery" line below 0.75 would contradict normal sleep.
    private static func dfaAlpha1Section() -> [ArticleSection] {
        [
                .heading("DFA \u{03B1}1 — Correlation Structure"),
                .text("Detrended Fluctuation Analysis. Where RMSSD measures how much your intervals vary, \u{03B1}1 describes how those variations are patterned — whether successive intervals are correlated with one another or drift independently. It is a different question, not a better answer."),
                dfaRestingRangeTable,
                .tip("\u{03B1}1 has its own article (\"DFA \u{03B1}1 — The Hidden Gem\") covering where the numbers come from and why the resting ranges are a convention rather than a validated scale."),
                .divider
        ]
    }

    /// Stress Index
    private static func stressIndexSection() -> [ArticleSection] {
        [
                .heading("Stress Index — How Uniform Your Rhythm Is"),
                .text("""
                    From Russian space medicine — originally developed to monitor cosmonauts. Measures how rigidly your heart is beating by analyzing the shape of your RR interval distribution. When stress rises, your heart rhythm narrows and becomes \
                    uniform; the Stress Index captures that compression.
                    """),
                .keyValue([
                    (label: "< 50", value: "The low end of the range. Typical of good sleep or deep relaxation."),
                    (label: "50-100", value: "The usual resting range."),
                    (label: "100-150", value: "Somewhat above the usual resting range. Caffeine, light activity or mild stress can all do this."),
                    (label: "150-300", value: "Well above the usual resting range. Read it next to your RMSSD, sleep and recent training."),
                    (label: "> 300", value: "Far above the usual resting range. If your RMSSD is also low, an easier day is a reasonable choice; repeat the reading if it surprises you.")
                ]),
                .note("Read Stress Index alongside RMSSD: RMSSD tracks how much your intervals vary from beat to beat, while Stress Index tracks how narrow their overall spread is. When both move the unusual way for 2+ days, consider an easier day."),
                .divider
        ]
    }

    /// The Readiness entry. It must describe `StressAnalyzer.computeReadinessScore`
    /// as it is. It is a nearness score, not a "better or worse" one: a night
    /// 31% above the usual RMSSD earns no RMSSD points, and α1 and the PNS/SNS
    /// balance can then take it to 3.5 under a 95 Recovery Score.
    private static let ansReadinessExplanation = """
        Available from day one. Starts at a neutral 5. RMSSD within 15% of your usual level adds 2, within 30% adds 1, and more than 40% below or 50% above it takes 2 off \
        (population ranges stand in until you have a baseline). DFA \u{03B1}1 between 0.75 and 1.0 adds 2, between 0.60 and 1.25 adds 0.5, and anything else takes 1 off. \
        The PNS/SNS balance moves it by up to 1.5 either way, and recent hard training lifts it, since low HRV is expected then. It rewards being near your norm rather than \
        above it, so a night well above your usual HRV can still score low when \u{03B1}1 and the PNS/SNS balance pull it down.
        """

    /// Readiness & Recovery Score
    private static func readinessSection() -> [ArticleSection] {
        [
                .heading("Readiness (1-10) vs Recovery Score (0-100)"),
                .text("Two composite scores that serve different purposes at different stages of your baseline development."),
                .keyValue([
                    (label: "Readiness (1-10)", value: ansReadinessExplanation),
                    (label: "Recovery Score (0-100)", value: """
                        Compares you with your own baseline from the fourth night. Full z-score normalization using up to 60 days of historical data, \
                        integrating sleep quality and vitals (respiratory rate, wrist temperature, resting heart rate). The complete picture.
                        """)
                ]),
                .text("Once your Recovery Score activates, it becomes the primary indicator on your dashboard. Readiness remains in your detailed report as a quick sanity check."),
                .tip("""
                    When Readiness and Recovery Score disagree, that's information: Readiness sees only HRV and your recent training; Recovery Score integrates sleep and vitals. High Readiness + low Recovery Score = your HRV looks fine today but poor sleep or elevated breathing \
                    rate is showing up. Low Readiness + decent Recovery Score = today's HRV dipped but your sleep and vitals fundamentals look solid.
                    """)
        ]
    }

    static func metricsGuide(forAge age: Int?) -> HelpArticle {
        var introSections: [ArticleSection] = [
            .text("Every metric in the app tells you something specific about YOUR body. This guide explains what each one means for you in practice — not just definitions, but what your numbers should look like, what moves them, and what to actually do about it.")
        ]

        introSections += rmssdIntroSections(forAge: age)
        let sharedSections = metricsGuideSharedSections()

        return HelpArticle(
            id: "metrics-guide",
            title: "Metrics Reference",
            icon: "list.bullet.rectangle",
            summary: "Complete guide to every HRV metric — ranges, interpretation, and what to do",
            sections: introSections + sharedSections
        )
    }
}

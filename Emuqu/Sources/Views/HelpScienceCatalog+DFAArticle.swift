// The HRV Science category's standalone DFA alpha1 article: what it adds,
// its resting ranges and how it reads during exercise.

import SwiftUI

extension HelpScienceCatalog {
    /// The standalone DFA \u{03B1}1 article — the one metric that gets its own piece,
    /// because it describes something the amplitude metrics cannot.
    static func dfaExplainedArticle() -> HelpArticle {
        HelpArticle(
            id: "dfa-explained",
            title: "DFA \u{03B1}1 — The Hidden Gem",
            icon: "waveform.circle.fill",
            summary: "What fractal correlation adds to the amplitude metrics",
            sections: dfaExplainedSections
        )
    }

    /// The body of the DFA article, kept apart from its metadata.
    ///
    /// This article must not run a fixed resting-\u{03B1}1
    /// interpretation: 0.75-1.0 as "the gold standard … consolidated and
    /// load-bearing", \u{03B1}1 near 0.5 as "not recovery", and a high RMSSD
    /// alongside it as "a mirage". None of that is established. The published
    /// 0.75 anchor comes from graded EXERCISE protocols, where \u{03B1}1 falls as
    /// intensity rises; it was never a resting readiness band.
    ///
    /// The deciding evidence is internal, not literary. Deep sleep — the
    /// stage most associated with physical restoration — carries the LOWEST
    /// \u{03B1}1 of the night. `WindowSelector.RecoveryWindow` cites the figures
    /// (PMC4100066): N1 0.89 \u{00B1} 0.23, N2 0.85 \u{00B1} 0.16, N3 0.78 \u{00B1} 0.21.
    /// N3 sits on the bottom EDGE of the 0.75 "gold standard" line, with a
    /// spread wide enough that a large share of perfectly normal deep sleep
    /// falls below it. A band whose lower bound bisects the most restorative
    /// stage of the night cannot be the line between real recovery and noise.
    ///
    /// Care is needed with the neighbouring claim. `HRVSleepStageClassifier`
    /// cites Bunde 2000 / Penzel 2003 for deep sleep being "~0.5-0.7", and
    /// those papers do report NREM heart rates as essentially uncorrelated —
    /// but ABOVE the breathing-cycle timescale, which is not where \u{03B1}1 is
    /// measured. \u{03B1}1 is the short-scale exponent, inside the respiratory
    /// band. Both citations are sound about different scales; only the
    /// PMC4100066 figures speak to \u{03B1}1 directly, so those are the ones
    /// quoted to users. See the note in `HRVSleepStageClassifier`.
    ///
    /// What survives: \u{03B1}1 describes correlation structure rather than
    /// amplitude, which is genuinely something RMSSD does not capture, and the
    /// ranges are still worth showing, so they are shown as ranges.
    private static var dfaExplainedSections: [ArticleSection] {
        [
            .text("""
                DFA \u{03B1}1 (Detrended Fluctuation Analysis, short-term scaling exponent) is the least intuitive number the app computes. RMSSD tells you HOW MUCH your beat-to-beat intervals vary. \u{03B1}1 describes the PATTERN of that variation — \
                whether successive intervals are correlated with each other or drift independently. Two recordings can share an RMSSD and differ in \u{03B1}1.
                """),
            .heading("What the number describes"),
            .text("""
                Around 1.0, intervals are strongly correlated — each one carries information about the next. Around 0.5, they are statistically uncorrelated. Neither of those is a verdict on you. \u{03B1}1 moves with intensity, with sleep stage, with \
                posture and with breathing, so the same value means different things in different contexts.
                """)
        ] + dfaRangeSections
    }

    /// The range table and the two notes that qualify it.
    private static var dfaRangeSections: [ArticleSection] {
        [
            .heading("Typical resting ranges"),
            dfaRestingRangeTable,
            .note("""
                Where the numbers come from: the 0.75 figure is well established as a threshold marker during GRADED EXERCISE, where \u{03B1}1 falls predictably as intensity rises (Rogers & Gronwald). Its use as a fixed RESTING readiness scale is this \
                app's own convention and is not validated. Sleep research is a good reason for caution about it: \u{03B1}1 is at its lowest during deep sleep — around 0.78 for N3 against 0.85 for N2 and 0.89 for N1 — which puts the stage most \
                associated with physical restoration at the very bottom of the range above, not the top.
                """)
        ] + dfaLiveExerciseNotes
    }

    /// The five DFA \u{03B1}1 resting bands. One table, shown both in the
    /// \u{03B1}1 article and in the metrics guide, so the two cannot drift.
    static var dfaRestingRangeTable: ArticleSection {
        .keyValue([
            (label: "0.75-1.0", value: "The most common range for a resting adult recording. The app treats it as its reference range."),
            (label: "0.60-0.75", value: "Below the reference range. Common, and on its own not a concern."),
            (label: "~0.5", value: "Intervals close to uncorrelated. Uncommon in a resting adult recording — worth repeating the reading."),
            (label: ">1.0", value: "More correlated than the reference range. Seen with stress and with mental load, and also simply with slow, regular breathing."),
            (label: "<0.5", value: "Outside the range these bands were characterised over — worth a second reading before reading anything into it.")
        ])
    }

    /// The two notes that qualify the resting bands — where the 0.75 anchor
    /// comes from, and how much a live in-workout value can be trusted.
    private static var dfaLiveExerciseNotes: [ArticleSection] {
        [
            .note("""
                One more caveat, for the live \u{03B1}1 readout during workouts. Even a chest strap is not the same as an ECG for this metric: against ECG, chest-strap \u{03B1}1 shows limits of agreement of about \u{00B1}10% at low intensity, \
                widening to roughly +58% / \u{2212}41% at high intensity. The band the app shows you (Easy / Threshold / Hard) is a reasonable live guide, but a single \u{03B1}1 value at hard effort carries a lot of uncertainty, and that is \
                before anything the artifact filter has had to correct.
                """),
            .tip("The default window selection method (Best Recovery) prefers windows with \u{03B1}1 in the 0.75-1.0 range, which is how it lands on a stable, low-movement stretch of the night rather than a restless one. That is a window-picking rule, not a judgement about the reading it produces.")
        ]
    }
}

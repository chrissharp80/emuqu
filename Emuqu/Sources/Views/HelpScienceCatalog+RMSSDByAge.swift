// RMSSD by age: the population age bands and the RMSSD sections of the
// Metrics Reference, personalized when the age is known.

import SwiftUI

extension HelpScienceCatalog {
    /// One age band's RMSSD reference copy. The literal token `{age}` inside
    /// `context` stands in for the reader's actual age and is substituted at
    /// lookup, since a stored string cannot interpolate.
    private struct RMSSDAgeBand {
        let upperBound: Int
        let groupLabel: String
        let range: String
        let median: String
        let context: String
        let athleteGroup: String
        let athleteRange: String
    }

    /// Age-banded RMSSD norms. Kept as a table rather than a switch so the copy
    /// for one decade can be edited without reading the other six.
    private static let rmssdAgeBands: [RMSSDAgeBand] = [
        RMSSDAgeBand(
            upperBound: 20, groupLabel: "Under 20", range: "30-120 ms", median: "~55 ms",
            context: "Your autonomic nervous system is at its most dynamic. High variability is normal and expected — enjoy it. Focus on building consistent habits now.",
            athleteGroup: "Young athletes", athleteRange: "70-130+ ms"
        ),
        RMSSDAgeBand(
            upperBound: 30, groupLabel: "20s", range: "25-105 ms", median: "~42 ms",
            context: "Your ANS is near peak capacity. You have a wide range to work with, and good sleep and fitness habits pay off directly in higher HRV.",
            athleteGroup: "Endurance athletes in their 20s", athleteRange: "60-120+ ms"
        ),
        RMSSDAgeBand(
            upperBound: 40, groupLabel: "30s", range: "20-80 ms", median: "~35 ms",
            context: "Your parasympathetic tone is starting a gradual, natural decline. Aerobic fitness and sleep quality become increasingly important levers for maintaining strong HRV.",
            athleteGroup: "Active athletes in their 30s", athleteRange: "45-90+ ms"
        ),
        RMSSDAgeBand(
            upperBound: 50, groupLabel: "40s", range: "15-60 ms", median: "~25 ms",
            context: "HRV has declined meaningfully from your 20s — that's biology, not a problem. An RMSSD of 25ms at {age} reflects the same relative autonomic health as 42ms at 25. Your personal baseline is what matters now.",
            athleteGroup: "Athletes in their 40s", athleteRange: "30-75+ ms"
        ),
        RMSSDAgeBand(
            upperBound: 60, groupLabel: "50s", range: "10-50 ms", median: "~22 ms",
            context: "Your autonomic nervous system has matured significantly. Lower absolute numbers are completely expected. Consistent aerobic exercise is the single strongest lever for maintaining parasympathetic tone at this stage.",
            athleteGroup: "Active individuals in their 50s", athleteRange: "25-55+ ms"
        ),
        RMSSDAgeBand(
            upperBound: 70, groupLabel: "60s", range: "8-40 ms", median: "~18 ms",
            context: "Decades of life bring natural changes in autonomic function. What matters is YOUR baseline and how it trends. Many active people in their 60s maintain strong relative parasympathetic tone through consistent exercise and quality sleep.",
            athleteGroup: "Fit individuals in their 60s", athleteRange: "20-45+ ms"
        ),
        RMSSDAgeBand(
            upperBound: Int.max, groupLabel: "70+", range: "6-35 ms", median: "~15 ms",
            context: "HRV values are naturally lower, but the relative patterns still carry the same meaning. A rising trend in YOUR numbers still means improving recovery; a falling trend still means your body needs attention.",
            athleteGroup: "Active individuals over 70", athleteRange: "15-35+ ms"
        )
    ]

    /// The band this age falls in, with `{age}` resolved in its copy.
    ///
    /// The last band (70+) is open-ended: every age no earlier band takes
    /// falls to it, so its `upperBound` is never compared.
    ///
    /// Returns the band itself rather than a five-member tuple (which would be
    /// `RMSSDAgeBand` minus `upperBound`, member for member, under a
    /// `large_tuple` waiver).
    private static func rmssdContext(forAge age: Int) -> RMSSDAgeBand {
        let band = rmssdAgeBands.dropLast().first { age < $0.upperBound } ?? rmssdAgeBands[rmssdAgeBands.count - 1]
        return RMSSDAgeBand(
            upperBound: band.upperBound,
            groupLabel: band.groupLabel,
            range: band.range,
            median: band.median,
            context: HelpLocalization.format(band.context, ["age": "\(age)"]),
            athleteGroup: band.athleteGroup,
            athleteRange: band.athleteRange
        )
    }

    /// The RMSSD portion of the metrics guide.
    ///
    /// Personalised against the reader's age band when we know it, generic when
    /// we do not — genuinely different copy rather than a formatting variation,
    /// which is why it is a branch and not a parameter.
    static func rmssdIntroSections(forAge age: Int?) -> [ArticleSection] {
        guard let age else {
            return [.tip("Set your birthday in Settings \u{2192} Profile to see ranges personalized for your age. For now, here are general population guidelines — what matters most is YOUR trend over time.")]
                + genericRMSSDSections()
        }
        return [.tip(HelpLocalization.format("These ranges are calibrated for your age ({age}). Your autonomic nervous system at {age} is different from a 25-year-old's — that's normal physiology. What matters most is YOUR personal trend over time, not how your numbers compare to someone else's.", ["age": "\(age)"]))]
            + personalizedRMSSDSections(forAge: age)
    }

    /// The definition of RMSSD — identical whether or not we know the reader's age.
    private static func rmssdOpening() -> [ArticleSection] {
        [
            .heading("RMSSD — Your Core Recovery Metric"),
            .text("Root Mean Square of Successive Differences. Measures the beat-to-beat variation in your heart rate, driven primarily by your parasympathetic (rest-and-digest) nervous system. It is the most widely studied HRV measure for day-to-day tracking."),
            .keyValue([
                (label: "What it measures", value: "Parasympathetic nervous system activity — your body's \"brake pedal\""),
                (label: "Higher means", value: "Stronger vagal tone, better recovery capacity, more resilient nervous system"),
                (label: "Lower means", value: "Reduced recovery, accumulated stress, or incomplete adaptation to training")
            ])
        ]
    }

    /// The log-transform note and the what-moves-it list that close the RMSSD
    /// entry in both the personalised and the generic variant.
    private static func rmssdMovers() -> [ArticleSection] {
        [
            .note("""
                The app uses ln(RMSSD) — the natural log — for scoring and trend analysis. The log transform reduces the impact of outliers and makes day-to-day changes more proportional. A jump from 30\u{2192}60 ms and 60\u{2192}120 ms both represent \
                the same relative improvement in log space.
                """),
            .note("""
                Why a percentage is the wrong unit. A 20% drop means something very different for someone whose RMSSD swings 15% day to day than for someone whose swings 40%. The published approach (Plews, Buchheit) is to express today \
                against YOUR own spread — the smallest worthwhile change, half a standard deviation of your log-transformed baseline. That is what the app computes, and why the same millisecond drop can read as "stable" one week and \
                "below baseline" another.
                """),
            .heading("What Moves Your RMSSD"),
            .bullets([
                "Drives it UP: quality sleep, aerobic fitness, proper recovery between hard sessions, hydration, relaxation techniques",
                "Drives it DOWN: poor sleep, heavy sustained training load, alcohol (even moderate amounts), illness, acute stress, dehydration",
                "Below your own normal: no fixed percentage is used. The app converts ln(RMSSD) to a z-score against your rolling baseline and treats ±0.5 SD as no meaningful change — the smallest-worthwhile-change band from Plews and Buchheit",
                "Consistently above your average is the pattern usually associated with being well recovered"
            ]),
            .divider
        ]
    }

    /// RMSSD copy quoting the reader's own age band.
    private static func personalizedRMSSDSections(forAge age: Int) -> [ArticleSection] {
        let ctx = rmssdContext(forAge: age)
        return rmssdOpening() + [
            .text(HelpLocalization.format("For your age group ({group}):", ["group": HelpLocalization.string(ctx.groupLabel)])),
            .keyValue([
                (label: "Your typical range", value: HelpLocalization.format("{range} (median {median})", ["range": ctx.range, "median": ctx.median])),
                (label: "Above median", value: "Your parasympathetic system is responding well — strong recovery capacity for your age"),
                (label: "Below median", value: "Room to improve through better sleep, stress management, or aerobic fitness"),
                (label: ctx.athleteGroup, value: HelpLocalization.format("Often {range}", ["range": ctx.athleteRange]))
            ]),
            .text(ctx.context)
        ] + rmssdMovers()
    }

    /// RMSSD copy for a reader whose age we do not know: the full age table.
    private static func genericRMSSDSections() -> [ArticleSection] {
        rmssdOpening() + [
            .text("General population ranges (age-dependent):"),
            .keyValue([
                (label: "Age 20-29", value: "Typical: 25-105 ms (median ~42 ms)"),
                (label: "Age 30-39", value: "Typical: 20-80 ms (median ~35 ms)"),
                (label: "Age 40-49", value: "Typical: 15-60 ms (median ~25 ms)"),
                (label: "Age 50+", value: "Typical: 6-50 ms, lower with each decade (median ~22 ms in the 50s, ~18 ms in the 60s, ~15 ms over 70)"),
                (label: "Endurance athletes", value: "Often 20-50% above age norms")
            ])
        ] + rmssdMovers()
    }
}

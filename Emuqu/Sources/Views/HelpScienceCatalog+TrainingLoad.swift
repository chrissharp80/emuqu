// The Training Load help category.

import SwiftUI

extension HelpScienceCatalog {
    @MainActor static let trainingLoad = HelpCategory(
        id: "training",
        title: "Training Load",
        icon: "figure.run",
        color: AppTheme.terracotta,
        articles: [
            HelpArticle(
                id: "elevation-accuracy",
                title: "How Emuqu Measures Elevation",
                icon: "mountain.2.fill",
                summary: "Barometric altitude, and the signal processing behind your elevation gain",
                sections: [
                    .text("Elevation gain is one of the hardest metrics in a fitness app to get right. GPS altitude has ±5–10 m of noise per fix; sum it naively over a 60-min walk and you get 2× the real climb. Emuqu implements the sports-biomechanics sensor-fusion approach instead."),
                    .heading("What we do"),
                    .steps([
                        "During your walk, the app collects every reading from the iPhone's barometric pressure sensor (CMAltimeter) at ~1 Hz. Every sample is buffered — nothing is discarded at collect time.",
                        "At session stop, the full sample buffer runs through a symmetric moving-average smoother (a 15-second window, timed by each sample's timestamp). This matches the ~8 s complementary-filter time constant recommended in the sports-fusion literature.",
                        "Gain and loss are summed from the smoothed signal: a climb or descent counts once the smoothed altitude turns back by 2 m — well above the CMAltimeter documented noise floor (0.3–0.5 m).",
                        "The processed value is written to the session archive. The live ticker showing elevation during your walk is just a rough estimate; the number that lands in History is the properly-processed one."
                    ]),
                    .heading("Why this is more accurate than threshold-on-raw"),
                    .bullets([
                        "Barometric readings have random noise. Per-sample differencing accumulates bias (√N × noise) over a session.",
                        "Smoothing BEFORE differencing kills high-frequency noise without biasing the sustained trend — the actual climb.",
                        "The offline smoother has zero phase lag (symmetric kernel) — so the climbs aren't shifted in time.",
                        "A small threshold (2 m) on the smoothed signal catches only real terrain changes, not sensor jitter."
                    ]),
                    .note("Every iPhone since iPhone 6 has a barometer. If the barometer isn't available, the app falls back to GPS altitude and counts only changes of 5 m or more, which is much less precise."),
                    .heading("Looking up terrain elevation"),
                    .text("""
                        Any session with a GPS route can also be checked against a terrain map. Open the session summary and tap \"Look up and save real elevation\". This sends up to 100 points from your route, rounded to about 11 m, \
                        to OpenTopoData, a public elevation service, which returns terrain heights from USGS NED 10 m data in the US and NASA SRTM 30 m elsewhere. The app counts only sustained climbs of 15 m or more and saves the result to \
                        the session. It needs a network connection, and it is an approximation — most useful for a session recorded without the barometer, where it is much closer to truth than raw GPS altitude.
                        """),
                    .heading("Why no raw-GPS-altitude smoothing?"),
                    .text("GPS vertical accuracy is ±5–10 m per fix. Over a typical walk that integrates to massive overcount or severe undercount depending on the threshold. It isn't signal to be extracted — you need a different sensor. That's what the barometer is for."),
                    .heading("References"),
                    .bullets([
                        "Barczyk & Nemra 2014 — \"A Sensor Fusion Method for Tracking Vertical Velocity and Height Based on Inertial and Barometric Altimeter Measurements,\" PMC4179067.",
                        "Apple CMAltimeter documentation — sub-meter barometric accuracy in steady conditions.",
                        "Zaliva & Franchetti (Carnegie Mellon) — Barometric + GPS altitude fusion whitepaper."
                    ])
                ]
            ),
            HelpArticle(
                id: "training-metrics",
                title: "Training Metrics Explained",
                icon: "chart.bar.fill",
                summary: "ATL, CTL, TSB, ACWR, Monotony, and Strain — what they mean for your training",
                sections: [
                    .text("Training load integration pulls workout data from Apple Health and calculates key metrics used by elite athletes and coaches worldwide."),
                    .heading("The Core Metrics"),
                    .keyValue([
                        (label: "ATL", value: "Acute Training Load — 7-day exponentially weighted average. Represents recent fatigue."),
                        (label: "CTL", value: "Chronic Training Load — 42-day exponentially weighted average. Represents fitness."),
                        (label: "TSB", value: "Training-load balance (form) — CTL minus ATL. Positive = fresh, negative = fatigued."),
                        (label: "ACWR", value: "Acute:Chronic Workload Ratio — ATL / CTL. Flags rapid load spikes relative to your fitness base.")
                    ]),
                    .heading("Reading TSB"),
                    .bullets([
                        "Positive TSB = recent load is below your chronic base — the bookkeeping equivalent of fresh",
                        "TSB near zero = Balanced — training matches recovery",
                        "Negative TSB = Training load exceeds your recovery — building fitness but accumulating fatigue",
                        "Very negative TSB = Heavy accumulated fatigue — consider a recovery week"
                    ]),
                    .note("""
                        How much to trust TSB. It comes from Banister's impulse-response model, which has been fitted to real athletes across running, swimming, cycling and triathlon for fifty years — so it is a genuine model, not an invention. \
                        But the reviews of it (Hellard and colleagues) find the fitted parameters are often unstable and the fit frequently not accurate enough to PROJECT a future performance, and Banister himself suggested re-fitting every \
                        60–90 days against regular maximal tests — which nobody does outside a lab. Read TSB as an accounting summary of what you have done, not a forecast of what you will do.
                        """),
                    .heading("Monotony & Strain"),
                    .text("Foster's Monotony and Strain complement ACWR by looking at your training pattern rather than just the load spike."),
                    .keyValue([
                        (label: "Monotony", value: "How repetitive your training is over 7 days. Above 2.0 in a week with real training, Load & Trajectory and the Training Load screen warn that your training has been unusually similar day to day, and the Training Load screen shows the value."),
                        (label: "Strain", value: "Your weekly training load multiplied by monotony. The app doesn't show it as a number; high strain with high monotony is the classic accumulated-fatigue pattern the monotony warning points to.")
                    ]),
                    .tip("The fix for high monotony is simple: vary your training. Hard days, easy days, rest days. A 3:1 structure (three progressive days, one recovery) keeps monotony low naturally."),
                    .note("Training context (ATL, CTL, TSB, yesterday's load) is permanently baked into every session at capture time. This ensures historical accuracy even if your workout data changes later.")
                ]
            ),
            HelpArticle(
                id: "acwr-zones",
                title: "ACWR Training Zones",
                icon: "gauge.with.dots.needle.bottom.50percent",
                summary: "The acute:chronic workload ratio and what it tells you",
                sections: [
                    .text("""
                        The Acute:Chronic Workload Ratio (ACWR) compares your recent training (7 days) to your longer-term fitness (42 days). The original framing (Gabbett 2016) tied this ratio to outcomes in elite team-sport athletes; subsequent research \
                        (Impellizzeri et al. 2020/2021) demonstrated that the chronic denominator carries little real signal — replacing it with random numbers produced nearly identical statistical relationships. Emuqu shows ACWR as a descriptive \
                        load-range indicator, and does not present it as a predictor of any outcome.
                        """),
                    .note("""
                        Where ACWR does and doesn't act: it does NOT feed your Recovery Score — that score is physiology only — and it does NOT move Training Readiness, which starts from your morning recovery score. \
                        Studies that guide training by morning HRV make the day's call from HRV against your own range, not from recent load, so the ratio is shown as context beside the number. Training advice is the exception: once your chronic load is established, a ratio above 1.5 \
                        — or TSB at −15 or lower at any load — makes the app suggest an easier session however good the morning, and between 1.3 and 1.5 it stops at normal training rather than telling you to go hard.
                        """),
                    .heading("The Ranges"),
                    .keyValue([
                        (label: "< 0.8 — Below your usual", value: "Recent training is lower than your fitness base. Could be a taper, a rest week, illness, or natural variation."),
                        (label: "0.8–1.0 — Maintenance", value: "Recent training roughly matches your longer-term base — enough to hold your fitness."),
                        (label: "1.0–1.3 — In range", value: "Recent training is a little above your longer-term base. Sustainable territory for building fitness."),
                        (label: "1.3–1.5 — Above your usual", value: "Recent training is heavier than your longer-term base. Could be a planned overreach block or an unstructured ramp — context matters."),
                        (label: "> 1.5 — Sharp increase", value: "Recent training has jumped well beyond your usual range. The size of the change is what's worth noticing — an easier session helps your body absorb the work.")
                    ]),
                    .note("ACWR is a descriptive number, not a precise predictor of anything. A 1.4 during a planned overreach in a periodized program is different from a 1.4 after a month off. Read it as one of several signals — alongside HRV, sleep, monotony, and how you actually feel."),
                    .warning("A sudden jump (e.g. 0.8 → 1.6 in a week) is more notable than a gradual climb. Not because the number is dangerous in itself, but because the body adapts to gradual change better than to abrupt change."),
                    .tip("A well-built chronic training load (high CTL) gives you more capacity to handle heavier weeks. Build CTL gradually and vary your training intensity day-to-day to keep Monotony low.")
                ]
            )
        ]
    )
}

// The Sleep Analysis help category.

import SwiftUI

extension HelpScienceCatalog {
    @MainActor static let sleepAnalysis = HelpCategory(
        id: "sleep",
        title: "Sleep Analysis",
        icon: "moon.stars.fill",
        color: AppTheme.primaryLight,
        articles: [
            HelpArticle(
                id: "sleep-score",
                title: "Your Sleep Score",
                icon: "bed.double.fill",
                summary: "How the 0-100 sleep quality score works",
                sections: [
                    .text("The sleep score summarises your night as a single number. The inputs below are the ones sleep research consistently associates with restorative sleep; how they are weighted against each other is this app's own judgement call."),
                    .note("""
                        Read the score as a summary, not a measurement. The individual inputs — how long you slept, how much of your time in bed was asleep, how broken up it was — are measured. The weights that combine them into one number out of 100, \
                        and the bands below that turn that number into a word, are calibrated product choices. No study shows that this particular formula predicts recovery, performance or health. Your own trend in it is more useful than any \
                        single night's value.
                        """),
                    .heading("Score Components"),
                    .text("When your watch provides sleep stage data, the app uses an enhanced six-factor formula:"),
                    .keyValue([
                        (label: "Duration (25%)", value: "Hours slept vs your typical sleep target. Sleeping 10% more than target is max benefit."),
                        (label: "Efficiency (20%)", value: "Percentage of time in bed that you were actually asleep, scored against age-adjusted norms if your birthday is set."),
                        (label: "Deep & REM (20%)", value: "Deep and REM adequacy vs age-adjusted targets. Deep sleep is critical for physical recovery; REM for cognitive recovery and memory."),
                        (label: "Continuity (15%)", value: "How disrupted your sleep was — fewer wake-ups and less time awake means better recovery."),
                        (label: "Cycles (10%)", value: "Complete NREM-to-REM cycles achieved vs expected for your sleep duration."),
                        (label: "Architecture (10%)", value: "Whether your deep sleep was front-loaded and REM was back-loaded — the healthy pattern.")
                    ]),
                    .note("If stage data is unavailable (e.g., no Apple Watch), the same six factors are used; the Deep & REM factor is then scored at half marks."),
                    .note("A short night is capped. Below 85% of your sleep target (naps count toward it), the score can go no higher than 90, and that ceiling falls with the shortfall, down to 60 for a night with almost no sleep. Strong efficiency and stages can't hide a short night."),
                    .heading("Score Ranges"),
                    .keyValue([
                        (label: "90-100 · Excellent", value: "Excellent sleep quality"),
                        (label: "75-89 · Good", value: "Good — meeting most targets"),
                        (label: "60-74 · Fair", value: "Fair — room for improvement"),
                        (label: "45-59 · Pay attention", value: "Short of several targets"),
                        (label: "30-44 · Low", value: "Well short of your targets — likely affecting recovery"),
                        (label: "0-29 · Very low", value: "Poor — likely affecting recovery")
                    ]),
                    .note("Deep and REM are each half of the Deep & REM factor. A stage your tracker recorded is scored as recorded, so a night with no deep sleep counts as none. A stage it didn't record at all is scored at half marks (neutral) rather than penalizing you for missing data.")
                ]
            ),
            HelpArticle(
                id: "sleep-latency",
                title: "Sleep Latency",
                icon: "clock.badge.exclamationmark",
                summary: "Why falling asleep instantly isn't a good sign",
                sections: [
                    .text("Sleep onset latency (SOL) — the time from getting into bed to falling asleep — is tracked and displayed, but intentionally excluded from the recovery score."),
                    .heading("What the Ranges Mean"),
                    .keyValue([
                        (label: "<5 minutes", value: "Very fast. Consistent with high sleep pressure — worth noticing if it's your pattern"),
                        (label: "5-10 minutes", value: "Fast — you may be carrying sleep debt"),
                        (label: "10-20 minutes", value: "The range usually described as typical for a well-rested adult"),
                        (label: "20-30 minutes", value: "Slightly slow — consider sleep hygiene adjustments"),
                        (label: ">30 minutes", value: "Difficulty falling asleep — may relate to anxiety, caffeine, or circadian timing")
                    ]),
                    .warning("Falling asleep in under 5 minutes is not a superpower — it usually means high sleep pressure, which is what builds when you're short on rest. If it's your regular pattern, more sleep is the thing to try."),
                    .note("""
                        Where the 5-minute figure comes from: the Multiple Sleep Latency Test, a clinical protocol of four or five scheduled daytime naps recorded under polysomnography, where an average onset under 5 minutes is scored as severe \
                        sleepiness. That is a different measurement from an estimated bedtime latency at home — different time of day, different setup, and a single night rather than an averaged series. The direction transfers; the clinical \
                        classification does not.
                        """),
                    .heading("Why It's Not in the Score"),
                    .text("SOL measures the process of falling asleep, not the outcome of sleep. Your recovery depends on how long you slept, how efficiently, and the quality of your sleep stages — not how quickly you got there. SOL is informational context, not a recovery metric.")
                ]
            ),
            HelpArticle(
                id: "sleep-stages",
                title: "Understanding Sleep Stages",
                icon: "brain.head.profile",
                summary: "Deep, REM, light, and awake — what each stage does for recovery",
                sections: [
                    .heading("Where Stages Come From"),
                    .text("""
                        Sleep stages can come from two sources. If you have an Apple Watch, stages are read from Apple Health. If you don't have a Watch, the app classifies stages directly from your chest strap's RR interval data using HRV patterns — no \
                        Watch required. With a Watch, you can optionally enable \"HRV-Enhanced Watch Stages\" in Settings to refine Watch stages using chest strap HRV evidence.
                        """),
                    .note("""
                        About the HRV-based stages: heart rate variability really does differ between sleep stages, and the features this app uses are the ones published cardiac sleep-staging research uses. Those published classifiers HAVE been \
                        scored against overnight lab polysomnography, and it is worth knowing what they achieve. Reviews of wearable four-class staging (wake / light / deep / REM) put average agreement around 65%, with the better systems \
                        reaching the low-to-high 70s and commercial wrist devices often lower. Even a good one disagrees with the lab on roughly one epoch in three.
                        """),
                    .note("""
                        Emuqu's own agreement with polysomnography is UNKNOWN. Not "probably lower", not "around the published range" — unmeasured. Its thresholds are hand-tuned rather than learned from labelled nights, and it has never been \
                        scored against a lab recording, so no figure above is an estimate of its accuracy. The published numbers are context for the method, not a proxy for this implementation.
                        """),
                    .note("""
                        One structural difference worth knowing while that stays unmeasured: most published systems combine a cardiac signal WITH movement from an accelerometer, and reviews find the movement channel is a large part of what \
                        lifts multi-stage performance. Emuqu classifies from chest-strap RR intervals alone. Use the stage totals rather than any single stretch, and be most sceptical of REM — the hardest stage to separate from light sleep \
                        using the heart alone.
                        """),
                    .heading("Deep Sleep"),
                    .text("""
                        Physical recovery happens here. Growth hormone release peaks during deep sleep. Your body repairs tissue, builds muscle, and strengthens the immune system. The sleep score's target is about 20% of \
                        total sleep, or the range for your age once your birthday is set (for example 15-22% in your 20s and 10-18% in your 40s).
                        """),
                    .heading("REM Sleep"),
                    .text("""
                        Cognitive recovery and emotional processing. Your brain consolidates memories, processes emotions, and restores mental function. The sleep score's target is about 25% of total sleep, or the range for \
                        your age once your birthday is set (for example 20-25% in your 20s and 18-23% in your 40s).
                        """),
                    .heading("Light (Core) Sleep"),
                    .text("The majority of your night. Serves as the foundation connecting deep and REM cycles. Important for overall recovery but less impactful per minute than deep or REM."),
                    .heading("Awake Time"),
                    .text("Brief awakenings are normal — healthy adults wake briefly several times a night, more often with age, and remember few of them. Excessive wake time (>20 minutes total) reduces sleep efficiency."),
                    .tip("You can't directly control your sleep stage ratios, but you can influence them: consistent bedtimes, cool sleeping environment, avoiding alcohol (suppresses REM), and regular exercise (increases deep sleep).")
                ]
            ),
            HelpArticle(
                id: "extended-sleep",
                title: "Watch-Based Sleep Extension",
                icon: "applewatch",
                summary: "How the app detects additional sleep after you remove your strap",
                sections: [
                    .text("If you go back to sleep after removing your chest strap, the app automatically adds the extra sleep your Apple Watch recorded in Apple Health. No action is needed — just open the app when you're done sleeping."),
                    .heading("How It Works"),
                    .steps([
                        "You finish your morning reading and remove your chest strap",
                        "You go back to sleep while still wearing your Apple Watch",
                        "When you open the app later, the dashboard checks for additional sleep",
                        "If detected, the extra sleep is merged into your total automatically"
                    ]),
                    .heading("How Detection Works"),
                    .text("""
                        If your Apple Watch's Sleep Focus is on, the Watch records sleep samples to Apple Health. When the app re-opens, it pulls any sleep that landed after your strap session ended, up to four hours after your usual wake time, \
                        and merges it into your total. This is the only detection method — only sleep the Watch positively recorded counts.
                        """),
                    .heading("What You'll See"),
                    .bullets([
                        "Your total sleep time increases to include the extended period",
                        "Sleep stages reflect what the Watch recorded (deep, REM, core, awake)",
                        "Your sleep score updates to reflect the longer sleep duration"
                    ]),
                    .tip("Enable Sleep Focus on your Apple Watch for this feature to work. Without Sleep Focus on, the Watch doesn't write the sleep samples the app needs to detect the extension.")
                ]
            )
        ]
    )
}

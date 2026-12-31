# Emuqu: Overnight Recovery Measurement from Raw Beat Intervals

**How a night of heartbeats becomes one morning number**

Technical White Paper, short edition • v2.1 • 31 December 2026

Chris Sharp

This edition says what the method does, why, and how it was tested. The rules, constants and pseudocode are not included. Emuqu is a consumer wellness app, not a medical device.

---

## What we found

- **Bad beats ruin HRV, and most of the damage can be undone.** They raised five-minute RMSSD by a median of 32 ms. With Emuqu's handling, the median error was 4.7 ms.
- **The basic math is checked on every build** against 6,000 real heartbeat intervals.
- **Independent research supports measuring at night.** In 24 runners, night HRV moved about half as much from day to day as a morning reading, and it dropped after an all-out run when the morning reading did not change [4].

## The problem

Heart rate variability (HRV) is easy to calculate and hard to measure well. The usual statistic, RMSSD, compares each heartbeat interval with the next one. The math has been standard since 1996 [1].

A morning reading works because you do the same thing every day: same time, same position, same length. A night has no such rule. It holds deep sleep, REM, waking, rolling over, a strap that slips and a Bluetooth link that drops. "Last night's HRV" is not one number. It depends on which minutes you look at.

So the real question is not how to calculate HRV. It is which few minutes of an eight-hour night to trust, and how to choose them the same way every time.

These are the things that go wrong:

- **Averaging the whole night** mixes sleep stages, so the number follows how you slept as much as how you recovered.
- **A fixed clock window** lands on a different part of sleep every night.
- **One bad beat** can add tens of milliseconds.
- **Bluetooth gaps** put the beats and the clock out of step.
- **Short, lucky readings** pull your baseline up, and then every normal night looks bad.
- **Late sleep data** can change a score you already read.

## Why a night and not a minute

A one-minute reading in the morning is easier. No strap in bed, and it is done before coffee. So a night has to earn it.

The best comparison we found measured the same 24 recreational runners both ways, every day, for five weeks [4]. The night was recorded at the wrist. The morning was two minutes lying down with a chest strap, then two minutes standing.

| | Night | Morning, lying down |
|---|---|---|
| Day-to-day swing in HRV during normal training | 4.2% | 8.2% |
| After an all-out 3,000-meter run | HRV dropped | No significant change |
| Did the change in HRV over two hard weeks go with the change in 3,000-meter time? | Yes, for the first four hours of sleep | No |

The swing is measured on the log scale the researchers used. Standing readings swung more, at 16.1%.

A steadier number makes a real change easier to see. That is the case for the night.

It is not a one-sided case:

- The night came about 6 hours after the run and the morning about 14, so some of the recovery had already happened by morning.
- The last part of the night did not show the run either. Which part of the night you measure matters.
- In 11 young athletes, weekly averages from night and morning agreed closely [5]. For a slow trend, either one works.
- Neither study used Emuqu or its way of choosing a stretch of sleep.

If a strap in bed costs you sleep, take the morning reading. Emuqu does those too.

## What Emuqu does

**1. It builds one clean night from two sources.** The strap's own memory is preferred when it has a recording. Beats that came over Bluetooth fill only the parts the strap missed. No beat is counted twice.

**2. It looks inside your sleep, not inside the recording.** The search is tied to when you were asleep. Lying in bed for an hour first does not move it.

**3. It removes bad beats without inventing new ones.** A removed beat leaves a break. The app never compares two beats across it, because that would create a jump that never happened.

**4. It picks a calm, steady stretch.** Many stretches of the night are measured. Those with too many bad beats, sudden spikes or an unsettled rhythm are set aside. The rest are ranked by the same rule that produces the score, so the choice and the score cannot disagree.

**5. It compares you with you.** Each night is scored against your own earlier nights and never against itself. What gets into your baseline does not depend on whether a reading was good or bad.

**6. It freezes the score.** The number you see at 7 AM is the number you see at 7 PM. It is stored with what went into it and the version of the scoring that made it. It changes only when the night's own data changes.

**7. It can estimate sleep from beats alone.** When there is no Apple Watch, the app estimates sleep stages from the beat intervals. With a Watch, the beats can refine the Watch's stages, and only on strong evidence. These are estimates.

## How it was tested

**The arithmetic.** Every build checks RMSSD, SDNN and pNN50 on 6,000 intervals from 20 PhysioNet recordings [2] against a separate implementation of the standard definitions.

**Bad beats.** On 44 recordings from the MIT-BIH Arrhythmia Database [3], uncorrected bad beats raised five-minute RMSSD by a median of 32 ms. With Emuqu's handling, the median error was 4.7 ms over all 255 segments, and 3.2 ms outside atrial fibrillation and flutter.

**A second implementation.** The analysis was rewritten in Python and run against the app's own test cases. All 119 cases that were carried over matched. The rewrite is partial, and this project ran it.

## What is not claimed

- No wearable's combined recovery score, this one included, has been shown to predict outcomes.
- The way HRV, sleep and vitals are combined is a judgment, not a measurement. The app labels it that way.
- A few minutes stand for a whole night. That trades coverage for a number you can compare from one night to the next.
- Because the best-scoring eligible stretch is used, the number sits at the favorable end of the night.
- The strap's own beat detection was not tested here.

## Dates

The full edition was first published on 8 October 2026. It gives a dated record for each method and is kept by the author.

## References

1. Task Force of the European Society of Cardiology and the North American Society of Pacing and Electrophysiology. Heart rate variability: standards of measurement, physiological interpretation and clinical use. Circulation. 1996;93(5):1043–1065.
2. Goldberger AL, Amaral LAN, Glass L, et al. PhysioBank, PhysioToolkit, and PhysioNet. Circulation. 2000;101(23):e215–e220. Normal Sinus Rhythm RR Interval Database (nsr2db).
3. Moody GB, Mark RG. The impact of the MIT-BIH Arrhythmia Database. IEEE Eng Med Biol Mag. 2001;20(3):45–50.
4. Nuuttila OP, Kyröläinen H, Kokkonen VP, Uusitalo A. Morning versus nocturnal heart rate and heart rate variability responses to intensified training in recreational runners. Sports Med Open. 2024;10(1):120. doi:10.1186/s40798-024-00779-5.
5. Mishica C, Kyröläinen H, Hynynen E, Nummela A, Holmberg HC, Linnamo V. Evaluation of nocturnal vs. morning measures of heart rate indices in young athletes. PLoS One. 2022;17(1):e0262333. doi:10.1371/journal.pone.0262333.

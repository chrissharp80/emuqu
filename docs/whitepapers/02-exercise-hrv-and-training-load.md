# Emuqu: Live DFA α1 and Training Load That Survives a Dropout

**What to show during a workout when the signal is not perfect**

Technical White Paper, short edition • v2.1 • 31 December 2026

Chris Sharp

This edition says what the methods do, why, and how they were tested. The rules, constants and pseudocode are not included. Emuqu is a consumer wellness app, not a medical device.

---

## What we found

- **One bad beat in a hundred is enough to wreck live DFA α1.** With 1% extra beats it was typically off by 0.549. With Emuqu's filter, it was off by 0.021.
- **It still holds at three in a hundred.** The typical error was 0.061 with the filter and 0.771 without it.
- **When the signal is too poor, no number is shown.** At 3% extra beats, the app would have withheld 44% of the windows.

These tests used recordings of rest and daily life, not hard exercise.

## The problem

DFA α1 is a number taken from your heartbeat intervals. It falls as you work harder, and it crosses about 0.75 near the point where easy effort turns moderate [1]. That makes it useful during a workout, with no lab and no blood test.

It is also easy to get wrong.

- **It needs enough beats.** Work it out too early and you get a number that means nothing.
- **Bad beats wreck it.** In the test below, 1% of extra or missed beats was enough to throw it far off.
- **Bluetooth drops.** If the app does not notice the gap, "the last two minutes" is not the last two minutes.
- **Old numbers linger.** A screen that keeps the last value after the strap goes quiet is showing you something that is no longer true.

Training load has its own version of this. If your strap dies ten minutes into a hard run, the run is recorded as almost nothing. That false number then sits in your training averages for weeks.

## What Emuqu does

**1. It shows nothing rather than something wrong.** Live α1 appears only when there are enough clean beats over enough real time. When the signal goes, the number goes.

**2. It repairs a few bad beats and refuses many.** Isolated bad beats are corrected in place. When too much of the window had to be corrected, there is no value.

**3. It tells a glitch from an effort.** One bad beat can pull α1 down for as long as it stays in the window. After the workout, dips that look like that are left out of the summary. A threshold crossing counts only when it lasts.

**4. It uses the best source of training load each workout has.** Power comes first when there is a meter. Heart rate comes next. When the heart rate clearly failed, the app does not pretend otherwise.

**5. It can rebuild a workout the strap missed.** If you have done the same route before, your own earlier efforts on it give a fair estimate. The estimate says how sure it is.

**6. Readiness starts from your morning.** Your measured recovery is the starting point. Only the training you have done since then pulls it down. The ratio of recent to long-term load is shown beside it as context and does not move the number.

**7. Phone and Watch do not count the same beat twice.** When both can hear the strap, one is used and the other stands by.

## How it was tested

Known errors were added to 1,080 clean two-minute windows from 54 PhysioNet recordings [2], so the right answer was known. This is how far off α1 was, high or low, on average:

| Bad beats added | With no correction | With Emuqu's filter |
|---|---:|---:|
| Extra beats, 1% | 0.549 | 0.021 |
| Extra beats, 3% | 0.771 | 0.061 |
| Missed beats, 1% | 0.505 | 0.054 |
| Missed beats, 3% | 0.598 | 0.097 |

At 3% extra beats the app would have withheld 44% of the windows. The ones it showed read low by 0.051 on average.

The filter and the α1 calculation were also rewritten in Python and matched the app's own test cases that were carried over. This project ran that check.

## What is not claimed

- These tests used recordings of rest and daily life, not hard exercise. Accuracy during exercise is not claimed.
- An α1 crossing is not a lab threshold. For one person it can be well off.
- Training load is bookkeeping. It does not predict performance or injury.
- A route estimate does not know about heat, pace or a change in fitness since last time.
- The readiness rules were set by hand. They were not fitted to outcomes.

## Dates

The full edition was first published on 8 October 2026. It gives a dated record for each method and is kept by the author.

## References

1. Rogers B, Giles D, Draper N, Hoos O, Gronwald T. A new detection method defining the aerobic threshold for endurance exercise and training prescription based on fractal correlation properties of heart rate variability. Front Physiol. 2021;11:596567.
2. Goldberger AL, Amaral LAN, Glass L, et al. PhysioBank, PhysioToolkit, and PhysioNet. Circulation. 2000;101(23):e215–e220. Normal Sinus Rhythm RR Interval Database (nsr2db).

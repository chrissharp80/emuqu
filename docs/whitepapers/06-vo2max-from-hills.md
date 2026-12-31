# Emuqu: VO2max from Hills

**An estimate for people whose everyday walk goes up**

Technical White Paper, short edition • v2.1 • 31 December 2026

Chris Sharp

This edition says what the method does, why, and how it was tested. The equations' personal terms, the solver, the filters and the constants are not included. Emuqu is a consumer wellness app, not a medical device. **The estimate has not been compared with a laboratory test.**

---

## What we found

- **Hills no longer read as poor fitness.** In simulation, people who walked hills and people who walked flat ground came out within 0.13 mL/kg/min of each other on average.
- **No false progress.** Of 40 simulated people whose fitness did not change, none was shown a change.
- **The typical error was 4.17 mL/kg/min** when the simulated world matched the model, and 4.35 to 5.54 when it did not.

These are simulated people. There is no lab comparison yet.

## The problem

VO2max is how much oxygen your body can use when you work as hard as you can. A lab measures it with a mask. A phone or watch has to estimate it by comparing how hard you are moving with how hard your heart is working.

Hills break that. Walking at 1.2 meters a second costs about 11 mL/kg/min on the flat and about 22 on a 10 percent climb. Your heart rate goes up because the hill is steep, not because you are unfit. A method that looks only at speed reads the hill as poor fitness.

One answer is to throw the hills out. Apple's published method uses only ground of less than 5 percent grade [4]. If you live on a hill, that throws away the part of your walk that says the most about you.

## What Emuqu does

**1. It works out what each step cost.** Speed and grade go through published equations for walking and running [1][2][3]. Cycling uses measured power. Over time the app also learns how economical you are, because two people the same size do not spend the same.

**2. It knows when it does not know the grade.** Altitude from a phone drifts. Every grade comes with a measure of how sure it is. A climb that stays uncertain is not used. Counting it for less would not fix the error, so it is left out.

**3. It allows for a heart that lags.** Your heart rate now is about the last minute, not this second. The model accounts for that, and for heat and for drift late in a workout.

**4. It never picks data by looking at the heart rate.** The parts of a workout it uses are chosen by how hard they should have been. Choosing by heart rate would let the answer pick its own evidence.

**5. It remembers.** One estimate is carried from workout to workout, and each one moves it a little. A lab or ramp test can be entered and counts for more.

**6. It shows a range, and the range is honest.** It gets wider when recent workouts do not fit. Without a lab test it never gets very narrow.

**7. It is slow to call a trend.** A weight change or a quiet month is not reported as fitness.

## How it was tested

There is no lab data, so the method was tested on simulated people whose true VO2max was known. Most tests used 40 people with 50 workouts each. Some of the simulated worlds were built to disagree with the model on purpose.

| Question | Result, mL/kg/min |
|---|---|
| Typical error when the world matches the model | 4.17 |
| Typical error when it does not | 4.35 to 5.54 |
| Difference between hilly and flat walkers, on average | within 0.13 in every world |
| Error in a change over 90 days | 2.1 to 2.8 |
| People with no real change who were shown one | 0 of 40 |

The third row is the point. Hills no longer read as poor fitness.

## What is not claimed

- **This is simulation.** It shows the method finds a known answer under stated assumptions. It does not show agreement with a lab.
- Fitness and economy cannot be told apart by heart rate. If training makes you a more efficient walker, it reads as fitter.
- It is cautious. A true 20 percent rise over 90 days showed as about 9 percent at day 90 and 13 percent at day 180.
- If your maximum heart rate is entered wrong, the estimate follows it.
- Many easy, flat walks add nothing.
- The equations come mostly from healthy adults. Children, pregnancy and wheelchair users are not covered.

## Dates

The full edition was first published on 28 December 2026. It gives a dated record for each method and is kept by the author.

## References

1. Looney DP, Santee WR, Hansen EO, et al. Estimating energy expenditure during level, uphill, and downhill walking. Med Sci Sports Exerc. 2019;51(9):1954–1960.
2. Weyand PG, Ludlow LW, Nollkamper JJ, Buller MJ. Real-world walking economy: can laboratory equations predict field energy expenditure? J Appl Physiol. 2021;131(4):1272–1285.
3. Looney DP, Hoogkamer W, Kram R, Arellano CJ, Spiering BA. Estimating metabolic energy expenditure during level running in healthy, military-age women and men. J Strength Cond Res. 2023;37(12):2496–2503.
4. Apple Inc. Using Apple Watch to Estimate Cardio Fitness with VO2 max. May 2021.

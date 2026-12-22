# Training Load — end-to-end calculation

Canonical reference for how Emuqu turns workouts into ATL / CTL / TSB
and the Load & Trajectory verdicts. Every step cites the source so the math is
verifiable. Citations name the file and symbol; line numbers drift.

> **Training load does NOT feed the Recovery Score.** The
> recovery score is HRV + Sleep + Vitals only (`Constants.swift`,
> `ScoringWeights`). Training load lives on the parallel **Load & Trajectory**
> surface and is read by the AI coach. See "Where it does and doesn't go".

---

## The chain at a glance

```
workout ─▶ per-workout load (effectiveLoad), always on the TSS scale
              powerTSS ▸ [route estimate, strap dropout] ▸ hrTSS ▸ METs ▸ luciaTRIMP ▸ extrapolatedTRIMP
              └ else HR-only Banister TRIMP
              every TRIMP-scale figure ─▶ HRSS: TRIMP ÷ TRIMP(1 h at LTHR) × 100
        ─▶ daily bucket  (sum effectiveLoad per local calendar day, rest days = 0)
        ─▶ Banister EWMA, seeded from 0
              live value:  180-day window
              daily series: 580-day replay, last 400 days kept
              ATL = 7-day  EWMA of daily load   (τ = 7 d)   "fatigue"
              CTL = 42-day EWMA of daily load   (τ = 42 d)  "fitness"
              TSB = CTL − ATL                                "form"
        ─▶ today: the live `TrainingMetricsCache.current` value
        ─▶ interpretation: FormDescriptor, RampBand, TrajectoryVerdict
```

---

## Layer 0 — Per-workout load (the stress score of a single session)

`WorkoutSummary.effectiveLoad(anchors:)` — `HealthDataTypes.swift`

```swift
func effectiveLoad(anchors: TrainingLoadSeries.HeartRateAnchors) -> Double {
    cappedLoad(tssScaleLoad(anchors: anchors))   // clamps at TrainingConstants.TRIMP.maxSingleWorkoutLoad (1000)
}
// tssScaleLoad: the stored load (power TSS, hrTSS, METs as they are; a stored
// TRIMP or route estimate through anchors.tss), else
// anchors.tss(fromTRIMP: calculateTrimp(...)) for the HR-only fallback.
```

The 1000 cap is an engineering backstop against corrupt recordings, not a
physiological limit; a 15–24 h ultra lands around 600–700.

### 0a. `precomputedLoad` — the preferred-source ladder

For sessions Emuqu recorded itself (read from `SessionArchive` via
`WorkoutSummary.fromAppArchive`, `HealthDataTypes.swift`), the load comes
from `TrainingLoadPrecedence.stored` (`TrainingLoadPrecedence.swift`), an
accuracy-ordered ladder in the same order as
`WorkoutMetadata.preferredTrainingLoad` (`WorkoutMetadata+TrainingLoad.swift`), which the
per-workout rows show. `stored` reads only stored fields and FTP values
handed to it, so it runs off the main actor. First non-nil positive value
wins:

| Priority | Source (`TrainingLoadSource`) | Formula | Notes |
|---|---|---|---|
| 1 | `power` | `TSS = IF² × durationHours × 100`, `IF = NP/FTP` | Coggan. `durationHours` is **moving** time (paused stretches excluded, as NP is): `storedPowerTSS` re-derives the finalize value from the frozen IF and the samples' moving time. A session stored with NP but no power TSS (it finalized before any FTP was known) gets one at read time from its NP and today's FTP for the sport (`TrainingLoadPrecedence.readTimePowerTSS`; the user's FTP, else the running auto-estimate), so historical sessions count as power TSS in ATL/CTL once an FTP is set or auto-estimated. |
| 2 | `routeHistory` | Route-history extrapolation | `extrapolatedTRIMP`, only when `routeEstimateReplacesHRLoad`: the estimate rests on prior runs of the saved route and the recorded TRIMP is under half of it — a strap dropout, so every HR-derived figure below is a fraction of the real effort. |
| 3 | `hr` | HR-based TSS (HRSS: session TRIMP / TRIMP of one hour at LTHR × 100) | `hrTSS`. Needs HR plus HRmax and HRrest; LTHR is optional and falls back to 0.88 × HRmax (`WorkoutAnalyzer.computeHrTSS`). |
| 4 | `mets` | `metHours / 12 × 100`, `metHours = Σ METs·dt` | `metLoad`, stored when the rows are saved, else `computedMETLoad` (`WorkoutMetadata+TrainingLoad.swift`). Per-sample pace+grade integration, or a single distance/duration/sport bucket when samples are sparse. 12 METs = threshold anchor. Stored so the load reads the same where a pedometer row's METs are left out (another device, DeepSeek/Gemini); workouts saved before it was stored get it once from their rows on the device that holds them (`WorkoutMETLoadBackfill`). |
| 5 | `banister` | HR-only Banister TRIMP | `luciaTRIMP`, used when no hrTSS was stored (HRmax or HRrest unknown at finalize, or a legacy session). The analyzer falls back to Edwards 5-zone TRIMP when resting and max HR aren't both known (`WorkoutAnalyzer.swift`). |
| 6 | `routeHistory` | Route-history extrapolation | `extrapolatedTRIMP`, when nothing above exists |

powerTSS, hrTSS and the MET load are calibrated so **100 = one hour at
threshold**. Banister TRIMP is not: on its HRR-weighted scale an hour at
threshold comes to about 150 to 160, so an Apple Health workout scored by TRIMP, or a
strap session resolved at the `banister` or `routeHistory` tier, would count
about 1.5 times as much per hour as the same effort scored by hrTSS, and ATL,
ACWR, form and readiness would jump whenever a user's workouts changed source.

So every TRIMP-scale figure is put on the TSS scale before it is summed, shown
or compared, through the same rule the strap's own hrTSS uses (HRSS, Fellrnr /
intervals.icu; TrainingPeaks' hrTSS has the same anchor):

```
TSS-scale load = TRIMP ÷ TRIMP(60 min at LTHR) × 100
```

with the resolved anchors (`TrainingLoadSeries.HeartRateAnchors.tss`, calling
`WorkoutAnalyzer.hrTSS(fromTRIMP:)`): the same resting HR and max HR the TRIMP
was scored against, the user's LTHR (`effectiveLTHR`, else 0.88 × max HR) and
Banister's coefficients for the biological-sex setting. The strap's stored
hrTSS is exactly this rule applied at finalize, so a workout scores the same
whether its load came from the strap or from Health. `.banister` and
`.routeHistory` (`TrainingLoadSource.isTRIMPScale`) are converted wherever
they are read: in `effectiveLoad` for ATL/CTL, and in
`WorkoutMetadata.preferredTrainingLoad` (`TrainingLoadPrecedence.onTSSScale`)
for every row, calendar total, AI fact and share line. Every tier is then
labelled "LOAD".

A night's training snapshot recorded on the TRIMP scale (one saved before
snapshots carried `loadScale`) stores no anchors of its own, so its ATL, CTL,
TSB and yesterday's load are converted at the anchors in force when they are
read (`TrainingContext+LoadScale.swift`). Those figures move if the user
changes max HR, resting HR or LTHR; a snapshot stamped `.tss` does not. Its
frozen recovery score is unaffected either way.

What stays approximate: a Health workout's TRIMP comes from its average HR,
which reads lower than the strap's beat-by-beat integration of the same
session (the exponential is convex), and a legacy `luciaTRIMP` stored as
Edwards' zone TRIMP (finalized without a resting HR) is converted as if it
were Banister's. The accuracy order is power-derived, then HR-derived, then
time/MET estimates, the order the ladder tries them in. Power TSS and hrTSS
are also anchored to different thresholds (FTP, LTHR), so the conversion puts
them on one scale but does not make an HR estimate as accurate as a power one.

**Thresholds on the TSS scale.** A threshold set against load is in TSS
units too. Where its source was Banister TRIMP, it is converted at the factor
an hour at threshold gives at the default anchors (resting 60, max 180, LTHR
0.88 × max): 100 TSS ≈ 152 TRIMP.

| Threshold | Value | Source and conversion |
|---|---|---|
| `Readiness.ctlThreshold` | 2.1 TSS/day | the "meaningful fitness base" boundary below which the ACWR advice is not given, 3.2 on the TRIMP scale ÷ 1.52 |
| `Readiness.capacityRatioCTLFloor` | 100/7 ≈ 14.3 TSS/day | the smallest CTL the readiness capacity ratio divides by: one hour at threshold a week. The pull of training since the morning reading is continuous and non-increasing in CTL for a given load; at the floor a same-day workout costs about 0.39 points per TSS |
| `Training.strainThreshold` | 1600 (unchanged) | This app's, in TSS-scale strain. Foster (1998, abstract read) reported that illnesses followed individually identifiable thresholds, mostly of strain, and sets no fixed threshold. Monotony is capped at 10 here, so a week of seven 20-TSS walks reaches strain 1400; 1600 sits above it, so a light, unvaried week does not warn (`FosterMonotonyWarningTests`) |
| `interpretCTL` bands (Deep Dive PDF) | 20 / 40 / 70 / 100 | TrainingPeaks / Coggan PMC ranges for CTL in TSS/day |

Ratios (ACWR bands, capacity-ratio breakpoints, Foster monotony) do not depend
on the scale. TSB, ramp-rate and daily-load bands (TSB ±5/10/25, ramp 8
TSS/day/week, daily load 50/150/300) are TSS conventions and apply to every
workout. The daily-load bands grade the Deep Dive report's
"Yesterday's load" row, which shows the snapshot's prior-day load on the TSS
scale (`TrainingContext.yesterdayLoad`) and is labelled load, not TRIMP. A
figure is labelled TRIMP only where it is a Banister TRIMP as computed
(`luciaTRIMP`: the workout PDF's Banister TRIMP row, the Holistic report's
internal-load row, the CSV column).

HealthKit-sourced workouts
(from other apps) carry no `precomputedLoad` and fall to Layer 0b, whose
TRIMP is then put on the TSS scale as above.

### 0b. HR-only Banister TRIMP (the fallback)

`WorkoutSummary.calculateTrimp(restingHR:maxHR:sex:)` — `HealthDataTypes.swift`

```
HRR   = clamp( (avgHR − restingHR) / (maxHR − restingHR), 0, 1 )
TRIMP = durationMinutes × HRR × coefficient × e^(k × HRR)
        male:   coefficient 0.64, k 1.92
        female: coefficient 0.86, k 1.67     (biologicalSex == .female)
```

- Constants: the `b` exponents `TrainingConstants.TRIMP.maleWeighting = 1.92`,
  `femaleWeighting = 1.67` (`Constants.swift`). The `A` coefficients 0.64 /
  0.86 are also centralized as `TrainingConstants.TRIMP.maleScale = 0.64`,
  `femaleScale = 0.86` (`Constants.swift`), so the summary-level
  `calculateTrimp` and the per-beat `WorkoutAnalyzer.banisterTRIMP` read one
  source.
- **No average HR → returns 0**, not a fabricated value (`calculateTrimp`,
  `HealthDataTypes.swift`). Strava/manual imports with no HR contribute zero rather than
  inflating load.
- `restingHR` = Apple's HealthKit resting HR when available (the latest
  sample from the `WorkoutLoadRestingHR.maxAgeDays` (30) days up to the
  reference date, never one Emuqu wrote to Health itself:
  `hrReadExcludingOwnWrites`), else the user's
  resting-HR setting (`settings.effectiveRestingHR`); `maxHR` =
  `settings.effectiveMaxHR`. Both are resolved once per refresh by
  `trainingHeartRateAnchors` (`TrainingHealthQueries+Load.swift`) and the
  same values go to the live value and the daily series
  (`TrainingLoadSeries.HeartRateAnchors`). A direct
  `calculateTrainingMetrics` call that passes no anchors resolves them the
  same way, as of its own reference date. **maxHR must be the physiological max, not the workout's peak** —
  using the peak inverts the HR-reserve scoring.

---

## Layer 1 — Daily bucket

`TrainingLoadSeries.dailyLoad` (`TrainingLoadSeries.swift`) — the one
builder both paths call: `buildDailyTrimp` (`TrainingHealthQueries+Load.swift`)
for the live value and `TrainingMetricsCache.buildDailySeries`
(`TrainingMetricsCache.swift`) for the series.

1. Pre-seed **every** day in the window with `0` so rest days correctly decay
   the EWMA (a missing key would silently skip the day and hold CTL high).
2. Workout set = app `SessionArchive` workouts **+** the HealthKit workouts
   that don't overlap one (`mergeArchiveAuthoritative`,
   `TrainingHealthQueries+WorkoutMerge.swift`): a HealthKit workout overlapping an
   archive workout by ≥60% of the shorter one is dropped, because the archive
   copy is the same session with strap precision. The rest are deduplicated
   (`deduplicateWorkouts`): every workout starting before another ends is
   compared with it, however far apart they started, and two workouts merge
   when they are the same type starting within 5 min with intersecting spans,
   or overlap by ≥60% of the shorter. Copies that each cover ≥60% of the
   other keep the richer one (precomputed load 8, average HR 4, max HR 2,
   calories 1); a copy nested in a longer one (a recording started an hour
   into an imported GPX hike) gives way to the longer, which covers all of
   the training.
3. HealthKit workouts under 1 minute are dropped as ghosts (`summary(for:)`, `TrainingHealthQueries.swift`).
4. `daily[startOfDay(workout.date)] += workout.effectiveLoad(restingHR, maxHR)`.
   Workouts before the window's first day or after its last are skipped.
5. Each day is clamped at `TrainingConstants.TRIMP.maxDailyLoad` (1200), a
   backstop against a dedup miss or a corrupt load.

---

## Layer 2 — Banister EWMA → ATL / CTL / TSB

`TrainingLoadSeries.Point.stepped` (`TrainingLoadSeries.swift`), applied day
by day by `TrainingLoadSeries.point(through:in:)` for the live value and
`TrainingLoadSeries.replay` for the series:

```
atlDecay = e^(−1/7),  ctlDecay = e^(−1/42)      (exact EWMA smoothing)
for each day in window (chronological):
    atl = dayTrimp·(1 − atlDecay) + atl·atlDecay
    ctl = dayTrimp·(1 − ctlDecay) + ctl·ctlDecay
TSB = CTL − ATL
ACWR = ATL / CTL     (only when CTL > 0; TrainingMetrics.acuteChronicRatio)
```

- **Exact exponential decay** `e^(−1/τ)`, not the `1/τ` linear
  approximation. The today-weight is `1 − e^(−1/7) = 0.1331`, not `1/7 = 0.1429`
  (~7% off on ATL). This is the rigorous EWMA / Banister–Busso impulse-response
  form used by WKO5 / GoldenCheetah / intervals.icu. (TrainingPeaks' own
  simplified published formula uses the `1/τ` linear step; the code follows the
  exact form for cross-tool agreement.)

- **Windows, both seeded from 0.** The live value replays 180 days
  (`ewmaLookbackDays`, `TrainingHealthQueries+Load.swift`): 180 ≈ 4.3× the
  42-day CTL constant, so the zero seed leaves e^(−180/42) ≈ 1.4% of the CTL of
  180 days ago in today's CTL. The daily series replays 580 days
  (`lookbackDays` 400 + `replayWarmUpDays` 180, `TrainingMetricsCache.swift`)
  and keeps the last 400, so even its oldest kept day has 180 days of history
  behind it. For someone whose training has been steady for longer than 180
  days, the live CTL therefore reads up to ~1.4% under the series' CTL for the
  same day. No "seed from average" hack (that biased CTL toward the older,
  lower-volume tail).
- **Morning readings** (`forMorningReading: true`) stop at yesterday — a morning
  score reflects overnight recovery, not today's not-yet-done training.
  Today's load is still reported (`todayTrimp`).
- **Live view** (`forMorningReading: false`) includes today as one more
  EWMA step. The Load & Trajectory chart (`LoadTrajectoryLoader.makeSamples`)
  takes today's point from `TrainingMetricsCache.current`, the value the
  Dashboard shows; earlier days come from the series.
- EWMA window constants also mirrored at `Constants.swift` `TrainingConstants.EWMA`
  (`acuteDays 7`, `chronicDays 42`).

---

## Layer 3 — Interpretation (Load & Trajectory surface)

In `TrajectoryVerdict.swift`, except the peaking heuristic (in
`LoadTrajectoryLoader.swift`) and the monotony warning
(`FosterMonotonyWarning.swift`). None of these feed the recovery score; none
use "danger"/red language.

**FormDescriptor(tsb)** — `TrajectoryVerdict.swift`
`> +10` Fresh · `−5…+10` Held · `−15…−5` Working · `−25…−15` Tired · `< −25` Very tired.

**Ramp rate** — `TrajectoryVerdict.ctlSlopePerWeek` (`TrajectoryVerdict.swift`),
called by `LoadTrajectoryLoader` with the chart's daily CTL:
ordinary-least-squares slope of the **discrete daily CTL** over the trailing
`rampTrendWindowDays` (14), ×7 → **CTL points per week**; 0 under 8 days.

**RampBand(rampRate)** — `TrajectoryVerdict.swift` (sign-aware):
`< −1.5` Easing down · `−1.5…1.5` Holding steady · `1.5…3` Conservative · `3…8` Standard · `> 8` Rapid increase.
(−1.5 deadband kept in lockstep with the verdict's detraining threshold.)

**TrajectoryVerdict.compute** — `TrajectoryVerdict.swift`, in order:
1. Mode toggles win: `comeback` → `overreach` → `peaking`.
2. Need `> 7` days of data + a week-ago CTL, else `buildingBaseline`.
3. `delta = rampRate` (falls back to `currentCTL − ctlOneWeekAgo` only if rampRate == 0).
4. **Deep fatigue overrides direction:** `TSB < −15` → `highStrain` (precedes the building gate).
5. `delta > 1.5` → `rapidIncrease` if rampRate > 8 else `building`.
6. `delta < −1.5` (deadband) → `detraining`, unless `TSB < −5` (grinding through work) → `maintaining`.
7. else `maintaining`.

**Peaking heuristic** (when enabled) — `LoadTrajectoryLoader.peakingHeuristic`:
ATL < CTL by >10% sustained 4+ days.

**Foster monotony/strain** — `RecoveryScoreCalculator.fosterMonotonyStrain`
(`RecoveryScoreCalculator+Training.swift`): monotony = mean/SD of the last 7
calendar days' load (rest days 0, capped at 10), strain = the week's load ×
monotony. The warning ("unusually similar day-to-day") is
`FosterMonotonyWarning.isRaised`, one rule for both Load & Trajectory and the
Training Load screen: monotony > `monotonyThreshold` (2.0) **and** strain >
`strainThreshold` (1600, TSS-scale strain), both this app's values (register
`foster-monotony-warning`: Foster 1998 reported individual thresholds and sets
no fixed one; see the thresholds table above), in `RecoveryScoreConstants.swift` `RecoveryScoreConstants.Training`.

---

## The store / source-of-truth

`TrainingMetricsCache` (`TrainingMetricsCache.swift`, `@MainActor` singleton) is
the one place both the dashboard and the AI read from, so they can't disagree:

- `current: TrainingMetrics` — today's ATL/CTL/TSB snapshot (dashboard hero, AI
  `dashboardLoadSnapshot`).
- `dailySeries: [Date: DaySample]` — the 400-day day-by-day series (Load &
  Trajectory chart, AI history queries).
- `refresh()` fetches 580 days of HealthKit workouts once, resolves the
  heart-rate anchors once, computes `current` from them, then rebuilds the
  series in the background from the same workouts and anchors when anything it
  reflects changed (`HistoricalKey`: archived workouts, HealthKit workouts, the
  day, the load settings, the anchors).
- When a refresh recomputes (`needsRebuild`, `TrainingMetricsCache+Freshness.swift`):
  - no result yet, or `invalidate()` was called: always;
  - the load settings changed (`LoadSettings`: resting-HR setting, max HR,
    biological sex, FTPs), or the calendar day changed: at once;
  - the archived workout set changed: once the 5-minute burst throttle has
    passed;
  - nothing the cache can see changed: once the result is 30 minutes old
    (`unchangedMaxAgeSec`), so a workout logged in another app or a new Apple
    resting HR shows up within half an hour.
  `snapshot()` uses the same rule before scheduling a background refresh.
- A HealthKit workout query that fails or times out publishes nothing: the
  last result and series stay, still due for a rebuild, and the next refresh
  asks again, so a locked store never publishes a load without the Watch and
  Strava workouts. A query HealthKit refuses because workouts were never
  authorized, or were denied (`TrainingHealthQueries.isUnauthorizedAnswer`),
  is an answer, not a failure: it reads as no HealthKit workouts, and the load
  is built from the archive alone.
- `.flowRecoveryArchiveChanged` invalidates only when the archived workout set
  changed (a fingerprint of each workout's id and file hash); HRV writes don't
  touch training load and are ignored.
- The AI reaches these via `TrainingLoadRegistry` and the `training.load.*` tools.

---

## Where it does and doesn't go

- **Recovery Score:** NOT included. The score
  is HRV 0.60 / Sleep 0.25 / Vitals 0.15 (`ScoringWeights.Tier3`). Rationale in
  the `Constants.swift` comment above `enum ScoringWeights`: training load
  already manifests downstream as suppressed HRV / elevated RHR, so scoring it
  separately double-counts the same physiological event (Impellizzeri 2020,
  Altini 2025).
- **Training Readiness:** NOT included as ATL, CTL or ACWR. Readiness starts
  from the morning recovery score and takes off only the workouts since that
  reading, decaying with τ = 24 h and read against CTL
  (`ReadinessScoring.calculateReadiness`; see ARCHITECTURE.md, Training
  Readiness Calculation). The ratio is shown beside it as context, and
  `TrainingAdviceGate` reads it for the advice and the "Ready" word.
- **Load & Trajectory surface:** the primary consumer (chart, verdict, form,
  ramp, monotony warning). The Training Load screen shows the same monotony
  warning.
- **AI coach:** reads ATL/CTL/TSB and history via `TrainingMetricsCache` /
  `TrainingLoadRegistry`.
- **Reports:** the PDF/holistic reports read `cache.current` (same numbers).

# Emuqu — Architecture & Algorithms

Technical deep-dive into algorithms, design decisions, and implementation details. For user-facing features, see `USERS_MANUAL.md`.

> **Looking for the AI assistant ("Flo") architecture?** That moved into its own authoritative spec: [`FLO_ARCHITECTURE.md`](FLO_ARCHITECTURE.md). It describes the AI module's internal architecture and the app-specific extension points it depends on. This file (ARCHITECTURE.md) covers fitness-specific subsystems: HRV analysis, recovery score math, training load, sleep integration, etc.

---

## Table of Contents

1. [Recording Architecture](#recording-architecture)
2. [Analysis Algorithms](#analysis-algorithms)
3. [Window Selection](#window-selection)
4. [Recovery Score Calculation](#recovery-score-calculation)
5. [Sleep Pipeline](#sleep-pipeline)
6. [Baseline & Trends](#baseline--trends)
7. [Storage & Sync](#storage--sync)
8. [Localization & Translation](#localization--translation)
9. [In-App Purchase](#in-app-purchase)
10. [AI Assistant](#ai-assistant)
11. [Dependency Injection](#dependency-injection)
12. [Background Execution](#background-execution)
13. [Known Limitations](#known-limitations)

---

## Recording Architecture

### Hybrid Recording Strategy

Emuqu uses a **session-first flow** — the user picks a session type (Extended or Quick) before connecting. Overnight recording uses a **hybrid approach**:

**H10 (ECG Chest Strap):**
1. **H10 Internal Recording** = PRIMARY (more stable, survives disconnects)
2. **BLE Streaming** = BACKUP (real-time display, wall-clock timestamps)
3. **Composite Merging** = fill gaps in internal recording with streaming data

**Verity Sense (Optical PPG):**
1. **Online PPI Streaming** — the night's only copy. The armband's internal recording is not armed overnight (`OvernightStreamingCoordinator` arms it for the H10 only), so the night is what the phone receives.
2. When reconnecting gives up mid-night, the session pauses to save what was buffered (`handleReconnectExhaustedDuringOvernight`); the rest of the night is not recorded until the user taps Resume.
3. Quality filter: PPI samples with error estimate >20ms are rejected
4. Auto-disconnect after session to prevent battery drain

Fetch, recovery and discard route through the same methods for both devices; only the H10 holds a copy of the night that survives a disconnect.

### Data Source Selection

When stopping an overnight session, preference order (`DataSourceSelector`):
1. **Internal recording** (preferred) — no Bluetooth gaps
2. **Composite** (internal + streaming gap-fill) — if internal has >5% fewer beats than streaming, or the stream runs more than 60 s (`spanSlackMs`) before or after the span the internal recording covers (a strap armed at a resume holds only what came after it)
3. **Streaming only** — if internal fetch failed, or if the composite could not be built
4. **RawRRBackup** — if both failed (a separate recovery path, `SessionRecoveryCoordinator+BackupRecovery`)

A source counts as usable only at `minimumValidBeats = 120` beats or more; below that it is
treated as absent. Each data path can succeed or fail independently — an H10 fetch failure
doesn't cascade to streaming. A night that never armed the strap is not downloaded at all, and
the strap is not reconnected for it, unless the strap reports a recording running
(`nightFetchAllowed`); the gate clears the night's arming flag when it finishes.

### Composite Merging Algorithm

The composite takes from streaming only the beats the internal series lacks: those inside an
internal gap, and those before its first beat or after its last (a strap recording that started
late or stopped early).

1. **Detect gaps**: scan internal points for a jump from one beat's end to the next beat's
   start greater than the expected RR interval + 2 seconds. A strap series is built by summing
   its intervals, so it rarely has a gap of its own; what streaming adds to it is usually the
   stretch the strap was not yet, or no longer, recording.
2. **Pick the uncovered beats** (`uncoveredBeats`): each streaming point, placed on
   `wallClockMs` (raw `t_ms` drifts after a BLE drop), is kept when it falls outside the
   internal span or inside a gap. When none is kept, no composite is built and streaming is
   used instead.
3. **Merge**: `mergePoints` interleaves those beats with every internal beat in absolute time,
   suppressing a duplicate when two beats from different sources land within
   `duplicateToleranceMs = 50` of each other. Added points are rebased onto `wallClockMs`. This
   is insertion of uncovered beats only, not a full two-way merge: the stream's arrival-time
   clock rarely lands within 50 ms of the strap's own beats, so merging all of it would put
   nearly every beat of the night in twice. It is the same rule `SessionMerger` applies when a
   later import is merged into an existing session (`mergeAddingOnlyUncoveredBeats`).

**Why 2-Second Threshold**: Normal RR intervals are 600-1200ms with ±200ms sinus arrhythmia variation. A 2-second buffer catches true recording gaps without flagging normal variation.

### Strap Link and Reconnection

The link is event-driven (`StrapLinkCoordinator`). SDK callbacks are pushed in order
through one stream (`StrapEventPump`) and applied on the main actor, so a disconnect can
never be applied after the reconnect that followed it.

1. **Readiness** (`StrapReadiness`): each link is a new generation. Polar SDK 8.x reports
   feature readiness only within ten seconds of service discovery; a feature it leaves
   unreported is *unconfirmed*, not unavailable, and callers go through
   `whenFeatureUsable`, which lets the SDK's own local guard decide and retries only its
   "not ready yet" refusals (`StrapErrorClassifier`).
2. **Heart-rate feed** (`StrapHeartRateFeed`): one subscription per link, opened when the
   link is established and re-opened on a short schedule until the strap delivers.
   Sessions never subscribe; they buffer what the feed delivers. A Verity Sense switches to
   PPI for a session. `scripts/check_hr_feed_subscribes_on_link.sh` keeps readiness waits out
   of it.
3. **Silence** (`StrapFeedHealth`): a linked feed that goes quiet is re-subscribed over the
   same link first; only a recording session escalates to a link reset, after the
   re-subscribe has had 30 s and at most once every 3 minutes.
4. **Drops**: `deviceDisconnected` **preserves `connectedDeviceId`** while a session is
   buffering and never touches the strap's own recording state. The SDK reconnects on its
   own (`automaticReconnection`); the app re-asserts the connect once and gives the session
   `PolarReconnectPolicy.windowSeconds` (20 min) before `reconnectExhausted` lets the
   collector save without it. A lost pairing (the SDK's `removePairingAndPairAgain`) is not
   retried and ends the wait at once, and so does a strap told to restart or power off
   (`StrapLinkLoss.deviceCommand`). A pairing negotiation the strap turned down
   (`retryPairing`, `StrapLinkLoss.pairingRejected`) is connected to again, up to
   `PolarReconnectPolicy.pairingRejectionLimit` times, without asking the user to forget the
   strap. A connect the user started that drops before the link stays connecting: the SDK
   keeps reconnecting on its own, and the app asks for the connect again after a wait that
   grows with each such drop (`StrapLinkConstants.preLinkReconnectDelays`, 2 s to 30 s), a
   later drop replacing the wait rather than adding a connect.
   A link that comes up within `StrapLinkConstants.sharedLinkMaxSec` of the user's connect,
   which the app's own Heart Rate Service connection did not hold and which was not asked
   for within `StrapLinkConstants.ownLinkSettleSec` of the app's own link ending, was
   already open in another app on the phone (iOS shares one link per strap). When such a link shows no beat
   and no ready feature for `StrapLinkConstants.sharedLinkNoticeSec`, the connection
   surfaces say another app is slowing the strap's setup
   (`StrapLinkState.setupSlowedByAnotherApp`); the first beat, feature or drop clears it.
5. On reconnect the session keeps every prior point and `streamingReconnectCount` increments.
6. **Restoration**: the Polar SDK's central carries a Core Bluetooth restore identifier
   (`PolarSDKFactory.restoreIdentifier`), so iOS can relaunch the app in the background for the
   strap after ending it. The app has scenes, so iOS hands no central identifiers at launch
   (Apple: `launchOptions` "is always nil"); `StrapRestoration`, run from
   `application(_:didFinishLaunchingWithOptions:)` (`LaunchRegistration`), decides each launch
   (`StrapRestoration.decide`, pure) and builds the central, through the strap connect, only for
   a background launch with an overnight stream the user neither ended nor dismissed, interrupted
   (last backup write) less than `maxResumableSessionAge` ago, for a user with access and
   Bluetooth already allowed. The application state at that callback can read `.background` for
   a launch from the icon too (no scene is connected yet), so `NightContinuation` looks for a
   foreground scene while it waits for the strap and before it resumes; one hands the night to the
   Session Interrupted alert. The SDK (8.3.0)
   keeps the restored peripheral but does not re-open it, so the app's own connect takes the link
   back. What the night does next is under "Resume after a crash" below. Foot pods and PM5s carry
   no restore identifier.

### Pause & Resume (Split Sleep)

**Pause**: Streaming stops, full analysis runs, session archived as `.paused`, score preview shown, state persisted to UserDefaults.

**Resume**: New linked session created with `linkedSessionIds` pointing to parent, hybrid recording starts. The parent's link to the child is written into the archive's copy in place (`archive.update`). A paused night that an archived segment was already resumed from is not offered to continue again (`findRecentPausedSessionOffMain`, `wasResumed`); the same test (`SessionRecoveryMath.isResumedSegment`: mutual link, the parent has a pause time, the segment ended after it) decides which entries `repairLinkedSession` may repair.

**Done**: `finalizeFromPause` marks the archive's copy complete in place, so a rewrite made since the pause (a rescore, a sleep refresh) is kept, and publishes that copy. The pause archive, the parent re-link and the finalize each request a re-upload.

**Starting while a night is ended**: the night being ended holds a claim (`StreamingLifecycle.claimOvernightEnding`, stamped with its time). A start or resume calls `refuseWhileEndingInProgress()` before any side effect: a claim younger than 30 minutes (`staleEndingClaimAge`) refuses with `alreadyRecording` and stays held; only an older one is dropped, with a warning. Quick readings and strap-only recordings also refuse while a night is paused or being ended (`requireConnectedWithNoNightHeld`).

**Combined Analysis**: Both sessions' RR data is merged before window selection. The window selector sees the full night and chooses the best recovery window across both periods. The score comes from the combined analysis — not from picking the "best" of two independent scores. Sleep boundaries from HealthKit span both sessions so the 30-70% band covers the entire night.

**Auto-finalize**: Triggers when the strap's battery drops to 5% or lower while paused (`bindBatteryAndReconnect`). A disconnect while paused does not end the night: it stays paused until the user taps Done or the battery rule fires.

**Continued after a background relaunch**: a night iOS ended while it streamed continues on its own when iOS relaunches the app in the background for the strap (`StrapRestoration`, see Strap Link item 6). `NightContinuation` holds the night's recovery claim (`InterruptedWorkoutAutoRecovery.claim`) and a background task assertion, waits for the strap (`StrapRestoration.connectionWaitSeconds`, 60 s), rebuilds the night paused (`SessionRecoveryCoordinator.recoverToPausedState`) and resumes it (`resumeOvernightStreaming`), the same two steps the launch alert's Resume and the Record tab's Resume take, so the strap's own recording of the gap is rescued and merged as below. A strap that does not connect leaves the night untouched for the launch alert; a resume that fails leaves it paused on the Record tab. The launch alert waits for the claim (`checkForInterruptedSession`), and never offers the recording this process is making.

**Resume after a crash**: the H10 keeps recording when the app is killed. The relaunch's Resume rebuilds the night from the phone's backup as a paused night; resuming arms the strap, whose start sequence first downloads the recording it kept to a rescue backup under an id of its own, listed in `IdLedger.strapRescues`. The night is then saved without the stretch between the crash and the resume. Once its review ends (`MorningSessionPipeline.onReviewEnded`), and at each launch, `SessionRecoveryCoordinator.mergeStrandedFullerBackups` places each listed rescue of the last seven days (`SessionRecoveryService.rescueMergeWindow`) in the finished overnight it began during (`ArchiveStore.lockedMergeTarget` as a copy of the same recording, and `StrapRecordingPolicy.recording(startedAt:belongsToSessionStartedAt:)`), adds the beats that night lacks from it (`SessionRecoveryService.rescueFill`: the night is the base, so no beat is added twice; the rescue fills the night's gaps and extends it past its last beat, as a stranded backup does, adds nothing before its first beat, and adds no beat that ends after that night's overnight window on the sleep schedule, `SessionRecoveryService.rescueBound(of:)`: a strap left recording through the morning holds daytime beats no night takes), analyses and scores it as a recovery is, and keeps the rescue under the night (`SessionArchive.updateIfChanged(_:keepingRecording:)`), so Lost Sessions no longer offers it. That happens only when the night then holds every beat of the rescue (`SessionRecoveryService.holdsRescue`); otherwise nothing is merged and the rescue stays in Lost Sessions with its backup unarchived. The write keeps the night's sleep and vitals snapshots as stored at that moment, and the reanalysis it asks for carries the score the night held before the write (`NightBeatsEdit.ScoreBeforeEdit`), so the score-change notice counts from it. A night that is recording, paused, being ended or under review is left alone (`nightsNotToMergeInto`). See [ADR 009](adr/009-accepted-sessions-are-frozen.md).

### Raw RR Backup Strategy

- **Initial backup**: the first tick writes immediately, whatever is buffered — `isDue` returns
  true when there is no previous backup, so nothing waits on a beat count
- **Incremental**: Every ~60 seconds (time-based, not count-based; `RawRRBackup.incrementalBackup` default `interval = 60`)
- **Force on reconnection**: Immediate backup when streaming reconnects
- Stored in the App Group container, which survives app updates but not deleting the app (iOS removes it with the last app in the group)

The time-based approach (Jan 2026 fix) replaced count-based backup which failed on reconnection when the buffer reset.

### Importing and rebuilding workouts Emuqu did not record

Two problems share one mechanism (`Sources/Import/`, surfaced by
`HealthWorkoutImportSheet` from the Fitness tab):

- **A recording that died.** A crash mid-workout leaves a stub — `WorkoutRecoveryService`
  archives whatever it had, which after an early crash is a one-second session. Apple Health
  still holds the passive record for that hour (steps, heart rate, distance, exercise minutes,
  flights), because it is sampled whether or not anything is recording.
  `HealthWorkoutImporter.rebuild` reconstructs the session from it and REUSES the stub's id, so
  the result replaces the ghost instead of sitting beside it, carrying the stub's tags and notes. `ActivityBoutResolver` supplies
  the one thing the passive record cannot: when the activity ended (a bout runs until activity
  stops for longer than `defaultMaxGap = 10 min`, capped at `maxBoutDuration = 6 h`).
  `InterruptedRecordingCard` puts this on the Fitness tab when such a stub exists, rather than
  waiting for the user to find the import sheet.
- **People who record somewhere else.** Strava, Garmin, Nike Run Club and the Workout app all
  write to Apple Health. `HealthWorkoutImporter.candidates` lists workouts from the last 30 days
  that Emuqu does not already have, excluding the app's own writes at the query
  (`HKSource.default()`) so the list is not the user's own history offering to import itself.

An imported or rebuilt session carries distance, pace, route, elevation, cadence, calories and
heart rate, and carries **no RMSSD, SDNN or DFA α1**. Apple Health stores averaged heart rate,
not beat-to-beat intervals, and nothing recovers those from an average — so `rrSeries` and
`analysisResult` stay nil rather than being filled from the wrong input. Same bargain the GPX
importer makes; both funnel through `ImportedWorkoutTrack` → `ImportedWorkoutBuilder`.

Two HealthKit details the rebuild depends on, both of which were once wrong:
sample queries use an **overlap** predicate, not `.strictStartDate`, because Health writes
these quantities as batched windows and the window covering the start of a bout usually began
before it; and the cumulative distance query keeps `.strictStartDate`, because containment is
the right rule when summing over an interval.

---

## Analysis Algorithms

**File Organization**: `RecoveryScoreCalculator` keeps the composite entry points and the display helpers, with `+Composite`, `+Tiers` and `+Training` (training-load sub-score feeding the *parallel* training-readiness path — in the current scoring, `ScoringVersion.current`, training load is **not** a composite tier). Three pieces live in their own types to keep it under the 1500-line limit: `ReadinessScoring` (training readiness), `VitalsScoring` (Tier 3 vitals sub-score + post-composite overrides) and `ScoreDetailBuilder` (tier composition and the detail sentences). Callers name the type that does the work (`ReadinessScoring.calculateReadiness`, `VitalsScoring.buildVitalsDetail`, `ScoreDetailBuilder.buildTierComposite`); `+InputTypes` keeps the two input types reachable as `RecoveryScoreCalculator.WorkoutLoad` and `.TierInputs`. `WindowSelection` is split into `+Scoring` (`findBestWindow`, `selectWindowByMethod`, `analyzeAtPosition`), `+Evaluation` (window scoring and classification) and `+Filters` (spike filtering and artifact thresholds).

### Artifact Detection

**Rolling Median Approach** — O(n × w) using insertion-sorted centered 50-beat sliding window:

Each beat is checked in this order against the median of its window. Every flag has confidence 1.0, because each band is a hard threshold.

| Classification | Condition |
|---|---|
| Technical | RR < 300 ms or > 2000 ms (`minRR`, `maxRR` in `Constants.swift`) |
| Extra beat | RR < median × (1 − 0.50) (`extraThreshold`) |
| Missed beat | RR > median × (1 + 0.50) (`missedThreshold`) |
| Ectopic | any other deviation from the median above 20%, on either side (`ectopicThreshold = 0.20`) |

### Time Domain Analysis

Requires ≥10 clean RR intervals. Metrics: meanRR, SDNN, RMSSD, pNN50, SDSD, meanHR, sdHR, minHR, maxHR, Triangular Index (N / max histogram bin, 7.8125ms bins).

### Frequency Domain Analysis

**Configuration**:
- Resampling: 4 Hz cubic spline to uniform grid (Nyquist = 2Hz > HF max 0.4Hz). Cubic spline preserves spectral characteristics better than linear interpolation.
- Welch method: 256-sample segments (64s @ 4Hz = 0.016Hz resolution) for LF and HF, 50% overlap, Hann window (-31dB side lobe attenuation), each segment linearly detrended before windowing
- Band boundaries: VLF 0.003-0.04 Hz, LF 0.04-0.15 Hz, HF 0.15-0.4 Hz
- VLF requires ≥10 min window (`minimumVLFWindowMinutes * 2`), nil otherwise. It comes from its own Welch pass with 1024-sample (256 s, 0.0039 Hz) segments; at 64-s segments the band is two bins next to DC
- Windows shorter than one segment use a single periodogram: Hann over the samples, then zero-padded, normalised by the window energy over those samples
- No segment spans a recording break: the window's clean beats are split into runs at each break, each run is resampled on its own, and the Welch periodogram is pooled over every segment that fits inside a run. When no run holds a full segment, the longest run alone is used

### DFA Analysis

Detrended Fluctuation Analysis quantifies fractal-like correlation in RR time series.

1. **Integrate**: Cumulative sum of (RR - mean)
2. **Partition into Boxes**: Log-spaced sizes from 4 to N/4 (per Peng et al. 1995)
3. **Detrend Each Box**: Fit linear trend, compute RMS fluctuation from residuals
4. **Log-Log Regression**: slope of log(F) vs log(n) = α

α1 (short-term, box sizes 4-16), α2 (long-term, 16-64, requires ≥256 beats).

Overnight DFA (`NonlinearAnalyzer`, and each candidate window in
`WindowSelector`) never makes two beats neighbours that were not:
a beat removed as an artifact (or, in window selection, as ectopic or out of
range) is replaced by linear interpolation between the kept beats either side
of it, the Kubios correction live α1 also uses, and the series is split at a
recording break, with no box spanning the split (`DFAAnalyzer.compute(window:)`).
Box sizes then run up to a quarter of the longest segment. Poincaré SD1 is
taken from the same adjacent pairs as RMSSD and SDSD, and entropy templates
stay inside runs of neighbouring beats.

**Bands** (`WindowSelector.RecoveryWindow`, `HRVThresholds`):
- α1 ≈ 0.75-1.0: **Organized recovery** — the app's resting reference range
- α1 ≈ 0.6-0.75: **Flexible/unconsolidated** — below the reference range
- α1 ≈ 0.5: intervals close to uncorrelated
- α1 > 1.0: **High variability** — more correlated than the reference range
- α1 < 0.6: **Anti-correlated** — uncommon in healthy resting recordings, most often a sensor-quality artifact

These band NAMES are the app's internal vocabulary for window selection and
scoring. They are not validated readiness classifications, and user-facing
copy does not present them as such. Two reasons, both
worth keeping in front of anyone editing these numbers:

- The published 0.75 anchor comes from **graded-exercise** protocols (Rogers &
  Gronwald), where α1 falls as intensity rises. It was never a resting
  readiness scale.
- The α1 figures this repo cites for sleep (PMC4100066, quoted on
  `optimalAlpha1Range`) put N3 — deep sleep, the stage most associated with
  physical restoration — at 0.78 ± 0.21, i.e. straddling the 0.75 lower bound.
  A band whose floor bisects the most restorative stage of the night cannot be
  the line between real recovery and noise.

The bands still drive window selection and a ±5 point Tier-1 adjustment, which
is deliberate and unchanged — there is no better-evidenced number to move them
to. `Tools/copy_linter` fails on the verdict phrases it lists.

### Stress Analysis

**Baevsky Stress Index**: `SI = AMo / (2 × Mo × MxDMn)` where AMo = amplitude of mode (% in modal 50ms bin), Mo = mode, MxDMn = max-min span.

**PNS Index** (-3 to +3): Average of z-scores for meanRR (ref 926ms), RMSSD (ref 42ms), SD1 (ref 29ms).

**SNS Index** (-3 to +3): Average of z-scores for meanHR (ref 66bpm), stressIndex (ref 100), SD2 inverted (ref 65ms).

**Readiness Score** (1-10, `StressAnalyzer.computeReadinessScore`): starts at 5.0. RMSSD ratio to the baseline (the geometric baseline over the last 60 stored nights, VO2max-adjusted): 0.85–1.15 → +2, 0.70–1.30 → +1, below 0.60 or above 1.50 → −2, otherwise 0. Until that baseline exists, `SessionScoringContext.ansConfig` falls back to the legacy settings baseline and then to the age- and fitness-based population RMSSD (`populationBaselineRMSSD`, 35 ms with no age set), so every reading the app scores uses the ratio. The absolute RMSSD bands (VO2max-adjusted) run only when no configuration is passed or the baseline is not above zero. DFA α1: 0.75–1.0 → +2, 0.60–1.25 → +0.5, otherwise −1. PNS − SNS: ≥ +1 → +1.5, ≥ 0 → +0.5, ≥ −1 → −0.5, else −1.5. Recent hard training adds back its (negative) load adjustment. Clamped to [1, 10]. It is a nearness score: a night 31% above the baseline earns no RMSSD points, so α1 and the PNS/SNS balance can put it at 3.5 under a high Recovery Score. The Help Center describes it the same way.

### Respiration Rate Estimation

Spectral only: resample the clean RR to 4Hz, each beat at its own time (`t_ms`), so a beat removed as an artifact leaves its time in the axis rather than shortening the series and raising every frequency; FFT; peak in the 0.15–0.5 Hz band (9–30 breaths/min) → breaths/min. Needs ≥ 60 RR intervals. The peak must be breathing, not noise or leakage: at least 40% of the band's power within ±0.02 Hz of it, and at least 5% of the strongest peak from 0.04 Hz up to the Nyquist frequency, so breathing faster than the band is not read as a slower rate inside it; otherwise no rate is reported. Sanity check: 6-40 breaths/min.

### Diagnostic Scoring

**AnalysisSummaryGenerator** (`computeDiagnosticScore`) computes a 0-100 diagnostic score from a base of 50, clamped to [0, 100]:
- RMSSD category: excellent +40, good +30, fair +20, reduced +10, low −10. With a baseline the category comes from the ratio to it (≥1.15 excellent, ≥0.85 good, ≥0.70 fair, ≥0.60 reduced, else low); without one, from the age-adjusted bands
- Stress Index: <100→+20, <150→+15, <200→+10, <300→0, ≥300→−15
- LF/HF: 0.5-2.0→+20, <0.5→+15, ≤3.0→+5, >3.0→−10
- DFA α1: 0.75-1.0→+20, otherwise 0
- ANS balance (PNS − SNS): ≥ +1→+15, ≥ 0→+10, ≥ −1→−5, else −15

The summary's headline score is the Recovery Score; the diagnostic score stands in only for a reading without one. The title and icon come from that score's `ScoreVerdict` (word and glyph: 90 Excellent, 75 Good, 60 Fair, 45 Pay attention, 30 Low, below that Very low) everywhere the summary appears: Morning Results, the PDF summary card, the assistant's context and its citations. The action steps read the same headline score (bands at 80, 60 and 40).

**Probable Causes** (60+ factors): Tag-based (alcohol, caffeine, travel, illness...), sleep-based (insufficient <6h, fragmented <80% efficiency, low deep <10%), pattern detection (consecutive declines, day-of-week), severe anomalies (>50% drop, elevated HR + low HRV).

---

## Window Selection

### Core Principle: 30-70% of Actual Sleep

Window selection operates on the **30-70% band of actual sleep duration** (from HealthKit when available), NOT recording duration.

### Selection Methods

| Method | Criteria |
|---|---|
| **Consolidated Recovery** (default) | Among organized windows, the one that scores highest under `RecoveryScoreCalculator.calculateTier1` — the ln(RMSSD) z-score model with its RHR and DFA adjustments, NOT raw RMSSD and NOT the block's own stability-weighted number. Falls back to RMSSD ranking when no recovery baseline (last 60 stored nights, minimum 3) exists yet. |
| **Peak RMSSD** | Highest RMSSD, no organization filter |
| **Peak SDNN** | Highest total variability |
| **Peak Total Power** | Highest frequency domain power (SDNN proxy) |
| **Custom** | User tap on chart → 400-beat window widened to span 5 min, ignores 30-70% band |

A custom window is a preview until the user taps Apply. Apply (`ReanalysisService.applyManualAnalysis` → `persistManualAnalysis`) re-scores the session from that window, sets `windowUserAdjusted`, keeps the automatic pick in `autoWindowResult` / `autoWindowScore`, archives the session (requesting a re-upload) and feeds it to `BaselineTracker.update`. From then on the stored score, the baseline later nights are scored against, and the trends all use the custom window. Cancel or leaving the screen saves nothing.

### Algorithm Steps

**Config**: 400-beat target window that also spans at least 5 min (`minWindowSpanMs`, first beat's start to last beat's end), 40-beat slide step, clean-beat requirement = max(50, 75% of window) capped at 300 for full windows, 30-70% band, stability weight 10.0.

**Artifact rate is a two-pass rule, not one number.** Pass 1 keeps only windows at or under
`maxArtifactRateStrict = 0.10`, the bound the literature converges on (Plews 2013, Lipponen &
Tarvainen 2019, Citi 2012). Only when that pass yields no organized window (for the peak
methods, no window at all) does the scan re-run at `maxArtifactRate = 0.15`, so a genuinely noisy night still produces a result instead of nil —
and `HRVDetailV2View` surfaces the rate so the user knows the reading is degraded.

**Step 1**: Build all windows within 30-70% using adaptive sizing:
- ≥400 beats in band → full 400-beat windows, extended beat by beat until each spans 5 min (a band shorter than 5 min is scanned on beat count alone)
- 240-399 beats → 50% of available beats
- <240 beats → 60% of available (minimum 60 beats)
- Step size: max(10, windowSize / 10)

**Step 2**: Filter isolated spikes (`isolatedSpikeRatio = 1.50` — RMSSD ≥150% of BOTH neighbours). No baseline-relative rejection, no magnitude caps. Only an interior window with two neighbours can be a spike, so the first and last windows always survive and the filter never empties a non-empty set.

**Step 3**: Classify each window — DFA α1 and HR CV. (The block carries an LF/HF field, but
the production evaluator never computes it per window and always passes `nil`, so the LF/HF
branch of the rule below does not run.)

**Step 4**: Among Organized windows, rank by `RecoveryScoreCalculator.calculateTier1` and take the top one, breaking ties on RMSSD then position. With no baseline the ranking falls back to RMSSD. If no organized windows exist, return nil.

### Window Classification

`ScoredRecoveryBlock.isOrganizedRecovery` is deliberately tolerant, and the exact rule matters
because it decides whether a night produces a score at all:

- **α1 available** (the path every production window takes): α1 ∈ [0.75, 1.0] **and**
  HR CV < 8%. `WindowSelector.scoredBlock` always constructs the block with `lfHfRatio: nil`,
  so this is the LF/HF-missing branch, where stability is mandatory so "organized" still means
  sustained regulation rather than an α1-only spike.
- **Dormant LF/HF branch**: `isOrganizedRecovery` also has a tolerant rule — α1 ∈ [0.75, 1.0]
  **and** (LF/HF ≤ 1.5 **or** HR CV < 8%) — but it is reachable only when a block is built with
  a non-nil LF/HF (unit tests do this; the selector does not).
- **α1 unavailable** (too few beats to compute DFA): HR CV < 8% alone. Stability is the proxy.
- **Flexible/Unconsolidated**: DFA α1 ∈ [0.60, 0.75]
- **High Variability**: DFA α1 < 0.6 or > 1.0, or α1 in the organized range without the stable HR it requires
- **Insufficient**: fewer than 60 clean beats, whatever α1 says; such a window is never organized

### Peak Capacity

Computed independently — highest sustained RMSSD regardless of organization. Represents physiological ceiling. May exist even with no consolidated recovery window.

### Consolidation Score

`recoveryScore = rmssd × (1 / (1 + stabilityWeight × hrCV))`

---

## Recovery Score Calculation

Research-informed three-tier composite using ln(RMSSD) z-score normalization (Plews et al. 2013, Buchheit 2014).

> **Scale note:** every tier computes on a **0–100** scale; the result is converted via `RecoveryScoreCalculator.toTenScale` (called from `MorningSessionPipeline+Analysis.swift`) to a **1–10** scale before it is stored on `HRVSession.recoveryScore`. The "0–100" here and the "1–10" in [Storage & Sync](#storage--sync) are the same number pre- and post-storage, not a contradiction.

**Architecture:** the score is `HRV + Sleep + Vitals`. Training load is **not** in the composite — it lives on the parallel Load & Trajectory page. Rationale: per Impellizzeri et al. (2020 IJSPP 15(6); 2021 Sports Med 51:581–592) ACWR's chronic denominator carries no real injury-prediction signal (random numbers in the chronic position produce nearly identical odds ratios). Per Doherty/Altini 2025 systematic review of 14 commercial composite scores and Marco Altini's HRV4Training methodology, training load already manifests downstream as suppressed HRV / elevated RHR — folding it back into the score double-counts the same physiological event. Rule restated in `ScoringWeights` doc-comment.

### Tier 1 — HRV Only (cold start, no sleep, no vitals)

```
z = (ln(RMSSD_today) - mean_60d(ln(RMSSD))) / SD_60d(ln(RMSSD))
hrvScore = SWC band model (Plews/Buchheit, defined in `RecoveryScoreCalculator.scoringParametersV2`):
         z ≤ -3.0  →  5  (floor)
         z = -1.5  → 25
         z = -0.75 → 64  (meaningful drop only starts below −0.75 SD)
         z = -0.5  → 72  (SWC deadband floor)
         z ∈ [-0.5, +0.5] → 72  (flat deadband — within ±0.5 SD = no change, NOT inflated)
         z ≥ +1.5  → 90  (plateau — above baseline is ambiguous per HRV4Training)

Adjustments (all five are applied; `calculateTier1` sums them):
  RHR:  zHR = (HR - HR_baseline) / HR_SD → clamp(zHR × -5, -10, +10)
  DFA:  α1 ∈ [0.75, 1.0] → +5  |  α1 > 1.2 → -5  |  α1 < 0.6 → -3
  CV:   7d CV < 2% → -5 (autonomic flatlining)  |  CV > 12% → -3 (unstable)
  ANS:  PNS − SNS < -1.5 → -6  |  < -0.5 → -3  |  ≥ +1.5 → +2  (±0.5 deadband)
  Stale: no session for ≥7 days → -5, growing by 5 per further week, capped at -20
```

Missing sleep: with sleep integration and `penalizeMissingSleep` on, a Tier 1 night with no sleep data
loses `missingSleepPenalty` (10) after the factor sum, alongside the SpO2 penalty, and is listed in
`ScoreBreakdown.penalties` as "No sleep data (−10)". The perceived-readiness blend recomposes through
the same `composeFinalScore`, so it keeps both penalties.

When the recovery baseline (last 60 stored nights) has fewer than 3 days of data
(`RecoveryBaselineStats.minimumDays`), a reading is scored on absolute RMSSD bands (≥60 → 85, ≥45 → 70, ≥30 → 55,
≥20 → 40, else 25), provisionally until the baseline forms (science register: `rmssd-absolute-fallback-bands`). A night
with no usable RMSSD scores the raw ANS readiness score (1-10 → 10-100) when the analysis produced one, else 50.
A re-score (Reanalyze, a sleep edit, the score-only repairs) of a night older than the 90 stored nights reach builds its
baseline from the archive's nights before it by the tracker's rules (`ReanalysisService.scoringBaseline`); when no
baseline can be built, the stored score and breakdown stay (`ReanalysisService.keepsStoredScore`).

The ANS-balance term is the one the window-ranking trace calls out as excluded — `WindowSelector`
ranks candidate windows on the other four, so a window's rank score and the session's final
composite can differ by ±3 to ±6.

### Tier 2 — HRV + Sleep (sleep present, vitals absent)

Every night with sleep minutes, staged or not, gets `SleepScienceAnalyzer`'s enhanced score as its
sleep sub-score (`RecoveryScoreCalculator.calculateSleepScore`): duration 25, efficiency 20, deep +
REM 20, continuity 15, cycles 10, architecture 10 points, with age-adjusted norms. A section the
night did not measure (stages, cycles and architecture without stage data; efficiency and
continuity when wake was not measured) gets half credit, and a duration debt below 85% of the
target caps the score. A duration-only night is scored this way, not by the formula below.

The weighted formula (`zeroMinuteNightScore`) runs only for a night with zero sleep minutes, where
the analyzer declines. Duration uses 24-hour sleep, so a qualifying nap still counts, and deep and
REM always take the neutral 0.5:

```
sleepScore = (durationRatio × 0.35 + efficiency × 0.25
            + 0.5 × 0.25 + 0.5 × 0.15) × 100

Normal:   tier1 × 0.70 + sleepScore × 0.30
Double-penalty dampening (z_hrv < -1.0 AND sleepScore < 50):
          tier1 × 0.85 + sleepScore × 0.15
```

Double-penalty dampening prevents counting the same event twice when HRV already reflects poor sleep.

### Tier 3 — HRV + Sleep + Vitals (full-signal day)

```
vitalsScore = average of available sub-scores (RHR, RR, wrist temp):
  RHR:    zHR = (RHR - HR_baseline) / HR_SD; max(0, 100 - zHR × 10) [floor 0]
          (below-baseline RHR scores 100 — no penalty for being well-rested)
  RR:     dev = RR - RR_baseline_7d; max(0, 100 - max(0, dev - 1) × 15) [floor 0]
          (within ±1 br/min of baseline scores 100)
          No personal baseline yet → graded against the population window instead:
          12–18 br/min → 100, above 18 → the same 15/br-min gradient, below 12 → flat 90
          (a very low overnight RR is the same signal as a low resting HR, not a deficit)
  Temp:   dev = tonight − mean of the 7 days before tonight (both on the same normalised scale;
          `RecoveryScoreCalculator.wristTemperatureAgainstPersonalBaseline`); no baseline → dropped
          POSITIVE deviation only — dev ≤ 0.3°C → 100  |  ≤0.5 → 75  |  ≤1.0 → 50  |  >1.0 → 25
          A cooler-than-baseline reading scores 100. It reflects bedroom temperature, lighter
          bedding, deeper SWS or cycle phase, none of which indicate impaired recovery, and an
          abs(dev) penalty has no support in the literature.
  Missing inputs are dropped — score is the average of what's available.
  All-nil vitals → returns nil → caller falls back to Tier 2.

composite = tier1 × 0.60 + sleepScore × 0.25 + vitalsScore × 0.15
```

### Comeback mode

When the user toggles `comebackModeStartDate` (Settings → Modes → "Comeback mode"), the Tier 3 weights shift for 21 days:

```
HRV 0.80 + Sleep 0.20 + Vitals 0.00
```

Rationale: RR, RHR, and wrist temperature can stay elevated for weeks after a viral infection (Apple's published RR-as-illness-precursor data shows multi-day lag). HRV is the most adaptive autonomic signal; weighting it heavier during a comeback prevents slow-recovering vitals from dragging the score down while the user re-acclimates. Vitals are still surfaced in the breakdown for visibility — they're just not contributing weight. Window auto-expires on day 21 (`ComebackMode.isActive`; no setter mutation; the value type can't self-clean, so the date stays until the user manually toggles or the settings document is rewritten). Whether the window covers a night, and the age the sleep sub-score reads, are taken on the night's reference date (`ScoringConfiguration.onNight`, the session end), never on the day the score is computed, and frozen on the breakdown (`ScoreBreakdown.scoredWith`). A re-score reads the frozen values (`ScoringConfiguration(for:settings:)`); a breakdown stored before them reads the settings as of its night. The iCloud copy carries the frozen Comeback status without the age (a birthday may come from Apple Health); a frozen breakdown with no age reads the age from the birthday as of its night and keeps its Comeback status (`ScoringConfiguration.frozen`).

### Vitals overrides (post-composite, all tiers)

Only SpO2 retains a post-composite penalty in the current scoring:

- SpO2 average over the 24 h before the reading ends <95% → −10 (flag-only signal — often reflects altitude or sleep apnea rather than recovery state)

Respiratory rate and wrist temperature carry no post-composite penalty. They feed the Vitals factor (Tier 3) as a continuous sub-score.

Magic numbers for all scoring thresholds (z-score clamps, DFA bands, CV thresholds, Vitals sub-score weights, Comeback weights, SpO2 penalty, etc.) are centralized in the constants files: `ScoringWeights` lives in `Constants.swift`, while `RecoveryScoreConstants` (and the ACWR / capacity-ratio / freshness-bonus figures) lives in the `RecoveryScoreConstants.swift` extension.

### Confidence pips (cold-start UX)

Three-stage indicator next to the score, which every screen shows from the first night:

```
nights 1–13:  ●○○ "Building baseline"     (nights 1–3 on general thresholds)
nights 14–27: ●●○ "Provisional baseline"  (baseline still maturing)
nights 28+:   ●●● "Full algorithm"        (baseline keeps growing to 60 nights)
```

Tap reveals the night count + an explanation. Source: `BaselineTracker.daysCollected` (nights in the baseline). The thresholds are `ScoreAppearancePolicy` (`DashboardSessionPolicy.swift`): z-scoring needs `BaselineTracker.RecoveryBaselineStats.minimumDays` (3) earlier nights, so nights 1–3 use absolute thresholds and the line under the verdict says so instead of naming "your usual range" (`ScoreAppearancePolicy.subverdict`); the score is shown from `scoreShownNights` (1), provisional at `provisionalBaselineNights` (14), full at `fullBaselineNights` (28). Help, the manual and onboarding state the same rule. Implemented in `ConfidencePip.swift`.

### Score feedback

No screen asks the user to rate the Recovery Score. The only morning input is the 1–5 morning feeling (the pre-score prompt and the dashboard chip), stored on the overnight session. `RecoveryScoreFeedbackStore` (App Group, `Feedback/recovery_score_feedback.json`) is never read into scoring and is cleared by "Delete all my data". Feedback is deliberately **not** wired into automatic weight adjustment (it would create a self-fulfilling prophecy — the user who consistently rates high-score-bad-day would pull the score down even when the algorithm is correct).

---

## Training Readiness Calculation

Training readiness (0-100, shown 0-10) starts from the morning recovery score and takes off the training done since that reading (`ReadinessScoring.calculateReadiness`). Training before the reading is already in the morning HRV, resting HR and sleep, so a load model on top would count it twice. Training load does not feed the recovery score either.

```
acuteFatigue = Σ TRIMP_i × 0.30 × e^(−hoursAgo_i / 24)   (workouts since the morning reading's day began; today's TRIMP × 0.35 without them)
pull         = 100 − map(acuteFatigue / max(CTL, 100/7))
readiness    = clamp(recoveryScore − pull, 0, 100)
```

The capacity map, read as the pull from 100:

```
ratio 0.0  → no pull
ratio 0.8  → 15
ratio 1.0  → 30
ratio 1.3  → 50
ratio 1.5  → 70
ratio 2.0+ → 90
```

So the same session costs a trained user less than a beginner. The CTL floor, 100/7 ≈ 14.3 TSS/day (`capacityRatioCTLFloor`, one hour at threshold a week), keeps the ratio from dividing by a near-zero base.

Why: HRV-guided training trials make the day's hard-or-easy call from morning HRV against the person's own range, and none takes recent load as an input (Kiviniemi 2007, 2010; Vesterinen 2016; Javaloyes 2019; Nuuttila 2022). τ = 24 h follows cardiac autonomic recovery: up to 24 h after low-intensity, 24–48 h after threshold-intensity and at least 48 h after high-intensity exercise (Stanley et al. 2013). ATL's 7-day constant is a performance-model convention whose fitted fatigue constants are imprecise (19 days, 95% CI 6–32, in elite swimmers; Hellard et al. 2006); held under readiness, it kept the number down for a week after a training block while the morning HRV read recovered. Oura dropped Previous Day Activity and Activity Balance from its Readiness in December 2026 (support.ouraring.com, "Readiness Contributors"); WHOOP and Polar (Nightly Recharge white paper) keep load beside the HRV-based score rather than in it.

ATL, CTL and ACWR stay on screen as context: the readiness panel's "Load vs fitness" row, Load & Trajectory, and `TrainingAdviceGate`, which holds the "Ready" word and the push advice when the ratio or form gives a reason. Emuqu does not surface ACWR by name in user-facing copy and does not present it as an injury predictor (rules 11 and 13 of the system prompt in `AssistantSystemPrompt+Text.swift`).

### Frozen and live values

At acceptance readiness is frozen with no training since the reading, so it equals the recovery score (`ReanalysisService.computeFrozenReadiness`). The live value (`LiveReadiness`) adds the workouts since the start of the reading's day; it drops after a workout and climbs back toward the morning score as the term decays. The next morning's reading replaces the anchor.

### Key Difference from Recovery Score

| Metric | Scale | Based On | Updates |
|--------|-------|----------|---------|
| Recovery Score | 0-100 | HRV (60%) + Sleep (25%) + Vitals (15%); SpO2 post-penalty | Fixed at morning measurement |
| Training Readiness | 0-10 | Recovery score less training since the reading (24 h decay, read against CTL) | Live throughout the day |

References: Kiviniemi et al. (2007 Eur J Appl Physiol, doi:10.1007/s00421-007-0552-2; 2010 Med Sci Sports Exerc, doi:10.1249/mss.0b013e3181cd5f39); Vesterinen et al. (2016 Med Sci Sports Exerc, doi:10.1249/MSS.0000000000000910); Javaloyes et al. (2019 IJSPP, doi:10.1123/ijspp.2018-0122); Nuuttila et al. (2022 Med Sci Sports Exerc, doi:10.1249/MSS.0000000000002968); Stanley et al. (2013 Sports Med, doi:10.1007/s40279-013-0083-4); Hellard et al. (2006 J Sports Sci, doi:10.1080/02640410500244697); Impellizzeri et al. (2020 IJSPP 15(6); 2021 Sports Med 51:581–592) on ACWR's signal value; Plews et al. (2013), Buchheit (2014) for HRV monitoring.

---

## Sleep Pipeline

### Sleep Boundary Resolution

Consolidated resolver with fallback chain:
1. HealthKit sleep data (primary)
2. HR-based estimation from RR data (optional; an onset-only estimate keeps no wake)
3. Recording boundaries (final fallback). The resolver itself returns nothing for what it could not
   resolve, never a stand-in, so a caller can tell resolved boundaries from none; the window selector
   then uses the recording's own start and end

**Fresh-data handling**: When `MorningResultsView` fetches HealthKit data covering a longer sleep period than was available at acceptance, `updateSessionSleepBoundaries()` writes the extended boundaries into the archived session (clamped to recording duration). The boundaries come from Apple Health, so they stay on the device and are not uploaded to iCloud.

### Sleep Query Window

`fetchSleepData(for:recordingEnd:rrPoints:autoSleepExtension:rrStart:)` queries the recording's own
boundaries. `rrStart` is when the strap recording the beats started, for a caller whose search
range is wider than the recording (night acceptance searches the whole night from the bedtime
window); beat-estimated sleep is placed from it, and nil means the recording start. There is no display-vs-analysis mode switch: an earlier `extendForDisplay` flag
(false = exact boundaries, true = extend to 2pm next day) is described in older notes but does
not exist in the code. The only thing that widens the query is a supplied `autoSleepExtension`,
which — see below — nothing currently supplies.

### HRV Sleep Stage Classification

Two-path strategy in `SleepMergingPipeline`:

**Path 1 — HRV-Enhanced Watch Stages** (Watch stages + augmentation enabled):
- Uses Watch stages as anchor
- Compares each 5-minute epoch the Watch covers against RR-derived features (RMSSD, HF power, HR variance)
- Reclassifies where HRV evidence strongly disagrees (deep↔core, REM↔awake)
- Only the overridden epochs change: Watch sleep outside the strap recording, across strap dropouts, or never overridden keeps the Watch's stages and timing

**Path 2 — Full HRV Classification** (no Watch stages):
- Generates deep/core/REM/awake from RR data alone
- Uses epoch-level RMSSD, HR, and spectral features per ~5-minute window
- Requires ≥100 RR points and valid sleep boundaries

The `enableHRVSleepAugmentation` setting controls augmentation only — standalone classification (Path 2) always runs when no Watch data exists.

### Sleep Science Analysis

Based on Ohayon et al. (2004), Buysse et al. (2014), Phillips et al. (2017):

- **Fragmentation Index** (0-100): Wake episode frequency and awake time. Lower = better.
- **Sleep Cycles**: Detects NREM→REM cycles. Typical healthy: 4-5 complete.
- **Architecture**: Checks deep sleep front-loading (early night) and REM back-loading (late night).
- **Age-Adjusted Norms**: Expected deep/REM/efficiency ranges by age.
- **Enhanced Score**: Multi-factor 0-100, the sleep sub-score for every night with sleep minutes, staged or not (see Tier 2): continuity is unmeasured when the night's wake was not measured, and cycles without stage data, and each then takes half credit.

### HR-Estimated Sleep (fallback, not extension)

When HealthKit returns **zero** sleep for a session, `MorningResultsViewModel.estimateSleepFallback`
tries to recover a night from what the passive record does hold, in this order:

1. **RR-derived estimate** from the session's own beats (`HRSleepEstimator.estimateSleepFromHR`),
   when the recording captured any.
2. **Apple Watch passive HR** (`estimateSleepFromHealthKitHR`), over the session window extended
   to the end of the user's sleep schedule.

This is a **coarse heuristic, not a polysomnography-validated staging model** — HR-only
sleep/wake detection is limited by the absence of motion/actigraphy, and the app makes no
validated-accuracy claim for it. It runs only to fill a night that would otherwise show nothing.

Algorithm (arithmetic in `HRSleepEstimator`):

  1. Smooth the passive-HR samples with a **20-minute rolling average** (handles sparse, noisy data)
  2. Require an HR range **≥ 8 BPM** across the window — below that there's no meaningful
     sleep/wake split, so it bails
  3. Adaptive threshold = `maxHR − (maxHR − minHR) × 0.5` — the **midpoint of the window's own
     HR range**, so it self-personalises per night
  4. Sleep onset = first **2 consecutive** smoothed points below threshold, accepted only within a
     plausible sleep-onset latency (20 min, wall clock) so deep-sleep bradycardia can't report a bogus
     late onset and shrink the night; a later detection is a misfire and onset falls back to bedtime
  5. Wake = end of the **last continuous** below-threshold block, so a mid-night HR
     bump (bathroom trip, REM tachycardia, BLE-gap artifact) doesn't truncate the night

```
minimumSamples      = 12 (~2 h at 10-min spacing)
minimumSleepMinutes = 120
smoothing window    = 20 minutes (rolling average)
HR-range gate       = ≥ 8 BPM
threshold           = 50% of the window's HR range (min→max midpoint)
onset rule          = first 2 consecutive smoothed points below threshold (≤ 20 min, else bedtime)
```

> **Not implemented: post-session sleep extension.** `SleepResolver.AutoSleepExtension` exists
> and `fetchSleepData` threads it through to the merging pipeline, but **nothing in the app ever
> constructs one** — every production call site passes nil, and only `SleepResolverTests` builds
> one. So there is no "the user took the strap off, went back to bed, and the app annexed the
> extra sleep" path in the shipping build. The resolver is ready for it; the trigger is not
> written.
>
> The detector is the threshold heuristic above. There is no ECDF or percentile detector in the
> code. The method is a deliberate choice: for HR-only, motion-free detection the thresholding
> method is a marginal factor next to the HR-only accuracy ceiling, and this heuristic is
> hardened against the real overnight artifacts above.

---

## Baseline & Trends

### 7-Day Rolling Baseline

- Rolling window: 7 days, minimum 3 samples, max 90 data points stored
- Metrics: RMSSD, SDNN, meanHR, HF, LF, LF/HF, DFA α1, Stress Index, Readiness

**Admission**: overnight sessions only (quick, nap, breathe and workout readings never enter), and only HRV-reliable, structurally sound ones (`BaselineTracker.isStructurallySound`): a window or session of at least 5 minutes, a session of at least 3 hours whichever side of the baseline it lands, and not a whole-recording analysis with more than 15% artifacts.

**One slot per night**: slots are keyed by the night's wake date (`SleepSchedule.nightKey`), not the calendar day, so a night started at 23:30 and its 00:30 continuation share a slot. The key is read in the phone's current time zone, so two readings whose starts are more than 18 hours apart (`SleepSchedule.nightReach`) hold two slots under one key (`SleepSchedule.isSameNight`): nights recorded in another zone can share a key after travel, and they stay two nights. When a night has more than one reading, only one contributes:
- A morning reading (ends inside its own night, no later than expected wake + 4 h) always beats a non-morning one
- Otherwise the newcomer must be objectively better (consolidation, organized recovery, artifact and HR-stability gates, then >5% readiness)
- A newer reading of the session already in the slot is not a rival: each point records its `sessionId` (points saved before that are matched by start), and a re-analysis or hand-picked window first removes the session's earlier reading, then puts the new one in its place. If the new analysis no longer passes the gates, the old reading simply leaves the baseline
- The change callback runs after the tracker's lock is released (`notifyIfChanged()`)

### 60-Night Recovery Baseline

Separate from the 7-day baseline, used for z-score normalization:
- `lnRmssdMean`, `lnRmssdSD` over the last 60 stored nights (`historicalData.suffix(60)` — a
  count of nights, not a 60-day date window, so gaps in recording stretch it over more than
  60 calendar days)
- `lnRmssdCV7Day` — 7-day coefficient of variation (overreaching signal)
- `meanHRBaseline`, `meanHRSD`
- Minimum 3 days for a z-score (`RecoveryBaselineStats.minimumDays`); below 7 days both the ln(RMSSD) SD and the resting-HR SD are widened by √(7/n) (≈1.53× at 3 days, `BaselineTracker.smallSampleWidening`) so early scores stay near the middle
- A night is scored against the nights before it, never itself or later nights (Kiviniemi 2007, Plews 2013: the reference is built from earlier days): scoring paths use `recoveryBaselineStats(excludingNightOf:sleepSchedule:)`, which keeps only slots whose night key is earlier than the scored night's. The plain `recoveryBaselineStats` (every night) is for display

---

## Storage & Sync

### Session Archive

File-based JSON in App Group container with SHA256 integrity checking.

**Index**: `SessionArchiveEntry` stores lightweight metadata in memory — e.g. sessionId, date, endDate, recoveryScore, meanRMSSD, meanHR, stressIndex, meanSDNN, tags, sessionType, linkedSessionIds, plus `fileHash` / `filePath`, `notes`, and the sleep-index fields (`sleepEnd`, `sleepSegmentCount`, deep/rem/core/awake minutes, nocturnal-HR-dip) that make trend + AI queries possible without loading full sessions (see `Emuqu/Sources/Models/SessionArchiveEntry.swift`, `SessionArchiveEntry` for the authoritative field list). This enables trend computation and filtering without loading full sessions from disk. A sorted cache (`sortedEntriesCache`) avoids re-sorting on every `entries` access.

**Locking**: `archiveLock` (NSLock, not re-entrant) protects the in-memory index, and `archive()`, `retrieve()`, `entries` and the other public APIs take it per call. `archive()` holds it for the whole write: reading and decrypting the stored file when the incoming session has no `rrSeries` (a write that would drop stored beats is refused, and the fuller copy, with the stored beats, is saved and logged as a warning), reading the same-night session it may fold into, encoding and encrypting the session, writing the file and saving the index. `retrieve()` holds it across the file read, hash check, decrypt and full decode. A caller of any locked API, the main thread included, waits for whichever of those is in progress, so a lookup as small as `entries` or `exists` can wait as long as one whole session file takes to read or write, which for an overnight session carrying its beat series is the largest file the archive holds. `retrieveLightweight()` takes the lock only for the index lookup and reads, decrypts and decodes outside it, so dashboard and list loads run in parallel and do not hold up other callers. The index backfill migrations (recovery scores, end dates, metrics, sleep index fields, the legacy import index) gather work under the lock, release it to read sessions, and reacquire it to apply the patches. `removeDuplicates` reads and rewrites a keeper session under the lock when it carries user content over from a duplicate, and `relinkSameNightSessions` rewrites each relinked parent session under it.

**Lightweight Retrieval**: `retrieveLightweight()` sets `skipRRSeries = true` on the JSON decoder, skipping the heavyweight `rrSeries` field (~700KB–1.5MB for overnight sessions). All other fields (analysisResult, sleepSnapshot, vitalsSnapshot, etc.) are preserved. Used by dashboard session loading, paused session search, and trend views.

### UI Session Load Contract

Load limits are per-screen, not tab-routing-dependent: no screen inherits another screen's
list. `MainTabView` holds exactly one such list — `@State var sessions`, the dashboard's own
35-session slice, which it loads and passes into `DashboardV2View` and nowhere else. Every
other screen fetches its own.

| View | Source | Scope | Invalidation |
|------|--------|-------|--------------|
| `DashboardV2View` | `recentSessionsAsync(limit: 35)` (`MainTabView.dashboardSessionLoadLimit`) | 35 newest sessions — Recent strip needs deeper archive coverage to keep its swipe rail populated through gaps; only 8 are visible at a time. | `RRCollector.archiveVersion` + `CloudKitSyncManager.pullVersion` |
| `TrendsV2View` | `recentSessionsAsync(limit: nil)` → filter `sessionType == .overnight && analysisResult != nil` | **All qualifying overnight sessions.** No code-path cap below the selected period. | `RRCollector.archiveVersion` + `CloudKitSyncManager.pullVersion` |
| `HistoryView` | `archive.entries` (full index) + lightweight retrieval on demand | Full set, paginated display-only (`pageSize = 10`) | `RRCollector.archiveVersion` |

**Trend cap contract**: The only user-facing cap on trend input is the period selector (`twoWeeks` / `month` / `threeMonths` / `all`). No routing, tab-switch, or refresh code path may silently reduce the set below the selected period. If post-filter the set has <2 data points, `TrendsV2View` shows an explicit "need more overnight sessions" state.

**Concurrency**: Each view owns one in-flight refresh `Task`; issuing a new refresh cancels the prior one. UI state writes occur on `MainActor` after `!Task.isCancelled` is checked **both** before the MainActor hop and again inside the closure — cancellation is cooperative, and the outer guard races the hop.

**Sort orders (deliberate, not a bug)**:

| Layer | Sort | Reason |
|-------|------|--------|
| `SessionArchive.entries` | `startDate` descending (newest-first) | Primary index; `recentSessionsAsync(limit:)` walks it front-to-back. |
| `HistoryViewModel.filteredEntries` | `displayDate` (= `endDate ?? startDate`) descending | Users think of an overnight as happening on the morning it ends, not the evening it began. |
| `TrendAnalyzer.filteredDataPoints` | `date` ascending | Time-series plotting + linear regression expects left-to-right chronology. |

Each layer re-sorts only because its consumer requires a different order. Do not try to unify.

**Delete Safety**: `deletedSessionIds` prevents CloudKit sync from re-creating deleted sessions. `delete()` atomically: (1) adds to `deletedSessionIds` and persists, (2) removes from active index, (3) deletes file.

**Deleted list on disk**: `deletions.json` (`DeletionRecords`) holds each tombstone with its deletion time, in one write, so a tombstone is never on disk without its time. It is written first and is the file this build reads; `deleted.json`, the id list older builds read, is written after it from the same set, and a failure there is logged, not thrown. The first launch without `deletions.json` builds it from `deleted.json` plus the times older builds kept in `UserDefaults` (`archive.deletionTimes`), for the ids the list holds; that key is never written again. A `deleted.json` newer than `deletions.json` with other ids means an older build ran since: its list stands, with the recorded times, and is written back as `deletions.json`. When the file cannot be read at launch (locked before the first unlock), the list stays where it is and a stand-in is held (empty once `deletions.json` exists, since the frozen key would bring back sessions restored since); saves, sync and reconcile wait, and the next read replaces the stand-in rather than joining it. Bytes that do not decode are set aside as `.unreadable_<time>` and `deleted.json` is read instead, at launch and at that later read alike.

**Purge gate**: while Delete All My Data runs, `PurgeGate` (`Emuqu/Sources/Services/PurgeGate.swift`) refuses every archive disk write. Session files (`writeArchiveBytes`), the index (`SessionArchive.saveIndex`), the deleted-session list (`saveDeletedIndex`), the re-encryption of a Trash or quarantine copy (`reencryptParkedCopy`) and the launch-time protection-class rewrite (`rewriteWithProtection`) run their write inside `PurgeGate.admitWrite`, which throws `PurgeGate.Refused` during a purge, so every write path (archiving, `update`, batch imports, merges, migrations, deletions, re-encryption) is covered; moving or removing a file already there (into the Trash or quarantine) is not gated; `beginPurge()` waits until the writes already admitted have finished. `CloudKitSyncManager.cloudUploadsAllowed` also requires `!PurgeGate.isPurging`, and uploads and the full sync re-check it inside their serializer turn. `DataPurgeService.purgeAllUserData` refuses while recording, closes the gate, turns iCloud Sync off, awaits the remote delete (which deletes the app's zones only in the account this device last synced with, `CloudAccountIdentity.lastSyncedAccount`, or, when it has synced with none since its last successful remote deletion, in the signed-in account unless sync was stopped for a different account; otherwise it reports failure and deletes nothing. The last-synced account and the stop reason survive the local wipe, so a rerun is held to the same account), then checks for a recording again (`Refusal.recordingStartedDuringDelete`: nothing on the device is wiped and sync stays off) before the local wipe.

**Duplicates**: `removeDuplicates` picks the keeper of tied duplicates by session id, so the result does not depend on index order. Before a copy is retired, its tags, notes, morning feeling (with its tags) and perceived readiness are carried into the keeper (`carryUserContent`), which is stamped and re-uploaded; a copy that cannot be read is not retired that pass. `repairArchive()` throws when the archive cannot be listed or the rebuilt index cannot be saved. A same-night fold stamps `modifiedAt` when it changes the target and asks for the target's re-upload (`archivedId(of:)` maps a folded id to it).

**Recovery Score**: `session.recoveryScore` stores the composite recovery score on a 0-10 scale — the 0-100 composite divided by 10 (`RecoveryScoreCalculator.toTenScale`). Every screen multiplies it back by 10 and shows it as 0-100; only the HRV-only fallback (`ANSMetrics.readinessScore`, used before the composite is computed) is natively 1-10. In the current scoring (`ScoringVersion.current`) it's HRV + Sleep + Vitals when all three are available, falling through to HRV + Sleep or HRV only when inputs are missing. Each `ScoreBreakdown` is stamped with the version that produced it (`scoringVersion`); scores stored before the stamp existed decode as `unversioned`. Older sessions may have been computed under v1 (HRV + Sleep + Training); `ScoreArchitectureChangeSheet` only discloses the change, and re-running `reanalyzeAllSessions` from Settings recomputes history if the user wants it. `ANSMetrics.readinessScore` remains available in `analysisResult` as the HRV-only readiness component. The window selector's `RecoveryWindow.recoveryScore` (RMSSD × stability) is for ranking only, not persisted.

**Deferred Migrations**: `runDeferredMigrations()` runs 9 passes on a background thread at launch: `reencryptPendingSessions` and `resealPlainIndexIfNeeded` (re-encrypt session files and the index written plain while the key was unavailable), `migrateRecoveryScores`, `migrateEndDates`, `migrateMetrics` (backfills meanHR/stressIndex), `migrateSleepIndexFields` (backfills `sleepEnd` / `sleepSegmentCount`), `migrateLegacyEliteImportIndex`, `removeDuplicates`, and `relinkSameNightSessions`. Each is a no-op if already complete.

**File Organization**: `Archive` is split into extensions — `ArchiveMigrations.swift`, `+IndexBackfills.swift`, `+DuplicateSelection.swift`, `+DuplicateQuarantine.swift` and `+Relink.swift` (deferred migrations), `SessionMerger.swift` (session merging logic), and `SessionArchive+Repair.swift` (integrity repair utilities).

### iCloud Sync

Off by default (`UserSettings.iCloudSyncEnabled`); the user turns it on from its own onboarding page or Settings → iCloud & Data. Once on: CloudKit private database, auto-upload on every save, ZLIB compression (~80-90% reduction), encrypted on the device before upload, full sync on launch/foreground. Deletes propagate via soft-delete flag. A session restored from the Trash after its deletion reached iCloud is marked on its record (`isDeleted = -1`, `TrashRestoreCoordinator.restoredMarker`) with the time the restore was made (`restoredAt`), which later uploads carry unchanged; a device holding a deletion adopts the restore only when the restore is later than its deletion, so re-uploading a restored session does not undo a deletion made since on another device. The `restoredAt` field must be deployed to the production CloudKit schema; until it is, restores go up with the marker alone and are compared by the record's modification date (`CloudOptionalFields`). No third-party servers. Sample nights are never built into a record (`CloudUploadExclusion.sampleData`). A session kept on this device only is marked on its record (`isDeleted = 2`, `keptOnDeviceMarker`, payload removed) instead of being deleted, and pulls and conflict resolution leave the marker alone. All `CloudKitSyncState` writes go through one serial queue.

**Account identity.** Sync belongs to one Apple ID (`Emuqu/Sources/Storage/CloudAccountIdentity.swift`). The `userRecordID().recordName` of the account sync was enabled for is kept in this device's `UserDefaults` only. Nothing is read from or written to iCloud (full sync, uploads, tombstones, live backups, settings push and restore, the sync-off scrub, creating the cloud key) until this launch has confirmed the signed-in account is the recorded one (`CloudAccountGuard.confirmAccount`); `.CKAccountChanged` drops the confirmation at once, and pulls and pushes stop mid-run when it goes. A different account stops sync (`stopSync(.differentAccount)`): the per-account bookkeeping is reset, the recorded account forgotten (it stays the last-synced account, `CloudAccountIdentity.lastSyncedKey`, which bounds Delete All My Data), `iCloudSyncEnabled` set off and the reason shown under the switch; nothing on the device is touched, and the user opts in again. An install from before the identity was recorded adopts the signed-in account on the first successful check of a launch in which the account status did not change. When the account did change during that launch while sync bookkeeping remains (`Verdict.attributeBookkeeping`), the check first fetches up to five of the sessions this device uploaded from the signed-in account's session zone, reading only their deletion flag and writing nothing (`lookUpBookkeeping`): one found adopts the account; all missing, the zone missing, or nothing uploaded to look up makes it a different account; any other error decides nothing. With sync off and no bookkeeping nothing is adopted, and a stop while sync is already off resets the bookkeeping without a notice. `.CKAccountChanged` itself is handled by `CloudAccountChangeHandler`: a signed-out or restricted account shows the not-signed-in error, a temporarily unavailable one is left for the next sync, and an available one clears that error and runs a sync (with sync off, just the account check), which starts with the account check. When the session or settings zone is gone (`zoneNotFound`, `userDeletedZone`), `zoneWasDeleted` re-checks the account and, with the same account, stops sync as `.iCloudDataDeleted`: no zone is recreated and nothing is re-queued. The settings zone is created once per account (a persisted flag `forgetZone` resets); an install with session-sync history but no settings-zone flag checks the session zone first, and when it is gone stops sync as above instead of creating anything. The settings push replaces only an older cloud copy, by the local edit time. That time moves only when a setting the user edits changed: each settings change compares a SHA-256 digest of the uploadable settings without the app-written fields (`CloudSettingsRecord.editFingerprint`) with the last one, so a baseline, trial date or launch flag the app writes does not count as an edit; a restore takes the restored copy's edit time. The Back Up button passes `replacingNewerCloudCopy: true`.

No reading from Apple Health or the iPhone's pedometer is uploaded (Guideline 5.1.3(ii)), no figure that gives one back, and not the raw barometer trace; scores and load computed from them are, encrypted, and so are the elevation gain and loss, grade, vertical ascent rate and climb lines worked out from the barometer, which measure the terrain, not the body. Each device reads Health itself. `CloudSessionPayload.uploadable` strips the sleep and vitals snapshots, the sleep window and segments, VO2max and the HealthKit workout list from both the training snapshot and the analysis result's training context, Apple Health's daytime resting heart rate, the nocturnal heart-rate dip computed from it (with the nocturnal median, which stays, it gives the resting heart rate back), and the sleep-segment label in the HRV analysis, the SpO₂ penalty line and flag, the Sleep/Vitals score-row text and `facts`, the age frozen on the score breakdown (its Comeback status travels), Watch and HealthKit heart-rate-recovery samples (a strap's recovery measured from a wrist heart rate at Stop counts as the Watch's), and Apple Watch heart rate decided per value, since a strap workout falls back to the Watch's wrist HR while the strap is silent: the heart rate on workout rows filled from Apple Health (`WorkoutMetadata.healthKitHROffsets`, every row of an Apple Watch–sourced workout), the α1 crossing heart rate read off such a row, a lap spanning one, split heart rate on Apple Watch–sourced workouts, and the AI snapshot's current and peak heart rate unless it records a strap as their source (`CloudSessionPayload.contextWithoutWatchHeartRate`); a workout distance Apple Health supplied (`WorkoutDistanceSource.appleHealth`: Health's passive walking and running distance, or one measured along an Apple Watch workout's route, put on a workout rebuilt after a crash) is left out, its source travels, and so is the analysis's stride length and grade-adjusted pace measured from it; a route read from an Apple Watch workout's HealthKit route for a crash recovery (`WorkoutMetadata.routeFromAppleHealth`, set by `WorkoutRecoveryService.markAppleHealthReadings` and kept through later rebuilds) is left out with its fix times, segment starts and the splits measured along it, the elevation gain and loss measured along it when no barometer reading was kept (`elevationFromAppleHealth`), and the analysis's fastest and slowest split paces, vertical ascent rate and the how-you-did line that quotes the climb, while the marks travel; what the motion sensor read is left out as it is for DeepSeek and Gemini (`CloudSessionPayload.withoutAppleHealthOrMotionReadings`, `HealthDataShaping.withoutMotionReadings`): the AI snapshot's step count and cadence, every row's cadence, the AI snapshot's heart-rate drift and aerobic decoupling at Stop when a row may carry the Watch's heart rate or the pedometer's pace (`HealthDataShaping.trendContextKeys`, put back from this device's copy on pull), the distance, pace and METs of each row the pedometer may have measured (`WorkoutMetadata.pedometerRows`) and the AI snapshot's METs with its pace, the raw barometer trace (its GPS fixes travel, and so does the elevation gain computed from it), and a distance the pedometer may have measured (`distanceMayBeFromPedometer`) with the AI snapshot's distance and paces and the analysis's stride length and grade-adjusted pace; the analysis's zone times, dominant zone and its share are left out when a row's heart rate came from Apple Health; the figures worked out from a profile value Apple Health filled in are left out, not worked out again (`CloudSessionPayload.ProfileFromAppleHealth`, judged by what the workout recorded when it worked them out, `WorkoutMetadata.maxHeartRateFromAppleHealth` and `bodyWeightFromAppleHealth`, set at Stop and on every snapshot rebuild and energy write, `WorkoutMetadata+AppleHealthMarks.swift`; a workout saved without the record has all of them left out): the AI snapshot's max heart rate and the analysis's zone times, dominant zone and its share when the max is set from a birthday Apple Health filled, and the active energy with the analysis's calories and calorie rate when Apple Health filled the body weight or its body-mass history supplied it (`WorkoutEnergyWriteBack`, `BodyWeightInEffect.SavedWeight`), or when a row's METs may be banded from the pedometer's pace (hrTSS, the stored METs load `metLoad` and the other load figures travel); the names of the saved routes a workout followed or was estimated along are left out when the route may be Apple Health's (`WorkoutMetadata.recognizedRouteNameMayBeFromAppleHealth`, `extrapolationNameMayBeFromAppleHealth`, unknown on an older workout), and come back from this device's copy on pull; sessions read out of Health whole are never uploaded (`CloudSessionPayload.isHealthKitSourced`). Settings leave out the profile fields filled from Health (`UserSettings.profileFieldsFromHealth`) and the weights the VO2max estimate dated that may be Health's (`VO2SettingsWeight.mayBeFromAppleHealth`), which a restore puts back from this device. On pull, this device's own copies of the stripped fields are kept (`CloudSessionPayload.restoringLocalOnlyFields`), the distance, the Apple Watch route, the rows' cadence, distance and pace, the barometer trace, the zone times and the energy among them only when the pulled copy starts and ends where this device's does (`HRVSession.spansSameTime`): a trim made on another device keeps its marks and comes without them, and a field this device has no copy of stays empty, except the zone times, the AI snapshot's max heart rate and the energy with the analysis's calories and calorie rate, which this device works out again from its own settings and Apple Health as Stop does (`WorkoutProfileFiguresRestore`, queued across launches in `PulledWorkoutFiguresQueue` until this device has a max heart rate or birthday and Apple Health answers; not uploaded again); a pulled copy without a distance source takes this device's only when it also takes this device's distance; the marks of the rows the pedometer measured (`WorkoutMetadata.pedometerOffsets`) travel, and this device's are kept when the pulled copy has none, as are its effort tags and, for the same span, its sensor trace (a build that does not know them drops them); newly pulled sessions re-derive their HealthKit snapshots locally. Records uploaded by older builds are rewritten once without these fields, even while sync is off (`CloudHealthScrubCoordinator`).

**Sync state that cannot be read**: an unreadable `sync_state.json` is moved to `sync_state.unreadable.json` (never written over) and the uploaded set is marked unknown (`CloudKitSyncState.uploadedSetUnknown`). Nothing is pushed in full again: the next whole iCloud listing rebuilds the set (`rebuildUploadedSet`), counting every archived session whose record id the listing returned, one it could not fetch included, except a session queued to upload again, which stays pending so the push still sends it. Until then sync does not read "Up to date". The kept file goes once the rebuilt set is saved.

**Refused records**: a save iCloud refuses (`CloudErrorKind.heldBack`) holds that session on the device until it is edited or the app relaunches, and the push goes on; three in a row (`heldBackInARowThatStopsThePush`) end the push for that sync, since a schema missing from production refuses every record, and the pull's query then settles it (`CloudSchemaFault.containerSchema` pauses sync until the next launch). A refusal of the optional edit or restore time is sent again without it; after two such saves pass this launch (`CloudOptionalFields.refusalsThatDropTheFields`) the fields are left off until a relaunch.

Edits reach devices that already hold the session. An edit (feeling, tags or notes, trim, a picked window) stamps `HRVSession.modifiedAt` in whole seconds, and never earlier than one second after the newest stamp this device has seen on an iCloud copy (`CloudKitSessionFreshness.stamp`), so an edit made after seeing another device's edit counts as later even when the clocks disagree; the stamp travels in the encrypted payload and as a plain `modifiedAt` date field on the record, so a pull compares without downloading every backup. Last writer wins: a pull replaces a held copy only when the iCloud copy is strictly newer (keeping that device's HealthKit snapshots unless the sleep window changed), and an upload that meets a newer iCloud copy leaves it for the pull to import. An unstamped copy counts as older than any stamped one. A rewrite no one asked for (a rescore, a repair) is uploaded without a new stamp, so it never outranks an edit made on another device. A pulled copy's sleep never replaces a sleep the user adjusted on this device unless it was adjusted there too. Two copies stamped in the same second are told apart by the server record's change tag, which each device remembers for every session it saved or imported (`record_versions.json`): a server copy of another version wins the tie in both directions, so every device ends on it. Imported copies are marked uploaded, never queued again. The `modifiedAt` field must be deployed to the production CloudKit schema; until it is, uploads go without it and edits do not propagate. A save the server refuses (`serverRejectedRequest` or `invalidArguments`) that carried `modifiedAt` or `restoredAt` is sent once more without both; if that one goes through, both are left off for the rest of the launch (`CloudOptionalFields`). CloudKit errors are judged by their code and the request that drew them, never by the server's message (`CloudSchemaFault`): a sync query refused with `unknownItem` or `invalidArguments` means the record type or an index is missing, and pauses sync until the next launch.

### Apple Health Export

Writes SDNN and mean HR back to Health as a **windowed SDNN series** (`exportHRV`, or a single summary when the recording is too short; HealthKit has no RMSSD type) and a **heart-rate series** (`exportHeartRateSeries`), and resting HR for overnight readings only, one per night (a later reading of the same night replaces it). A session or workout built from Apple Health data never writes its samples back: its readings are already in Health, and a copy would carry Emuqu as their source. A workout rebuilt from Health exports only the `HKWorkout`, with no samples and no route. Sleep export creates one `HKCategorySample` per stage interval (iOS 16+ values) — plus an overall `inBed` sample — each stamped with `HKMetadataKeyExternalUUID` for idempotent re-writes. Every sample and workout also carries that identity as `HKMetadataKeySyncIdentifier` with a rising `HKMetadataKeySyncVersion`, so HealthKit itself replaces a re-exported object (from this device or another) instead of keeping both. Every metric's re-write saves the new samples before deleting the session's earlier ones that HealthKit did not already replace, and re-writes of the same session run one at a time, each Health call bounded by a timeout (`HealthSampleReplacer`). A workout export finds the session's earlier workouts (by identity, or a copy saved before workouts carried one by its start), saves the new one, then deletes the earlier workouts with their samples and route; active energy is written net of the 1 MET of rest. When Health refuses the read of the earlier workouts because the phone is locked (`errorDatabaseInaccessible`; any other read failure fails the export), the new workout is still saved and the session is noted in `PendingWorkoutReplacements` (UserDefaults `hkPendingWorkoutReplacements`, removed by Delete All My Data); the next foreground backfill (`backfillWorkoutsToHealthKit`) first finds that session's exports and deletes all but the one with the highest sync version, keeping the entry for another try when the read or a delete fails. The export stamp written to the archive afterwards (`healthKitExportedAt`) asks for no iCloud re-upload and leaves `modifiedAt` alone: it travels with the session's next real upload. A trimmed or rebuilt workout is exported again and replaces its copy. Deleting a session forever deletes everything it exported: HRV, heart rate, resting HR, sleep and workouts (`HealthWriteAndObserve.removeExports`). A heart-rate summary exported under another end date is found by searching ±25 h for the session's identity (`summarySearchSpan`). Heart-rate, HRV and sleep saves and deletes are bounded by a 30 s write timeout (`HealthSampleReplacement.writeTimeout`), their reads by shorter ones. Nothing new is written while the setting is off, workouts included: every writer reads `UserSettings.exportsToAppleHealth` or `exportsReading(_:)` when it writes. Toggling the setting on applies to all archived sessions. (Export code lives in `Collection/HealthKitManager+{HRV,HeartRate,Sleep}.swift`, `HealthKitWorkoutExport.swift`, `HealthExportIdentity.swift` and `HealthWriteAndObserve.swift`.)

Reading from Health leaves out the app's own writes: the resting-HR reads (`answeredAppleRestingHR`, `latestQuantitySample`), and the sleep and vitals observers. Those observers are `HealthSampleWatch` queries: an `HKObserverQuery` plus an anchored read from an anchor stored in `UserDefaults` across launches, so samples added while the app was not running arrive on the next launch. One read runs per anchor at a time (`HealthSampleWatch.ReadGate`): a change that fires during a read has that read run once more when it ends, from the anchor it kept, so nothing is delivered twice and an older anchor is never written back. Sleep has background delivery; vitals background delivery is off, and the vitals observer starts at launch with the sleep one. Each vitals delivery, and each time the app becomes active, `VitalsBackfillCoordinator` fills the stored vitals snapshots of the overnight sessions that ended in the last 7 days with the fields Health now holds and the snapshot lacks; it never replaces a stored value or touches the score (ADR 009).

### PDF Reports

**Overnight session report** (`PDFReportGenerator`) — Letter-sized, narrative-first:
- **Page 1**: Metrics summary (HRV hero, readiness gauge, HR stats, overnight stats, sleep analysis, training load, vitals, complete metrics grids, tags/notes)
- **Page 2**: Visualizations (HR chart, Poincaré plot, PSD graph, tachogram, data quality, window info) — only for sessions with raw RR data
- **Page 3+**: Deep-dive section — deep HRV/Sleep/Training/Vitals analytics page(s) plus a separate full-narrative page from `AnalysisSummaryGenerator`. Rendered only for the comprehensive style with deep-dive enabled (`style == .comprehensive && sections.contains(.deepDive)`).

**Workout report** (`WorkoutPDFReport`) — Letter-sized, clinical-style 6–7 page report (6 when the Effort & Terrain page is left out; the executive summary and the splits table each continue onto a further page when they overflow):
- **Page 1**: Executive Summary (physician-language 2–3 paragraph clinical snapshot + metrics grid; may continue on a second page)
- **Page 2**: Autonomic / HRV (α1 explainer and chart, α1 statistics, α1-estimated LT1, HRR 1-min / 2-min)
- **Page 3**: Cardiopulmonary (HR time series, zone distribution, physiology: decoupling, efficiency factor, session RMSSD)
- **Page 4**: Effort & Terrain (MKMapSnapshotter route map + legend) — omitted without GPS or when the map snapshot fails
- **Page 5**: Splits & metrics (paginated)
- **Page 6**: "What This Means" — plain-language bridge (verdict / what's working / what to watch / tomorrow) via `drawWhatThisMeansPage`
- **Page 7**: Methodology & Citations

Each chart is downsampled to at most `maxPDFPoints` = 250 points for fast rendering. Average pace and calories use moving time (`WorkoutMetadata.movingSeconds(wallClockDuration:)`: the last per-second sample's offset, else wall clock less pauses), and the splits are re-bucketed from the per-second samples on the pause-excluded clock (`splitsFromSamples`), falling back to the stored splits.

### Export files

CSV, GPX, TCX, the report PDF (`writeReport`), the log export and the crash export are written through `ExportFile` (`Emuqu/Sources/Export/ExportFile.swift`): one folder, `tmp/Exports`, with complete file protection; each export replaces its own earlier copies; a file handed to the share sheet is deleted when the sheet closes, whether the user shared or cancelled (`presentFileShareSheet`, used by `FileShareButton`); the workout summary's GPX, CSV and TCX are built in memory (`ExportFile.Pending`) and written only on tap; and `EmuquApp.init` empties the folder at launch, the backstop for a sheet the app was closed under. A workout's GPX and TCX track points carry the times its fixes were taken (`WorkoutMetadata.gpsFixTimes`, stored since this was added); for a workout recorded before then, the times are spread evenly over the session and the file's description says so. `WorkoutPDFReport.generate` and `HolisticDailyReport.generate` apply complete protection to their files. A report made on the Reports screen is the exception to deletion on close: it is written to the folder (`ExportFile.reportURL`), kept for the run so its page can reuse it, given `completeUntilFirstUserAuthentication` (`ExportFile.protectReport`), and removed by the launch sweep.

---

## Localization & Translation

### Static Localization

All fixed UI labels, button text, and settings strings use `Localizable.xcstrings` with `String(localized:bundle:)` and `LocalizedStringKey`. 17 languages are supported.

### Runtime-Assembled Text

Analysis summaries, score explanations and readiness copy are assembled at runtime from metrics, one full catalogue sentence per case, with numbers passed as format arguments in the app locale. Nothing is machine-translated at runtime, so every sentence a user reads has a reviewed translation. `NarrativeLanguage` supplies the bundle and locale; `NarrativeLanguage.english { }` builds the English version the assistant receives.

### LanguageManager

Singleton that manages live language switching:
- Updates `locale` and `bundle` for SwiftUI environment and `String(localized:)` calls
- Resets cached date formatters on language change
- Posts `languageDidChangeNotification` (the morning notification scheduler reschedules on it)

---

## In-App Purchase

`StoreKitManager` manages two ways in via StoreKit 2: a non-consumable
lifetime purchase (`com.chrissharp.flowrecovery.lifetime`, a one-time
purchase) and a monthly auto-renewable subscription
(`com.chrissharp.flowrecovery.monthly`) whose introductory offer is one free
month:
- Listens for `Transaction.updates` (refunds, family sharing, Ask to Buy) from
  `application(_:didFinishLaunchingWithOptions:)` (`startTransactionListener`),
  before any scene: StoreKit hands unfinished transactions to the listener once,
  right after launch
- Verifies transactions and checks `Transaction.currentEntitlements`
- `PaywallView` presents as a mandatory gate or optional settings view
- Debug builds support a persisted bypass flag

**Switched on** (`StoreKitManager.paywallEnabled = true`). These routes sit
in front of the gate:

| Route | Source | Lifetime |
|---|---|---|
| Lifetime unlock | `Transaction.currentEntitlements` | permanent |
| Monthly subscription | `Transaction.currentEntitlements`, its free month and Apple's billing grace period included | while it renews |
| Grandfathered beta tester | `EntitlementAnchor.isBetaTester`, on an install verified as production | permanent, follows the Apple ID |
| Developer install | `isDeveloperInstall` (DEBUG, or an `AppTransaction` verified as Xcode) | while that build is installed |
| Earlier free trial | `TrialPolicy`, 30 days from a start an earlier build recorded | until it runs out |

### The monthly subscription's free month replaces the $0 trial

StoreKit attaches a free trial that charges at its end only to an
auto-renewable subscription. The monthly product's introductory offer is one
free month: the person agrees to the subscription when the month starts, and
the App Store charges the monthly price at its end unless they cancel. The
App Store grants the offer once per subscription group, so an Apple ID that
has subscribed before is offered the plain subscription
(`PaywallGatePolicy.offersFreeMonth`). The terms beside the subscribe button
state the free month where it applies, the price after it, and the renewal
(Guideline 3.1.2), and wait for the store price and the eligibility answer,
as the button does. The paywall says "per month", so a product whose period
is not one month is not offered (`PaywallGatePolicy.isMonthly`).

A subscription is cached like the purchase, as the expiry StoreKit last
confirmed (`storekit.lastKnownSubscriptionExpiry`), read against the anchor's
high-water mark: the launch gate runs before the first sweep, and an
inconclusive sweep keeps it. The cache holds for
`PaywallGatePolicy.renewalHold` (3 days) past that expiry, so the first
launch after a renewal does not flash the paywall before the sweep brings
the new period in. A sweep that finds the period ended on the device still
holds it for that window while the transaction's subscription status says it
will renew: a phone offline when the period ended has the old transaction and
not the renewal. A cancelled subscription is not held. In Apple's billing
grace period the transaction's expiry has passed while `currentEntitlements`
still grants it, so the sweep caches it as of now. Every expiry is compared
against the anchor's high-water mark, so winding the clock back does not
reopen an ended period.

Earlier builds offered a 30-day trial as a $0 non-consumable
(`com.chrissharp.flowrecovery.trial30day`), the route Guideline 3.1.1 gives a
paid-unlock app. It is no longer sold. A trial an Apple ID already started
keeps running: every entitlement sweep records the trial product's
`purchaseDate` in the anchor, so the App Store's copy of the clock backs it on
any device, and `TrialPolicy` decides whether the 30 days are running.
`PaywallGatePolicy.reminderWindowDays` keeps its daily reminder out of all but
the last week.

The paywall offers the subscription and the lifetime unlock to anyone with
neither; a subscriber is offered the lifetime unlock and Manage Subscription;
a lifetime buyer is offered nothing (`PaywallGatePolicy.offer`).

App Review runs on a sandbox receipt and meets the customer's paywall after
onboarding. Both products are also reached from **More → Purchase** and
**Settings → Purchase**, to anyone who has not bought the lifetime unlock. A
grandfathered beta tester or developer install sees "Full access is already
active on this device." above both offers.

### `EntitlementAnchor`

The beta cohort is closed, so the anchor infers a tester from history as well
as from a receipt: at the first launch that has not yet checked, a store build
that finds archived sessions on the device records the user as a beta tester
(`evaluatedHistory`). A fresh App Store install has no sessions at that
moment, and the check's timestamp is stored so a new user's trial-period
recordings never count later. Sandbox builds (TestFlight, App Review) take
the same one-time look, and a sandbox receipt anchors nothing. The anchor
grants access only on an install whose `AppTransaction` Apple has verified
as production (`isGrandfatheredBetaTester`), so a sandbox install meets the
customer's paywall whatever the anchor says. The timestamp is stored as
`storeHistoryCheckedAt`; the older `historyCheckedAt`, which earlier
TestFlight builds wrote, is ignored so a tester whose phone was empty when an
old beta looked is looked at again on the store build.


`Emuqu/Sources/Services/EntitlementAnchor.swift` durably stores the two facts that
must outlive an app deletion — whether this Apple ID was ever a TestFlight
beta tester, and when the trial began. The trial start that counts is the
App Store's (`storeTrialStartDate`, the purchase date of the free-trial
transaction) when known; a start an earlier build kept on the device
(`deviceTrialStartDate`) counts only until then. Two tiers, written on every change
and merged monotonically on every read:

1. **UserDefaults** — synchronous, for the launch critical path. Cache only.
2. **Keychain**, `kSecAttrSynchronizable` — survives app deletion and
   replicates across the user's devices through iCloud Keychain. This is the
   authoritative tier, and it needs no new entitlement (which is why it is
   used in preference to `NSUbiquitousKeyValueStore`, whose
   `ubiquity-kvstore-identifier` entitlement would force the provisioning
   profile to be regenerated).

`EntitlementAnchor.update(wallClock:_:)` writes those two (`saveToDefaults`,
`saveToKeychain`) and `resolve(wallClock:)` merges them — **that is the whole of
what this type owns.**

A third copy of `trialStartDate` exists and is deliberately *outside* the
anchor: **`UserSettings.trialStartDate`**, which already round-trips through
`CloudKitSettingsSync`. StoreKitManager records the App Store's start in the
anchor first (`recordStoreTrialStart`), and `SettingsManager.adoptTrialStart(_:)`
then mirrors the anchor's start into settings. Every reader of the trial clock
falls back to the settings copy when the anchor has no start. A cloud restore
(`SettingsManager.restoreFromJSON`) reads it back: the restored start is
adopted into the anchor as a device start, which can only move it earlier. It backstops the trial date for a user who has iCloud
Keychain switched off. Do not remove that mirror on the assumption the anchor
covers it — the anchor does not write settings.

Merge rules make the guarantees: beta status ORs (never revoked by a tier
that has not heard of it), the device trial start takes the EARLIEST value (a
reinstall resumes the original clock instead of granting a fresh 30 days), the
App Store's trial start takes the LATER value (the tiers differ only after the
device switched Apple IDs, and every entitlement sweep writes the signed-in
Apple ID's date again), and
a high-water mark takes the LATEST wall-clock time ever observed (so winding
the device clock back does not extend the trial).

---

## AI Assistant

The `Sources/Assistant/` module is a self-contained, provider-agnostic chat +
voice assistant ("Flo") that surfaces every metric the app produces in natural
language, via tool-use over a typed Fact Catalog, across six providers (Apple
Intelligence on-device + Anthropic / OpenAI / Gemini / Grok / DeepSeek).

**This section is deliberately short — the AI module owns its own authoritative
docs.** For the full spec — turn lifecycle, provider matrix, tiered routing,
fact/tool system, cache-aware system prompt, voice subsystem, safety gates —
see [`FLO_ARCHITECTURE.md`](FLO_ARCHITECTURE.md). For the
fact-catalog contents, the tool-use data path, and voice field-notes see
[`VOICE_AND_TOOL_USE.md`](VOICE_AND_TOOL_USE.md). **Do not restate their
internals here.** AI mechanics live in FLO/VOICE; only the *fitness-app
integration seam* lives here.

**Naming.** The chat tab is **Flo** (`MainTabView.Tab.coach`); the audible
mid-workout trigger voice is **Coach** (`WorkoutVoiceCoach`); the auto-generated
email is a **Flo Report**. One model picker, one history surface; the
`AssistantSubsystem` enum drives bubble badges and the voice self-announcement
("Flo here." / "Coach here.").

### Fitness-app integration seam (owned here, not in FLO)

The points where the generic AI module plugs into *this* app — documented in one
place, here:

- **Workout fact sheet (`AssistantContext.compactRender()`).** What the chat AI
  sees for each of the last 14 workouts: date · sport · duration · distance ·
  pace · avgHR · maxHR · TRIMP · hrTSS · decoupling % · METs · kcal · elevation,
  plus 7-day and 30-day rollups. `avgHR` falls back to averaging
  `workoutMetadata.samples.heartRate` when `HRVSession.meanHR` is nil (workout
  sessions skip the HRV pipeline that populates `meanHR`).
- **`AnalysisSummaryCache`** — written by `MorningResultsViewModel` and by
  `ContextBuilder` when it generates a summary the cache didn't have; entries are
  keyed by session and a fingerprint, so an edited session misses. Read by the
  context builder and `CitationQuickView`.
- **`AssistantInbox`** (reached as `dependencies.assistant.assistantInbox`) — `@MainActor @Observable` with
  `pendingDraft` / `openRequestToken`; drives the Dashboard ✨ "Ask Flo" menu and
  the History long-press "Ask Flo about this session" handoff into the chat tab.
- **`flowrecovery://session/<uuid>` citations** — date mentions in model replies
  auto-resolve to archive sessions via `AssistantCitationResolver`; tapping opens
  `CitationQuickView`.
- **Live-workout voice context** — `WorkoutAIContext.asFactSheet()` (distinct
  from the chat-side `compactRender()`) feeds the mid-workout **Coach** voice with
  GPS / road / heading / grade / weather / route-topology per tick. Full detail
  under [Fitness Tab — Workout Subsystem](#fitness-tab--workout-subsystem) and
  [Navigation & Location Subsystems](#navigation--location-subsystems).

**Privacy (summary).** Apple Intelligence runs fully on-device (no network).
Cloud providers (Anthropic, OpenAI, Google, xAI, DeepSeek; the user's own key,
after a consent sheet) receive the chat with the summary of its older turns,
the tool results the model asks for, and, attached automatically:
- in every system prompt, the current time and time zone, units and region,
  the features switched off, the training-load block (ATL, CTL, TSB, ACWR and
  today's recovery score), during a workout its sport, start time and strap
  state, the corrections `MetricsVerifier` made to earlier replies, and the
  user-facts block (`UserFactsStore.systemPromptBlock(for:)`: the things the user
  asked Flo to remember or kept from auto-remember's suggestions, then,
  labelled as unconfirmed background, any fact stored as inferred);
- the live-state block (`AssistantContext.renderLiveStateForCloud()`) on every
  cloud tool round: the latest session's recovery score and tier, RMSSD, SDNN,
  mean HR, overnight HR nadir and mean, sleep duration and efficiency, and its
  score note; Emuqu's analysis of it (probable causes, findings, steps and
  trend); the previous session's score, RMSSD and mean HR; and, during a live
  workout, the user's location (street to country, heading, speed, altitude,
  GPS accuracy and the fix's age);
- without the user asking, the coach's AI-worded interval calls during a
  workout, with `WorkoutAIContext.asFactSheet()` (heart rate, α1, pace,
  cadence, power, GPS coordinates and address, weather, readiness and
  training load), and its heart-rate recovery line after a workout.

DeepSeek and Gemini (`ProviderDataUse.mayTrainModels`: DeepSeek's policy
trains on input, and the app cannot tell a paid Gemini key from a free one)
get none of that read from Apple Health or the iPhone's pedometer: every
input is shaped for the provider's `HealthDataSharing` where it is read
(`FactArchive`, `FactServices`, `LiveWorkoutFeed`,
`AssistantContextSource.currentContext(sharing:)`), so their live state,
tool results, summary, corrections and coach lines carry no sleep, vitals,
Apple Watch heart rate, HealthKit VO2max, Apple Health workouts, steps,
cadence or profile value filled from Apple Health, no distance, pace or
METs the iPhone pedometer measured, saved (`WorkoutDistanceSource`,
`WorkoutMetadata.distanceMayBeFromPedometer`, and per row
`WorkoutMetadata.pedometerOffsets`, kept in the crash backup too; a
workout saved before its rows were marked, of a sport the pedometer
counts, has every row's distance and pace and its stored pace at Stop
left out, `WorkoutMetadata.pedometerRows`) or live while a workout
records (`LiveDistanceSources`, carried on the live snapshot, its rows and
the coach's fact sheet), no route an Apple Watch workout supplied to a
crash recovery (`WorkoutMetadata.routeFromAppleHealth`), nor a saved route
made from one or saved before where it came from was kept
(`SavedRoute.mayBeFromAppleHealth`: left out of the route tools, which
answer that such a route is not shared rather than that none has its name,
and of the live route, climbs, turn-by-turn steps and the destination's
name in a directions question when a workout follows it,
`Route.fromAppleHealth`), no max heart rate, zones or
threshold worked out from an age Apple Health filled in, live
(`LiveHeartRateProfile`) or stored (a saved workout's zone times and max
heart rate are binned again at the max from the settings without it, and
its active energy worked out again at their weight,
`HealthDataShaping.withProfileFigures`; a workout saved without recording
whether they rested on Apple Health has them left out), no name of a
saved route that may be Apple Health's kept on a saved workout
(`WorkoutMetadata.recognizedRouteNameMayBeFromAppleHealth`), no heart-rate drift, slope,
aerobic decoupling or minutes until fade worked out from Apple Watch or
pedometer rows (live, worked out again from the rows they may see,
`LiveHeartRateTrends`; stored, left out, `HealthDataShaping`), no coach
cue or threshold breach count built from a reading Apple Health or the
motion sensor supplied when it fired (`LiveReading`,
`LiveCoachCue.sharedWithoutAppleHealth`), no sport averages, race
predictions or past passes from Apple Health workouts, Apple Watch routes
or pedometer rows (`LiveHistoryFigures`), and no reply, memory fact, note or
summary another provider wrote with them (`TurnSensitivity.appleHealth`; a
memory add that pushes one out says only how many were replaced;
DeepSeek and Gemini keep a summary of their own, `ConversationSummaries`). They keep
what Emuqu measured (strap beats, HRV, GPS) and computed (scores, load,
readiness, and the elevation gain, grade and climbs worked out from the
barometer, which measure the terrain), the line `CloudSessionPayload`
draws for iCloud; the raw barometer trace stays back.

Providers without tool support get a compact render of the whole context
(`compactRender()`) instead. The archive itself stays behind tools. API keys
live in the iOS Keychain, never in UserDefaults/JSON, never iCloud-synced.
Dictation is on-device (`requiresOnDeviceRecognition = true`); voice
conversation uses on-device recognition when the device supports it and
Apple's server recognition otherwise. Full treatment in
[`FLO_ARCHITECTURE.md`](FLO_ARCHITECTURE.md) and the [README Privacy section](../README.md#privacy).

---

## Navigation & Location Subsystems

Three services + one coordinator make up the location/navigation
stack. Each has a different accuracy / power / lifecycle profile —
multiple `CLLocationManager` instances per app is supported by Apple
and the underlying GPS hardware stream is shared (no extra battery
cost from "more managers"; cost is the highest accuracy any of them
requests).

### `WorkoutLocationManager`
`kCLLocationAccuracyBest` (not the navigation level Apple meant for external power), `location` background mode.
Active during a recording workout. Owns the `CLAltimeter` for
barometric elevation. **Lazy-initialised** on first access, so the
recorder's `init()` does not pay the 2–3 s `CLLocationManager` +
`CMAltimeter` setup cost synchronously on `@MainActor`. First access
is `start()` for GPS sports, by which point the user has explicitly
committed to a workout. Pause, resume, stop, finalize and the per-tick
reads go through `WorkoutRecorder.startedLocation`, which never builds
the stack, so an indoor workout never creates `CLLocationManager` or
`CMAltimeter`.

### `BreadcrumbRecorder`
`kCLLocationAccuracyNearestTenMeters` with a 10 m `distanceFilter`
(plus a 25 m / 30 s commit gate for the trail). Active while Get Me
Back mode is engaged (independent of workouts). Heading via
`startUpdatingHeading()` for the compass arrow. Atomic JSON write to
`Breadcrumbs/active.json` in the App Group container on every commit
— survives crash, kill, day rollover.

### `BreadcrumbStore`
File-backed persistence:
- `Breadcrumbs/active.json` — engaged trail (one at a time).
- `Breadcrumbs/archive.json` — newest-first list of completed trails
  (50-trail retention cap).

`archive(_:)` appends, evicting the oldest past the cap. `archiveActive()`
moves active → archive (the GetMeBackView "End and save" action).
`clear()` is the explicit-delete path (the "Discard" action +
sleep-prompt). One-shot migration from the v1 single-file layout
(`trail.json`) is automatic on first read.

**Auto-archiving of workouts.** `WorkoutRecorder.finalizeSession`
(when sport.usesGPS) calls `archiveWorkoutTrackAsBreadcrumbTrail`
which decimates the workout's track to 25 m / 30 s (matches the live
recorder's resolution) and appends it to the archive labelled "Run on
Apr 29, 8:13 AM", marked as a workout track with the workout's session
id. Deleting that workout forever from the Trash removes it
(`removeTrails(ofSession:)`); tracks filed before trails carried a
session id stay. The AI's `breadcrumb.recent` lists these, so it can
tell the user where any recent workout started (where they parked)
without their having engaged Get Me Back. `directions.routeTo origin`
routes only to the ACTIVE trail's start, never an archived one.

### `AmbientLocationService`
`kCLLocationAccuracyHundredMeters`, 50 m `distanceFilter`,
foreground-only. Started/stopped on `scenePhase` transitions. Pure
cache-keeper for the AI's location tools — when the user asks "where
am I", the tool reads `cachedLocation()` / `cachedResolvedAddress()`
instantly (no 30 s cold-fetch).

Both `WorkoutLocationManager` and `BreadcrumbRecorder` forward their
fixes to `AmbientLocationService.record(_:)` so the cache stays warm
during a backgrounded workout-with-screen-locked (the realistic
scenario the AI was failing in: phone locked, audiobook in earbuds,
workout running, voice query times out because the foreground-only
ambient service was stopped). The push is what makes the cache fresh
in those cases.

Thread-safe (NSLock-guarded `_latestLocation`); AI fact actions read
off the main actor.

### `RoadGeocodingService`
Two-stage lookup, throttled to 15 m / 60 s (whichever first). 15 m and not 25 m because at a
fast walk 25 m is ~10 s, and at a corner crossing the cached previous road still won a query
long enough to answer with the wrong street name.
Stage 1 — the current road from an `MKLocalSearch` over the map tiles
around the fix (`resolveCurrentRoadFromMapTiles`); when the tiles index no
road there, or that search fails, `CLGeocoder.reverseGeocodeLocation` (5 s
timeout) for the road / locality / admin / country / countryCode. Published
immediately so the AI sees the road name without waiting on stage 2; a lookup
cancelled by `reset()` publishes nothing. Stage 2 —
`MKLocalSearch` for the **nearest cross street** in a 200 m
bounding box, filtered against the current road via a suffix-
stripping `normalizeStreetName` helper (so "Elm St" doesn't
match "Elm Street North"). Upgrades the cached `RoadContext`
with `nearestCrossStreet` + computed `nearestIntersection` =
"Elm St & 1st Ave".

Aggressive backoff after 8 consecutive failures → 30 s recovery
retry (so a temporary network glitch doesn't kill road context for
the whole workout).

### `ActiveRouteSession`
Continuous turn-by-turn for the AI's `directions.routeTo` tool.
Holds an `MKRoute` + sticky step index in memory. `currentStep(for:)`
walks forward from the sticky index (never back, so GPS jitter can't
bounce the user backwards through the route), returns the upcoming
instruction + distance to the next turn + total remaining + an
`arrived` flag (true within 25 m of destination). The voice coach's
per-tick call is the one that moves the index; assistant reads
(`location.situation`, `directions.next_step`) use `peekStep(for:)`,
which answers for a fix without moving it, so a stale or coarse fix
can't skip the coach past a turn.

Offline-once-engaged: the `MKDirections.calculate()` round-trip happens
once when `directions.routeTo` engages a route; subsequent
`directions.next_step` queries are <10 ms with no network.

### `AudioSessionCoordinator`
Single owner of `AVAudioSession.setCategory` calls. Four claimants
declare INTENT through it:
- `VoiceConversationController.claim(.voice, mode: .voiceRecord)`
- `SpeechInputManager.claim(.dictation, mode: .voiceRecord)`
- `BreathingAudioManager.claim(.breathingGuide, mode: .playback)` (the only one that ducks other audio); it activates the session through `BackgroundAudioManager.activateForClaimant`, on the cue transition queue
- `BackgroundAudioManager.claim(.workoutCue, mode: .playback)` — every spoken
  workout cue (the "<sport> started" announcement and each `WorkoutVoiceCoach`
  line, including the lines the voice conversation speaks for the coach through
  `CoachCueSpeech`), held from `activateCue()` until the last held cue's
  `endCue(_:)`

Coordinator picks the strict-superset category — when voice is
active, a workout cue's claim is satisfied by voice's `.playAndRecord`
session, so a cue spoken mid-chat never resets the mic. The
"skip if already-applied" rule makes a redundant claim a no-op. A
`setCategory` that throws is logged and the claims are applied again once,
a second later (`scheduleRetry`); a second failure is only logged.

The coordinator never activates or deactivates the session; each claimant
does, and deactivates only when `hasActiveClaims()` is false after its own
release — deactivating under a live voice chat or dictation would kill the
mic. The session is active only while something is audible: a spoken cue, a
voice chat or dictation the user started, or the breathing voice guide while
it is on. Launch touches no audio.

`BackgroundAudioManager` runs every cue transition (claim, activate, release,
deactivate) in order on one serial queue. `activateCue()` runs the claim and
activation on that queue and resumes its caller once the session is up, so no
caller thread waits on `setActive`; the start cue and the coach lines
(`CoachCueSpeech`) use it. It returns a `CueToken`;
`CueAudioSessionReleaser` pairs it with the utterance and ends exactly that
token from the synthesizer's finish or cancel callback, so a late callback for
an earlier utterance can't release a later cue. When the last held cue ends,
it releases `.workoutCue` and deactivates (`.notifyOthersOnDeactivation`)
unless another claimant holds the session. An audio interruption ends every
held cue through the same path and nothing resumes. At workout stop the
session is deactivated if no cue is speaking and no other claimant holds it;
a cue still speaking deactivates it when it finishes.

---

## Dependency Injection

**One protocol, one container, and they do different jobs.**

`Sources/Protocols/` holds a single protocol — `HealthKitServiceProtocol` — and its purpose is
test isolation: it is what `MockHealthKitService` conforms to so the analysis and view-model
tests can run without a health store. Protocols for the BLE manager, the session repository and
the analysis pipeline were considered and are deliberately absent: nothing ever wired a mock
into them, so they would have been indirection with no consumer.

`AppDependencies` (`Emuqu/Sources/Utilities/AppDependencies.swift`, with one file per service group, e.g. `CollectionServices.swift`) is the composition root, reached
as `AppDependencies.current.{app,storage,collection,analysis,location,services,providers,assistant}`.
Each accessor returns the substitute on the container's `overrides`, if one is set, and otherwise
the production object, built on first use. `current` has no setter: a test puts a container with
substitutes in force with `AppDependencies.install(_:)` and ends the returned scope afterwards,
which restores the container before it. The models, storage, analysis, launch work
(`AppLaunchTasks.swift`), data purge, saved-session reanalysis, assistant fact namespaces, chat view model,
assistant context builder, AI providers and system prompt, voice conversation, live
workout recorder and the recording collector's parts read no container: each is handed exactly the services it uses (`launchServices`,
`purgeStores`, `makeSessionReanalysis`, `FactServices`, `WorkoutServices`, `ChatServices`, `ContextServices`, `VoiceServices`, `AIProviderServices`, `PromptServices`, `CollectorServices`), and
`scripts/check_explicit_dependencies.sh` keeps `AppDependencies.current` out of those files and
`install` out of app code. Views read it through
`@Environment(\.dependencies)`, classes through an `init` parameter defaulting to `.current`, and
static helpers and `EmuquApp` through `AppDependencies.current`. `.shared` is read only in this
file, in `SharedInstances.swift` beside it (the services whose construction names
other services) and in the Watch target's root, `WatchDependencies`, which
`scripts/check_no_shared_outside_root.sh` enforces. The reasoning, and why the app is one target,
is [ADR 007](adr/007-single-target-composition-root.md).

### Where network code lives

HTTP requests are sent from two places only. The AI providers in `Assistant/Providers/` stream
through their own `URLSession`. Every other web API (Overpass, MET Norway, Tavily and Anthropic's web search, OpenTopoData)
has its client in `Services/`, and each client sends through an `HTTPTransport`
(`Emuqu/Sources/Services/HTTPTransport.swift`) it is given: `HTTPTransport.live` in the app, a stub in tests, so
a test drives the client's real request building and reply parsing without the network. Code in
the other layers reaches a web API only through one of those clients.

`RRCollector` additionally exposes a designated initializer taking all of its dependencies as
parameters (`BackgroundAudioManager`, `SettingsManager`, `SessionArchive`, plus the
protocol-typed HealthKit service). `RRCollector.makeDefault(dependencies:)` is the production wiring and
binds the container's `CollectorBox`, which the assistant's context and device facts and Delete All
My Data read; `init(dependencies:)` builds a collector over a given container for tests and previews.

### RRCollector decomposition (sub-objects + SwiftUI observation)

The earlier "god object" `RRCollector` was decomposed into focused
`@MainActor` `@Observable` sub-objects:

- `ArchiveSignal` — publishes `archiveVersion` for views that re-fetch
  on archive mutation
- `DeviceStatus` — publishes connection / battery / firmware / strap
  identity for the Record tab and Connection panels
- `SessionState` — the live recording state machine
- `StreamingLifecycle` — BLE streaming start / stop / reconnect
  bookkeeping
- `MorningCoordination` — morning-window detection, score reveal
  state, organized-recovery selection

All live state lives in the sub-objects; the parent `RRCollector`
itself holds no observable state of its own.

**Saved-session reanalysis is not the collector's.** The composition root
(`Emuqu/Sources/Utilities/AppDependencies+Reanalysis.swift`) builds one
`SessionReanalysisCoordinator` around one `ReanalysisService`, from explicit
parts: the archive, HealthKit, the training-metrics cache, iCloud sync, and a
`SessionScoringContext` (settings, `BaselineTracker`, the training load as of
a session's day) and `ArchiveSignal` it also hands to the collector built by
`RRCollector.makeDefault()`. None of the service's providers or callbacks
reaches the collector. Reanalyze, the bulk passes (reanalyze all, retro-apply
sleep, repair training snapshots), the one-shot session-data migrations and
the rescore, CloudKit-backfill and HealthKit-sleep listeners are the
coordinator's; manual windows, sleep-boundary edits and segment unlinks call
the service (`dependencies.collection.reanalysisService`). After a rescore or
sleep refresh the coordinator hands the rewritten copy to `adoptRewrite`, a
main-actor closure the composition root points at the app collector
(`SessionReanalysisParts.adoptRewrite`), which takes it onto its review card
when the card holds the same night; the call is synchronous, so the card
holds the copy before the archive signal is bumped. `EmuquApp` builds the coordinator at launch so its listeners are
installed before anything they answer can arrive. Views observe the sub-object
they need (`@Environment(DeviceStatus.self)`); under `@Observable`, nested
observation flows automatically.

**Observation framework, everywhere.** Every
observable type in the app is `@Observable`; there are no `ObservableObject`
conformers, no `@Published` properties and no `objectWillChange` sends, and
the `.ci/legacy_observable_object_budget.txt` ratchet sits at zero. Code
that reacts to a property change (the collector's device-status proxies, the
HealthKit version counters, the voice controller's streaming observers, the
workout recorder's strap and heart-rate subscriptions) uses self-re-arming
observation loops built on `withObservationTracking`; the helper is
`ObservationLoop` in `Emuqu/Sources/Utilities/ObservationLoop.swift`, and it
delivers on the main actor after the mutation. Plumbing that must not be
tracked (timers, tasks, notification tokens, BLE characteristics, audio
engines) is marked `@ObservationIgnored`.

**Swift 6 language mode, `complete` strict concurrency.** Every build
configuration compiles in Swift 6 mode, and the app and the watch app build
with warnings as errors, so an
isolation hazard is a compile error, not a diagnostic to budget. The patterns
the tree uses, in the order you will meet them:

- *Main-actor stores with a nonisolated snapshot.* `SettingsManager`,
  `UserFactsStore` and `DebugLogger` are `@MainActor`; each mirrors the
  state that background code needs into an `OSAllocatedUnfairLock` and
  exposes it as a `nonisolated` read (`settingsSnapshot`, `factsSnapshot`,
  the pending log lines). Views observe the actor-isolated property; analysis,
  export and assistant code read the snapshot. The `shared` instances are
  `nonisolated static let` with `nonisolated` initialisers so the composition
  root can hand them out from any isolation.
- *Analysis types are `Sendable`.* `HRVAnalysisPipeline`, `WindowSelector`,
  `ArtifactDetector`, `SleepBoundaryResolver` and the fact-resolver registry
  are immutable after construction; the two side channels that were not
  (the selector's organized zones, the registry's per-turn call counts) sit
  behind locks. Fact-catalog closures are `@Sendable`, so a namespace can be
  resolved from any task.
- *SDK objects that are thread-safe but undeclared.* The Polar SDK object is
  wrapped once in `StrapAPI` (`@unchecked Sendable`, the file is allowlisted)
  and the SDK's entry values never cross isolation: list-then-remove and
  list-then-fetch run as single `nonisolated` steps and return plain values.
- *Payloads across framework callbacks.* WatchConnectivity dictionaries cross
  to the main actor as property-list `Data`; audio-session notifications cross
  as the primitive values the handler needs; a CoreMotion result is reduced to
  a `Sendable` struct inside the callback. The overnight-chart statistics are
  computed by `OvernightStatsComputer`, a `Sendable` value that a detached task
  can own without capturing the view.
- *The theme palette is main-actor.* The members of `AppTheme` that read user
  settings are `@MainActor`, and so is every helper that builds a `Color` from
  them, which is what the compiler needs to prove no palette read races a
  settings write.

The remaining `@unchecked Sendable` / `nonisolated(unsafe)` annotations are
listed by file in `scripts/check_unchecked_sendable.sh`; each names the queue
or lock that owns its state.

## Home-screen widget

The app has no home-screen widget, Lock Screen accessory or Live Activity, and
nothing writes widget data to the App Group `UserDefaults`.

A user who ran an earlier build can still have `widget.*` keys (health-derived
scores) in the App Group suite. Delete All My Data removes them with every other
preference it does not keep: its preferences sweep
(`DataPurgeService.sweepAllDefaults`) deletes each stored key not on the keep
list, and no `widget.*` key is on it.

The App Group entitlement stays — the archive, raw-RR backups, conversation
store, user facts and unit preferences all live in that container.

---

## Apple Watch app

The Watch companion (`EmuquWatch Watch App/`) is embedded in the iOS build:
the iOS app depends on and embeds the `Watch App` target directly. See `project.pbxproj` (the iOS app
target's build phases).

**Design: phone-mirror + wrist controls.** The iPhone owns the Polar strap and
the canonical workout record; the Watch mirrors live HR/stats relayed over
`WatchConnectivity` (`WatchConnectivityBridge.swift` on the phone,
`WatchSessionManager.swift` on the wrist) and offers start/stop/pause controls.
Files: `WatchApp.swift` (entry, and `WatchAppDelegate`, which owns the
`WatchWorkoutManager`), `WatchLiveView.swift` (UI),
`WatchWorkoutManager.swift` (HKWorkoutSession keep-alive),
`WatchStrapConnector.swift` (direct CoreBluetooth HR client, retained for the
opt-in wrist-strap path). The session manager, workout manager and strap
connector are `@Observable`; the views read them as plain properties and the
connector through `@Environment(WatchStrapConnector.self)`.

- **Workout start.** For every workout it starts, the iPhone opens the Watch app
  with `HKHealthStore.startWatchApp(toHandle:)` (`WatchWorkoutLaunch`, skipped
  without an activated session to a paired Watch that has Emuqu installed), and
  watchOS hands the configuration to `WatchAppDelegate.handle(_:)`, which wires
  the managers and starts the session, whether or not the Watch app was open.
  The live state's `isRecording` and, in legacy mode, the `startWorkout` message
  reach the same idempotent `WatchWorkoutManager.start`, so the Watch runs one
  session. The sport → activity and location table is
  `WatchMessageDecoding.workoutActivityAndLocation` on the Watch and
  `WatchWorkoutLaunch.activityAndLocation` on the iPhone (the iPhone target does
  not compile the Watch file); `WatchWorkoutLaunchTests` holds them equal. A
  session started by `handle(_:)` waits for the iPhone's recording state to
  confirm it: a not-recording report stops it, as for a recovered session.
- **Session teardown.** In Apple's order: `stopActivity(with:)`; once the session
  reports `.stopped`, the builder's `endCollection(withEnd:)`, then
  `discardWorkout()` (the iPhone owns the saved workout) and `end()`. A session
  watchOS stops on its own (another workout app took over) goes through the same
  steps; one that never reported running is discarded and ended at once.
- **Always-on display.** With the wrist down (`isLuminanceReduced`), the live
  metrics' secondary rows dim and the notes over the grid lose their filled
  backdrop; the heart rate stays bright.
- **Session recovery.** When watchOS relaunches the app to hand back a running
  workout session, `WatchAppDelegate.handleActiveWorkoutRecovery()` calls
  `recoverActiveSession()` (`HKHealthStore.recoverActiveWorkoutSession`) first,
  then wires the workout manager to the session manager itself (`wire(to:)`),
  because a background relaunch may never show the root view that otherwise
  does it. A start waits while recovery or authorization is outstanding, so the
  start the phone's state then asks for keeps the recovered session instead of
  creating a second one. A start, stop or not-recording report from the phone
  that arrives while the hand-back is pending is kept and applied when it
  finishes (`finishRecovery`): after a stop or a not-recording report the
  recovered session is stopped at once; a recovered session that is not taken
  over (a session already runs) is stopped the same way. A failed
  `beginCollection` is reported (`noteStartFailure`).
- **Ending without the phone.** A wrist End while the iPhone is unreachable, or
  the phone-silence end, sets `endedWithoutPhone`; the live screen then says
  the workout ended on the Watch and asks the user to open Emuqu on the iPhone.
  `isRecording` stays the phone's state. A live End, Pause, Resume or
  acknowledgement that fails is queued for delivery instead; a start that finds
  the iPhone unreachable is refused, never queued.
- **Phone → Watch.** `WatchSendTimeoutBreaker` stops sends after 3 timeouts for
  a 30 s cooldown; reachability coming back resets it. `transferLatestUserInfo`
  cancels outstanding user-info transfers the new one supersedes (a start or
  stop replaces a queued start or stop; a strap state, voice-chat state or coach
  alert replaces a queued one of its own type). Both are in
  `WatchConnectivityBridge+Transport.swift`.
- **Watch → phone.** Every request the Watch makes (start, stop, pause, resume,
  acknowledge, voice chat) is answered by `WatchWorkoutControl`, installed on
  the bridge before the WCSession activates, from
  `application(_:didFinishLaunchingWithOptions:)`: a request that wakes the app
  in the background, or one queued on the Watch and delivered on activation,
  reaches the recorder whether or not the root view appears. A start is refused,
  in this order (`WatchWorkoutControl.refusal(before:)`), for an unknown sport
  (`unknownSport`), a user the paywall would stop (`needsUnlock`), a collector
  not built yet (`phoneNotReady`) and a strap recording on its own
  (`strapBusy`); then the recorder is bound, and a workout already recording or
  being saved is answered with `WatchControlRefusal.workoutInProgress`. Coach alerts reach the wrist as a
  haptic (`WatchConnectivityBridge.sendCoachAlertHaptic`: a live send, or the
  queued transfer when the Watch is unreachable or the send fails), played by
  `WatchSessionManager` only while fresh (`WatchMessageDecoding.playsCoachAlert`,
  15 s). A second-wall punch-list of mirror-mode wiring fixes
(reachability gating, strap-state push, duplicate listeners) is pending on-device
verification.

---

## Background Execution

- No audio or location keep-alive (App Store 2.5.4). Overnight recordings and
  indoor workouts stay scheduled on `bluetooth-central`: each incoming BLE
  notification from the strap, foot pod or erg wakes the process.
- Background location comes only from `WorkoutLocationManager`, recording the
  route of a GPS workout.
- Spoken workout cues (the "<sport> started" announcement, coach alerts, mile
  markers, route lines) activate a mixable `.playback` session
  only while they speak (`BackgroundAudioManager.activateCue()` /
  `endCue(_:)`), including with the screen locked; a call or alarm ends the
  cue's hold. Nothing else in a workout holds the session, and it is
  deactivated at workout stop. Voice chat the user starts (including from the
  Watch) holds `.playAndRecord` until it ends. No audio plays or is activated
  at launch.
- What the system can wake the app for is registered in
  `application(_:didFinishLaunchingWithOptions:)` (`EmuquAppDelegate` →
  `LaunchRegistration`), which UIKit calls before it creates any scene, so a
  background launch that never shows the root view is still answered: the
  Watch's handlers (`WatchWorkoutControl`) and then the WCSession activation,
  the StoreKit `Transaction.updates` listener, the sleep and vitals observers,
  and the strap restoration (`StrapRestoration`). Each step is idempotent and
  logged (`[App][bg-launch] <step> registered in N ms`); the root view's
  launch work finds them running.
- HealthKit wakes the app for new sleep samples (background delivery on the
  sleep type); the `HealthSampleWatch` anchor, stored across launches, makes the
  read on that launch pick up whatever arrived meanwhile. The observer's
  completion is called once the read and the delivery it started have
  finished (`HealthSampleWatch.completionDeadline`, 25 s, at the latest), and
  the anchor is kept only after the delivery. Vitals background delivery is
  off.
- The strap can relaunch the app in the background (see Strap Link and
  Reconnection, item 6); a night iOS ended continues on its own.
- On the Watch, a workout session watchOS relaunches the app for is recovered
  (`WatchAppDelegate`, see [Apple Watch app](#apple-watch-app)).
- Screen locks normally — no idle timer override

---

## Known Limitations

- **Per-Device Window Config**: Different device types may need different window parameters (H10 internal vs streaming-only). Not yet implemented.
- **Baseline Not Synced Across Devices**: 7-day baseline assumes same device. Switching devices invalidates baseline.
- **No Seasonal Adjustment**: HRV naturally varies with seasons; not accounted for.
- **No Training Periodization**: Training load tracked but no periodization planning.
- **TRIMPi (Manzi) Not Implemented**: Requires individual blood-lactate testing that users don't have. Banister is our accepted fallback. The post-summary shows an α1-derived LT1 (aerobic-threshold) estimate, but it is not offered as an LTHR value — LT1 is not LTHR (see "LT1 is not LTHR" below).
- **Sex Binary in Banister k**: Banister 1991's sex-split coefficients (k = 1.92 male / 1.67 female) are the accepted defaults in the literature but don't handle non-binary / unspecified users gracefully — we fall back to male constants, noted in code.
- **Polar battery — no force-read API**: Polar's BLE SDK reports battery opportunistically and the value can stall for days while the strap is fine. We supplement the manufacturer signal with a recording-hours counter (`StrapBatteryUsageTracker.hoursRecordedSinceBatteryChanged`) against published spec capacity (H10 = 400 h, Verity Sense = 30 h). UI surfaces both numbers — "Reported 100 %, recorded 38 h since last full charge" — instead of a "stale" warning after days of unchanged readings.
- **Multi-sport / triathlon transitions not supported**: Recorder owns one sport per session today; brick / triathlon transition support is intentionally held until there's user demand.
- **Custom interval editor not built**: Voice coach announces steps from a chosen `IntervalPlan`, but there's no in-app editor yet — pre-built plans only.
- **Road construction / closures**: Free APIs (Mapbox / HERE Traffic) charge per request; OSM construction data is sparse. Live coaching only sees terrain (climbs, grade, peak altitude) and weather, not roadway events.

---

## Fitness Tab — Workout Subsystem

Recording architecture is in `Emuqu/Sources/Collection/WorkoutRecorder.swift`.
Post-summary and the epic α1 report live in
`Emuqu/Sources/Views/FitnessTabView+WorkoutSummary.swift` and
`Alpha1ReportCards.swift` (with its `+BandAnalysis`, `+Alpha1Stats` and `+RouteCard` parts). Analysis math lives in
`Emuqu/Sources/Analysis/WorkoutAnalyzer.swift` and
`LiveDFAAnalyzer.swift`.

### Subsystems

- **WorkoutRecorder** — MainActor orchestrator. Owns a single live
  session, publishes per-tick state, drives the ticker, coordinates
  Polar RR + GPS + pedometer + foot-pod + Watch.
- **WorkoutLocationManager** — CoreLocation wrapper. Drives elevation
  gain/loss via `CMAltimeter.relativeAltitude` (barometric, ±0.5 m)
  rather than GPS altitude (±5-10 m noise). GPS altitude is a
  fallback path for devices without a barometer (pre-iPhone-6) and
  for users who refuse Motion & Fitness access.
- **LiveDFAAnalyzer** — rolling 2-min window α1 computation every 20 s.
  Runs a Kubios-style artifact filter (`cleanRRForDFA`, ±20 %
  ectopic threshold with linear interpolation) before DFA — without
  it, raw Polar RR artifacts inflated α1 toward Brownian (1.5-2.0)
  during exercise. Emits `Status` enum so UI and AI both know *why*
  α1 is missing (warmup / stalled / fit-failed / ok) rather than
  silently hiding.
- **WorkoutAnalyzer** — pure transforms. Banister TRIMP, HRSS-style
  hrTSS, splits, decoupling, efficiency factor, polyline encoding.
- **WorkoutAlpha1Reanalyzer** — retroactive α1 regeneration for
  archived sessions. Replays the live pipeline (2-min rolling, 20-s
  cadence) using the current artifact filter against a session's
  stored RR data, replacing contaminated α1 values. One-tap action
  in the summary sheet; runs on a background Task.
- **TopoElevationService** (`Services/`) — real terrain elevation via DEM lookup
  for sessions without barometer data, sent through the `HTTPTransport`
  it is given. OpenTopoData USGS NED 10 m
  for US coordinates, then SRTM 30 m, and nothing else. Applies a 15 m
  sustained-climb threshold for GPS-only sessions — calibrated against
  barometric ground truth, where 10 m overcounted by ~25 %.
  Used by the Fitness summary's "Look up real elevation" action for
  retroactive repair. Fails loudly rather than silently falling back
  to GPS-noise math.
- **HRRCaptureService** — three-tier fallback: strap, Watch HR samples,
  HealthKit-computed HRR. Starts in a detached task at Stop, before the
  save, and is written to the saved workout once both are done
  (`WorkoutRecorder.startHRRCapture`, `launchHRRRearchive`). Every reading
  is kept, a rise above the HR at Stop included
  (`HRRCaptureService.inOffsetOrder`), and a strap with no value at +60 s is
  still read at +120 s. Each drop is measured from the HR at Stop
  (`WorkoutRecorder.heartRateAtStop`):
  the live reading, else the last sampled one, only while a source sent
  a reading within `stopHRMaxAgeSec` (10 s) of Stop; otherwise the stop
  HR is 0 and the capture is skipped. Each sample keeps its drop from the
  HR at Stop (`drop`, `peakHR`, what every build reads) and the workout's
  highest per-second HR (`sessionPeakHR`; `HRRReference`,
  `[HRRSample].measured(from:)`). Which one is shown is read at display time
  from `UserSettings.hrrFromPeak` (`WorkoutMetadata.hrrReadings(shownFrom:)`,
  `shownDrop`); a sample stored before the peak was kept reads from Stop.
  Only readings shown from Stop are graded (`gradedAtOneMinute`). Strap
  streaming is kept alive through the 120 s capture window, then
  closed, so Tier 1 has strap data to work with.
- **LiveWorkoutBroker** — thread-safe snapshot publisher feeding the
  AI assistant and voice coach with wall-clock time, GPS, heading,
  grade, units, α1 status. Snapshots > 12 s old treated as nil so
  post-stop state can't mislead the AI.
- **WorkoutAIContext / WorkoutTriggerEngine / WorkoutVoiceCoach** —
  the live coach rule engine. Engine is a pure evaluator; coach
  handles TTS + haptics + conversation pre-emption. A `.haptic` or urgent
  event plays the alert haptic on the phone (`HapticCuePlayer`, `.coachAlert(urgent:)`)
  and on the Watch; a `.spoken` event, or an urgent `.haptic` one, is then
  spoken. During an AI voice turn a routine line is not spoken but its haptic
  still plays. Context
  carries `routeTopology` (full climbs queue + peak altitude + total
  ascent remaining + steepest grade ahead), `weather` (MET Norway
  current conditions), `activeThresholds` + `thresholdBreachSec`
  (user-declared physiological constraints with per-threshold
  debounce / cooldown), plus `recognized_route` direction so the
  coach can speak about "Daily 1 in reverse."
- **RouteLibrary + SavedRoute / SavedRouteStore** — user-curated
  named-route library. After any GPS workout the post-summary
  surfaces "Add to my route library"; the polyline + climbs +
  cumulative distances are cached into a JSON file in the App Group
  container (`saved_routes.json`; an older Application Support copy is
  migrated on first run). On the next workout
  `RouteLibrary.findMatch(currentTrack:sport:)` runs after ~500 m
  of fresh GPS, tries each saved route in BOTH directions
  (forward + whole-route-reversed; the reversed case rebuilds the
  `Route` from reversed trackpoints so the climb queue reflects the
  climbs the user will actually hit; those reverse climbs carry no
  road names, which are geocoded for the saved direction only), accepts at ≤ 30 m mean
  nearest-neighbour distance, best fit wins. The bound `Route`
  drives `routeTopology` in the AI context every tick.
- **WeatherService** — MET Norway Locationforecast 2.0 compact
  (CC BY 4.0, credited in the app) current-conditions fetcher. Sends
  the identifying User-Agent MET Norway requires and coordinates
  rounded to ~1 km; waits at least 10 minutes between requests and
  honours `Expires`, sending `If-Modified-Since` on repeats. 30-minute
  cache TTL with re-fetch on >5 km movement. Fetched off-main; failures
  are logged and the AI gets `weather = nil` once the snapshot ages out
  rather than a guess. MET symbol code → conditions string mapping;
  no apparent temperature (nil).
- **RoadGeocodingService** — Apple `CLGeocoder.reverseGeocodeLocation`
  wrapper. Turns the user's GPS into street name (`thoroughfare`),
  locality, administrative area, country + ISO code. Rate-limit-aware:
  re-geocodes only on >15 m movement OR >60 s elapsed (catches
  "turned a corner without moving the threshold"). Backs off after
  8 consecutive failures, then retries every 30 s. Free, on-device where possible, no API key.
  Used both per-tick during the workout (current road context) AND
  one-shot per climb at SavedRoute save time so the AI can say "the
  climb on Hill Rd in 0.4 miles" instead of "a climb ahead."
  The per-climb pass is paced at 600ms between requests to stay
  under CLGeocoder's ~50 reqs/min device-wide ceiling.
- **TrailDiscoveryService** — OpenStreetMap Overpass API client for
  hiking / mountain biking / road cycling trail discovery from the
  Fitness tab. POSTs Overpass QL queries with sport-specific tag
  selectors (`route=hiking` / `route=mtb` / `route=bicycle` relations
  + named `highway=path|footway|cycleway` ways), parses the JSON
  envelope (resolves nodes → ways → relations to build coordinate
  arrays), bias toward `[name]`-tagged ways to filter out random
  paths. Difficulty buckets collapse `sac_scale` (T1–T6) and
  `mtb:scale` (0–6) into Easy/Moderate/Hard/Expert. Free, no API
  key, global. Same MainActor-deadlock-avoidance pattern as
  WebSearchService (NOT @MainActor — async work runs off-MainActor).
- **WebSearchService** — Optional web search for the AI assistant,
  through Tavily with the user's Tavily key or, with none saved and
  Claude set up, through Anthropic's server-side search with the
  user's Claude key (`ClaudeWebSearchRelay`: the screened query alone,
  in a request of its own). Off by default; user opts in via Settings →
  Flo. Three curated domain whitelists baked in
  (research authorities, manufacturer docs, always-excluded farms).
  Not @MainActor: the fact resolver awaits the search inside a 15 s
  timeout race (`FactResolveTimeout`), and the request and its decoding
  (through its `HTTPTransport`) run off the main actor while the resolver
  is suspended. System-prompt overlay enforces "never synthesise
  medical-protocol recommendations from search content; always cite
  source URLs in Markdown." It sends only a `ScreenedWebQuery`, made
  by `WebSearchQueryScreen`: a query carrying a figure (digits, or a
  number spelled out in a shipped language, `SpelledNumberWords`), an age
  band or a sex is refused before it is sent. A relay result's content is
  only the text Anthropic quotes from the source, never the relay model's
  own sentences; Anthropic refusing the Claude key's request (HTTP 400,
  401, 403) gives Flo the reason Anthropic sent and tells it a Tavily key
  lets it search. Every cloud model, Claude included,
  searches through it; Anthropic's server-side search is never declared
  on a chat turn, only in the relay's own request.
- **Concept2Manager** — BLE central for the PM5 Rowing service
  (`0x0030`). Subscribes to characteristics `0x0031` (general
  status: distance, drag factor), `0x0032` (additional status: stroke
  rate, pace) and `0x0036` (additional stroke data: stroke power,
  stroke count; power outside 1–1500 W is dropped). Adds `Sport.row` and rowing-specific
  metrics (`strokeCount`, `dragFactor`, `averageSplitSecPer500m`)
  to `WorkoutMetadata`.
- **BLE sensor delegates (FootPodManager, Concept2Manager,
  StandardHeartRateLink, ZwiftPeripheralBroadcaster)** — each builds its
  central or peripheral manager on the main queue, so CoreBluetooth calls the
  delegate on the main thread in delivery order. Each conformance is
  `@preconcurrency`: the methods are main-actor methods, checked at each
  call, and applied directly (no `Task` per callback, which reordered them).
  A failed reconnect mid-workout waits `BLEReconnectBackoff.delays`
  (2, 4, 8, 16, 30 s) between attempts, reset when a subscription is
  confirmed or the link is let go. User-started scans (foot pod, PM5, Polar
  strap) stop after `BLEScanConstants.scanTimeoutSec` and when the Sensors
  sheet or connection panel closes. Neither foot pod nor PM5 carries a
  CoreBluetooth restore identifier: a workout is not resumed after a
  relaunch, so a restored link would serve nothing.
- **FootPodManager (FTMS extension)** — alongside the
  Stryd RSC (`0x1814`) subscription, the manager also subscribes
  to FTMS service (`0x1826`) and the Indoor Bike Data characteristic
  (`0x2AD2`). `parseIndoorBikeData()` walks the bit-flagged FTMS
  payload (instant cadence, power, total distance, resistance) so
  Wahoo Kickr / Tacx / Saris bike trainers feed power into the same
  pipeline as Stryd.
- **ZwiftPeripheralBroadcaster** — `CBPeripheralManager` that
  advertises Heart Rate Service (`0x180D`) and Cycling Power Service
  (`0x1818`). When `Settings.enableZwiftBroadcast` is on and this device
  has accepted the broadcaster disclosure (`BroadcasterDisclosure`, kept in
  `UserDefaults` outside the iCloud settings backup),
  `WorkoutRecorder` calls `update(heartRate:powerWatts:)` per tick
  so Zwift / TrainerRoad / Rouvy / Wahoo SYSTM see Emuqu as
  a sensor. Advertising starts once both services are in the GATT
  database (`peripheralManager(_:didAdd:error:)`), and `isAdvertising` turns
  true only when `peripheralManagerDidStartAdvertising` reports success. A
  packet `updateValue` refuses on a full transmit queue is kept (newest per
  characteristic) and resent from `peripheralManagerIsReady(toUpdateSubscribers:)`.
  Subscribers are counted per central (`ZwiftSubscribers`), so a central that
  leaves power but keeps heart rate still counts. The manager is built when the
  user turns the broadcast on (`prepare()`), never at launch. Required
  `bluetooth-peripheral` UIBackgroundMode in `Info.plist`.
- **WorkoutThreshold (model)** — user-declared physiological
  constraints (HR / HR-zone / power / power-%FTP / pace / α1 /
  cadence) with `condition` (gt / lt), `value`, `debounceSec`
  (default 30), `cooldownSec` (default 120), and optional `userCue`.
  `evaluate(...)` returns `Bool?` (`nil` = metric unavailable, so
  the breach state machine can distinguish "not breached" from
  "no signal"). The coach claims plain `.playback` with
  `.mixWithOthers` (no ducking), so the user's audiobook keeps
  playing; it only speaks when a breach exceeds debounce.
- **WorkoutPDFReport** — on-demand 6–7-page clinical visual PDF
  generator (full page-by-page breakdown in the "Workout report"
  section above): executive summary, autonomic/HRV with the α1
  centerpiece (drawn in CoreGraphics), cardiopulmonary, effort &
  terrain with an MKMapSnapshotter route α1-band-coloured (GPS-only,
  so 6 pages without GPS), splits + derived metrics, a plain-language
  "What This Means" page, and a methodology/citations appendix (a long
  splits table adds overflow pages). Each series is downsampled to ≤ 250
  points (`maxPDFPoints`) before drawing.

### Training load math (research-backed)

- **TRIMP — Banister 1991**: `TRIMP = Σ dur_min × HRR × A × e^(k·HRR)`.
  Male: `A=0.64, k=1.92`. Female: `A=0.86, k=1.67`. Sex is taken from
  `settings.biologicalSex` and the male coefficients are NOT used as
  a default for female users (doing so puts female TRIMP / hrTSS /
  CTL / ATL / TSB about 30 % off).
  HRR = (HR − HRrest) / (HRmax − HRrest). Continuous integration;
  accepted across endurance sports. Source: https://fellrnr.com/wiki/TRIMP
- **hrTSS — HRSS formulation**: session TRIMP / 1-hour-at-LTHR TRIMP × 100.
  Intervals.icu uses equivalent derivation. Returns nil if any anchor
  (HRmax, HRrest, LTHR) is missing.
- **Power-TSS — Coggan / TrainingPeaks**: `(NP / FTP)² × hours × 100`.
  NP is the 30-second rolling average → mean of the 4th power → 4th
  root. IF (Intensity Factor) = NP / FTP. Variability Index = NP / avg
  power. A 0 W reading counts as a reading (coasting); foot-pod power older
  than 5 s is no reading (`FootPodManager.currentPowerWatts`,
  `readingStaleAfter`; the pod's speed, cadence and stride follow the same
  rule), and so is PM5 stroke power or stroke rate older than
  8 s (`Concept2Manager.currentPowerWatts`, `strokeStaleAfter`). Computed at session finalize when both a power source (Stryd
  RSC / FTMS / PM5 / CPS) and the matching FTP (`runningFTPWatts` or
  `cyclingFTPWatts` in `UserSettings`) are present. Returns nil
  otherwise — no fabricated denominators.
- **LTHR**: user override → `0.88 × effectiveMaxHR` (Friel 85-90 % band
  midpoint). Users who've done Friel's 30-min TT field test can enter
  the real value in Settings → Biometrics.
- **Resting HR**: user override → `baselineHR` (HRV-derived) → 60 fallback.
- **CTL / ATL / TSB fetch window** (`TrainingHealthQueries+Load`): 180-day
  history (matches the 6-week EWMA tail), startDate anchored to start-of-day,
  seed-from-zero (seeding from an average would back-fill fictional
  load on first install). Sub-1-minute "ghost" workouts (Watch
  auto-detects from a 30-second walk) are dropped before TRIMP runs.

### α1-derived LT1 estimate

A validated output, not a calculated input. After each session with a
clean downward α1 crossing of 0.75, the post-summary surfaces the HR
at that crossing as an aerobic-threshold estimate. Source:

- Rogers & Gronwald 2021 (PMC7845545) — HRVT vs gas-exchange VT1 within ~2 bpm on average in 15 men (ICC 0.96 for HR; limits −12 to +8 bpm)
- Schaffarczyk 2022 (PMC9894976), Van Hooren 2023 (PMID 37916488), Sempere-Ruiz 2024 (10.3389/fphys.2024.1329360) — later cohorts agree less tightly: roughly ±10 bpm for an individual, none once fatigued

**LT1 is not LTHR.**

The card does not compare the estimated LT1 against the configured LTHR or
invite the user to replace it.

They are different anchors. LT1 is the first (aerobic) threshold, which DFA α1
near 0.75 is studied as a proxy for. The app's LTHR setting is described by
Friel's time-trial protocol — a substantially harder effort — and is the
one-hour reference `WorkoutAnalyzer` divides by to compute hrTSS. LT1 sits
materially below LTHR, so entering LT1 as LTHR would shrink the hrTSS
denominator and inflate every later training-load figure.

The estimate is displayed, labelled as the aerobic threshold. It does
not populate, and does not recommend populating, any threshold used for load
calculation. TRIMP and hrTSS remain untouched by α1.

The cited studies validate the α1 method against laboratory LT1 in their own
cohorts. That is not the same as validating this implementation's estimate for
an arbitrary user on consumer hardware, and this section should not be read as
claiming it.

### Elevation: barometric signal processing for the headline total

Emuqu's headline elevation pipeline borrows its smoothing time constant
from the sensor-fusion literature (Barczyk & Nemra 2014, PMC4179067), but
it fuses nothing: the session total is barometer-only. (Per-split
elevation in `WorkoutAnalyzer` is the one place GPS altitude is used: each
split's fixes go through the same smoother and 2 m hysteresis.) The guiding principle: raw GPS altitude is too noisy
to extract signal from, regardless of smoother tuning. The right
approach is to read the iPhone's barometric pressure sensor and
process that signal correctly.

#### Live recording pipeline

1. **Collect every `CMAltimeter.relativeAltitude` sample** (1 Hz
   native rate) into a session-scoped buffer on
   [`WorkoutLocationManager`](../Emuqu/Sources/Collection/WorkoutLocationManager.swift).
   No threshold gating at collect time — the raw signal is preserved
   so the final algorithm can be upgraded without re-recording.
2. A light threshold-gated accumulator runs alongside for the **live
   ticker display only**. The ticker's number is explicitly
   advisory; the persisted value comes from the post-hoc processor.
3. At `WorkoutRecorder.finalizeSession()`, the buffered samples pass
   through [`BarometricAltitudeProcessor`](../Emuqu/Sources/Analysis/BarometricAltitudeProcessor.swift):
   - **Symmetric moving-average smoother** over a 15 s window, read from the
     samples' own timestamps (±7 s around each sample), so the time constant
     holds whatever rate the samples arrived at. Fewer than 15 samples give zero.
     Approximates the ≈ 8 s complementary-filter time constant
     Barczyk & Nemra recommend for human motion tracking. Offline
     application → zero phase lag.
   - **Hysteresis, 2 m threshold.** The processor tracks the extreme
     (peak or trough) of the current climb or descent and commits its full
     rise or fall to gain or loss only once the smoothed altitude has turned
     back 2 m from that extreme; the run in progress at the end is
     committed too. A per-delta
     noise gate was tried first at 1 m and abandoned: HVAC, a passing
     truck, weather fronts and the smoother's own edge artifacts each
     produce isolated deltas above 1 m, and each added 1–3 m of fake
     gain — measured at ~2.3× overcount on a real 117 m walk. Hysteresis
     rejects those (they never move the altitude 2 m from the last extreme) while
     still counting a slow climb, whose per-sample deltas never clear
     any threshold at all.
   - Returns `(gainMeters, lossMeters, smoothedSampleCount)`.
4. The processed result is written to
   `WorkoutMetadata.elevationGainMeters` / `elevationLossMeters`.

#### Retroactive (sessions without barometric samples)

Sessions that carry no barometric samples have nothing to post-process. They fall back to
[`TopoElevationService`](../Emuqu/Sources/Services/TopoElevationService.swift)
— DEM lookup via OpenTopoData (USGS NED 10 m for US, SRTM 30 m
elsewhere). Applies a 15 m sustained-climb threshold empirically
calibrated against barometric ground truth in rolling neighbourhood
terrain. Always an approximation vs the live barometer.

#### No barometer (pre-iPhone 6, or Motion & Fitness access refused)

GPS-altitude accumulator with a 5 m noise gate runs internally as a
last resort. Clearly labelled as an estimate in the UI.

#### Why the headline never uses smoothed GPS altitude

GPS vertical accuracy is ±5–10 m per fix. Over a 60-min walk with
500+ fixes this integrates to either massive overcount (tight
threshold) or undercount (loose threshold) no matter how you tune
it. The noise isn't signal to be extracted — you need a different
sensor. That's what the barometer is for.

### Data quality filters (cadence, tail-spikes)

- **Cadence**: sport-aware physiological cap (walks and hikes 125 spm,
  runs and treadmill 220, bikes 140 RPM, rowing and CrossFit 60). Plus a
  tail-spike check to catch foot-pod noise at stop time: the last
  min(15, n/4) samples are checked against the median of up to 30 samples
  before them, and the series is cut at the first one at or above 1.5× that
  median. A series under 20 points is left as it is.
- **Charts**: X-domain clamped to the session's actual duration /
  distance so chart ticks never extend past the data into dead
  space on the right.

### Why not Lucia / Edwards / Stagno / TRIMPi

- **Edwards (1993)**: kept as fallback only. Arbitrary zone boundaries,
  zone-jump artifacts, ignores resting HR.
- **Lucia (2003)**: published but "no training study has been conducted
  to validate it by demonstrating dose-response relationships" (Fellrnr
  review).
- **Stagno (2007)**: validated for team sports (r = 0.8 vs ΔVO2max),
  but uses group-average zone weights — no advantage over Banister for
  endurance.
- **Manzi TRIMPi (2009)**: most predictive of race performance
  (r = 0.77-0.87) but requires individual blood-lactate testing in a
  lab. Out of reach for app users.

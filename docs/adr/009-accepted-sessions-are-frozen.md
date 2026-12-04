# ADR 009 — An accepted session is frozen

**Status.** Accepted.

**Context.** A recovery score is a record of a morning. If opening a past
night, a late Apple Watch sync or a new build could change it silently, the
history would not mean what it says, and trends drawn from it would move under
the user.

**Decision.**
An archived session is **frozen** except for explicit user actions,
the one-shot launch migrations below, the recovery rebuilds and merges
below, the automatic sleep refresh of today's session, and automatic
*additive-merge* paths that fill
in late-arriving HealthKit data without overwriting existing real
values.

**User-initiated changes (may overwrite).**

| Path | Trigger | User action required |
|------|---------|---|
| `reanalyzeSession` | "Reanalyze" button | Yes |
| `retroApplySleepSettings` | HRV-sleep-augmentation toggle | Yes |
| `applyManualAnalysis` | Manual window drag | Yes |
| `updateSessionSleepBoundaries` | Timeline editor Done | Yes |
| `repairTrainingSnapshots` | Settings → Troubleshooting → Advanced Diagnostics on → Repair Training History…; also once at launch through `runTrimpRepairMigrationIfNeeded` (below) | Yes, except the launch run |
| Launch one-shot migrations (`SessionDataMigrations.runAllIfNeeded`) | App launch, each flag-gated so it runs once per install | No, but one-shot. InsufficientData rescores reclassified nights; TrainingRecalibration and TrimpRepair (`didRunTrimpRepairMigration_v1`, only with training-load integration on) rewrite the training snapshot and frozen readiness but not the recovery score, leave a night whose HealthKit workout query did not answer as stored, and are marked done only when every night was answered (retried on later launches, at most 5 runs); WorkoutSleepCleanup strips sleep snapshots from workouts; NapRepair and TimeInBed recompute scores (`recomputeScoreOnly`). |
| `SessionRecoveryService` recovery fallback | App relaunch detecting an interrupted recording (rare) | No, but only fires when a recording was interrupted mid-flight — recomputes deterministically from the same inputs. |
| Merge data-loss repair (`runMergeDataLossMigrationIfNeeded` → `SessionRecoveryCoordinator.repairMergeDataLoss`) | App launch, flag-gated (`RRCollector.mergeDataLossRepaired.v6`) | No. Reads every linked overnight night; a resumed segment whose beats lack its parent's, hold a duplicate copy of them, or whose summary or start date is stale is rebuilt from the parent's beats followed by its own, analysed and scored again (`processOvernightData`), written back and uploaded again. Marked done when no night's write failed; a failed write is retried on later launches, at most 5 runs (`finishTrainingMigration`). |
| Stranded fuller backup merge (`mergeStrandedFullerBackups` → `SessionRecoveryService.mergeStrandedBackup`) | Opening the lost-sessions screen (`LostSessionsView`), which runs `checkForLostSessions`; also when a review ends (`MorningSessionPipeline.onReviewEnded`) and at launch (`mergeStrandedFullerBackupsOnLaunch`) | No. A raw backup whose recording the archive holds in a night that lacks a stretch of its beats (`strandedFullerBackupIds`) is analysed and scored as a recovery is and merged into that night (`SessionMerger.mergeSessionData`): both copies' beats are kept, the night takes the backup's analysis and score when they were computed on more beats, the night's own edits stay, and the night is queued to upload again. |
| CloudKit merge | Sync import | No (import only) |
| Session resume | Resume button | Yes |

**Automatic fill-in paths (fill only what was nil).**

These paths run automatically when Apple Watch syncs late-arriving
samples (overnight RR, SpO2, wrist temp, sleep stages). They never
overwrite a real value with `nil`; they only fill in fields that
were `nil` at acceptance time. The session file is re-archived only
when the merge added at least one non-nil field.

| Path | Trigger | Behavior |
|------|---------|---|
| `VitalsBackfillCoordinator` vitals backfill | Each HK vitals observer fire (`HealthObservation.vitalsDataVersion`) and each time the app becomes active, for the overnight sessions that ended in the last 7 days (at most 10 per pass); 10 minutes after a night is accepted or re-scored on dismissal (`.vitalsBackfillNeeded`); and the Recovery detail screen (`RecoveryScoreDetailView`) for the night it shows, of any age | Fills `vitalsSnapshot` nil fields with fresh HK values (`RecoveryVitalsBackfill.merge`) and writes only when that adds a field (`SessionArchive.updateIfChanged`, no re-upload: iCloud payloads leave the snapshot out). The night's strap sleep HR (`HRVSession.withSleepHeartRate`) fills a missing resting HR in place of HK's daytime RHR. SpO₂ is not filled under a frozen score with no stored breakdown. A night on the review card is skipped. The score, breakdown, frozen readiness and scoring version are never touched, and nothing is rescored. Flo's `vitals.latest` completes a partial snapshot from HK by the same merge when it reads it. (`VitalsDetailV2View` re-fetches on the HK signal for display only and writes nothing.) |
| Frozen `sleepSnapshot` at scoring | Reanalysis / rescore | Any non-nil frozen snapshot is used unchanged, even an empty one (`MorningProcessingService.scoringHealthData`, `RRCollector+Analysis`); HK is fetched only when there is no snapshot. Nothing heals an empty or corrupt snapshot except `autoRefreshTodaysSleepIfImproved`, and only for today's session. |
| `autoRefreshTodaysSleepIfImproved` | `HealthObservation.sleepDataVersion` bump (Apple Watch sleep sync) | Skips entirely when `session.sleepUserAdjusted == true` (user timeline edits are the source of truth, so an HK sleep arrival never puts auto boundaries back over a manual edit). Otherwise, if the fresh HK data passes the improvement gate it rewrites `session.sleepSnapshot` directly and re-archives; if the delta also crosses the rescore threshold (≥ 20 min or first snapshot) it additionally posts `.flowRecoveryRescoreNeeded` for the rescore listener. |
| `installRescoreListener` | `.flowRecoveryRescoreNeeded` notification | Reanalyzes the session via the user-initiated path; new score is captured in `PendingScoreChange` for the dashboard banner when it moved 3 display points or more from the prior score: the score the night held before a beat edit that asked for the rescore (`NightBeatsEdit.ScoreBeforeEdit`, read under that write's lock, since the edit may have taken another copy's score), otherwise the stored score. |

**Automatic beat merge of a rescued strap recording.**

- `SessionRecoveryService.mergeRescuedRecording`, run by
  `SessionRecoveryCoordinator.mergeStrandedFullerBackups` when a review ends
  (`MorningSessionPipeline.onReviewEnded`), at launch and on the Lost Sessions
  scan, with no user action. A strap recording the app set aside under an id
  of its own (`IdLedger.strapRescues`: the strap's start sequence downloads the
  recording it kept through an app crash before arming again) that began
  during a finished overnight adds the beats that night lacks (`rescueFill`):
  it fills the night's gaps and extends the night past its last beat, never
  before its first and never with a beat that ends after the night's
  overnight window on the sleep schedule (`rescueBound(of:)`), so a strap
  left recording through the morning adds no daytime beats; every beat the night holds is kept, none is added twice,
  and the user's edits and the night's sleep, vitals and training snapshots
  stay as stored at the write. It merges only when the night then holds every
  beat of the rescue (`holdsRescue`); otherwise the rescue stays in Lost
  Sessions with its backup unarchived. The filled night is analysed and scored as a recovery is, merged
  through `SessionMerger.mergeSessionData`, and analysed again from its beats
  (`NightBeatsEdit.requestReanalysis`), as the stranded-backup merge
  (`mergeStrandedBackup`) that runs beside it does; the night's score can
  change, and the reanalysis request carries the score from before the merge
  (`NightBeatsEdit.ScoreBeforeEdit`) for the score-change notice. Never a night that is recording, paused, being ended, under review,
  deleted, or a workout. A recording that began during no such night stays in
  Lost Sessions.

**The contract.**

Opening a past session (older than today) produces an identical
`recoveryScore`, `scoreBreakdown`, `frozenReadiness`, and
`trainingSnapshot` across any number of loads (the one-shot launch migrations and the recovery rebuilds and merges aside). Today's session is different: every HK sleep bump
that passes `SleepRefreshPolicy.sleepRefreshVerdict` (total moved by
20 min or more, the onset moved, the source upgraded to Watch, or the
first snapshot) posts `.flowRecoveryRescoreNeeded`, with no once-only
guard, so it can be rescored several times while Apple Watch syncs.
The score-changed banner is written only when the displayed score
moves by 3 or more (0.3 on the stored 0–10 scale); smaller changes are
applied without a banner. Merely loading a session never rescores it.
Verified by `SessionImmutabilityTests`.

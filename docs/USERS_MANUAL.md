# Emuqu User Manual

## Overview

Emuqu measures your physiology and scores recovery from what it measured. It does three
things:

- **Overnight recovery** — a **Polar H10** chest strap (ECG-based) or **Polar Verity Sense**
  optical sensor (PPG-based) records your heart's beat-to-beat intervals through the night.
  The app finds a physiologically organized window, scores it against your own baseline, and
  freezes the result so it doesn't drift later.
- **Workouts** — run, trail run, walk, hike, ride, indoor ride, treadmill, row, air bike and
  CrossFit, with GPS,
  Apple Watch or strap heart rate, Stryd / FTMS / Concept2 power, splits, routes, an offline
  compass arrow back to your start point and PDF reports.
- **Flo** — an assistant that answers from your own measurements. It runs on-device by
  default, or with your own API key for a cloud model.

It integrates with Apple HealthKit for sleep, training and vitals data.

Emuqu is not a training-plan generator, not an injury predictor, and not a medical device.

---

## App Navigation

The app uses a 5-tab layout. **Trends**, **Settings**, **Help & Learn** and **About Emuqu** live one level deep under **More**. **History** opens from **View all** on the Dashboard's Recent strip.

| Tab | Icon | Purpose |
|-----|------|---------|
| **Dashboard** | Heart | Recovery status and daily readiness |
| **Record** | Waveform | Collect HRV data from your Polar device |
| **Fitness** | Figure.run | Live workout recording (run / ride / walk / hike / row) with GPS, barometric elevation, live DFA α1, and post-workout PDF report |
| **Flo** | Sparkles | In-app chat with Apple Intelligence (free) or your own API key for Claude / ChatGPT / Gemini / Grok / DeepSeek, with adaptive Quick / Auto / Deep / Manual routing |
| **More** | Ellipsis | Trends (charts, stats grid, calendar), Settings, Help & Learn, About Emuqu, and the purchase screen until you've bought the app |

Two tabs hide on demand:

- **Hide Fitness tab** (Settings → Training, or Settings → Performance & Battery) — recovery-only / HRV-only users get a 4-tab bar with no workout surfaces. The deep-link routes still resolve, just without a tab item.
- **Turn off Flo** (Settings → Performance & Battery → AI Assistant, applied on next launch) — the chat tab disappears entirely; the chat ViewModel, provider registry, and Flo inbox all skip work when the tab isn't accessible.

When both are hidden, the bar collapses to **Dashboard / Record / More** (3 tabs).

> **Apple Watch companion app.** The `EmuquWatch Watch App` target is embedded in the iOS build, so a build installed to your phone installs the Watch app on a paired watch. Its design is a **phone-mirror + wrist controls** companion: the iPhone owns the Polar strap and the canonical workout; the Watch shows the live workout and offers start/stop/pause on the wrist. `WatchConnectivity` activates normally (`enableWatchConnectivity` defaults on). Mirror-mode wiring polish (reachability, strap-state display) is still being validated on-device, so treat specific wrist behaviors below as the intended design.

### Naming

The chat AI is called **Flo**. The audible mid-workout trigger voice is called **Coach** (so you can audibly distinguish "Flo here" from "Coach here" through AirPods). The auto-generated email goes out as a **Flo Report**. All three are the same model + history surface; what differs is the rendering channel and the on-bubble badge.

---

## Dashboard Tab

The main dashboard displays your recovery status at a glance.

### Recovery Score Card
- Large circular gauge showing overall recovery (0-100)
- Uses ln(RMSSD) z-score normalization against your personal baseline (your last 60 recorded nights)
- **Architecture:** the score is computed from **HRV (60%) + Sleep (25%) + Vitals (15%)**. Training load is shown on the parallel Load & Trajectory page but does not feed the recovery score — heavy training already manifests downstream as suppressed HRV and elevated resting heart rate; counting it again would double-penalise the same physiological event. Full rationale and citations in **Settings → About → "How Emuqu scores recovery."**
- Automatically selects the best available scoring tier:
  - **HRV Only** (Tier 1): cold start, before sleep / vitals data is available
  - **HRV + Sleep** (Tier 2): sleep present, no overnight vitals captured
  - **HRV + Sleep + Vitals** (Tier 3): full-signal day — overnight resting heart rate, respiratory rate, and wrist temperature contribute the 15% Vitals factor
- **Vitals factor (15% of the score):** averages whichever sub-inputs are available — RHR (z-score against personal baseline), respiratory rate (deviation from 7-day baseline), wrist temperature (deviation banded 0.3 / 0.5 / 1.0°C). Missing inputs are dropped, not penalised. An average SpO2 below 95% over the 24 hours before the reading ends applies a separate −10 penalty after the composite (often reflects altitude or sleep apnea rather than recovery state).
- **When the score appears** (counted in nights in your baseline — overnight readings only, one per night):
  - From night 1: the Dashboard, the score detail and the morning report all show the score and verdict, with a confidence pip beside it while the baseline forms
  - Nights 1-3: the night is scored on general HRV thresholds, and the line under the verdict says so
  - From night 4: the score compares you with your own baseline, cautiously through the first week
- **Confidence pips next to the score:**
  - ●○○ "Building baseline" — nights 1-13, baseline still forming
  - ●●○ "Provisional baseline" — nights 14-27, baseline still maturing
  - ●●● "Full algorithm" — night 28+; the baseline keeps growing to 60 nights
  - Tap the pips for an explanation
- **Training Readiness** (separate from the score, on the readiness strip above the dashboard's chips and on the Training Readiness card on the morning report): Starts from your morning recovery score, which already reflects the training you did before last night, and takes off training you do after the reading. That pull fades over about a day, and the next morning's reading takes over. The same workout costs a fit athlete (high CTL) less than an untrained one. Your 7-day training load does not lower the number: studies that guide training by morning HRV make the day's call from HRV, and the load comparison is shown beside it as context. Zones: Rest / Fatigued / Moderate / Ready. Copy describes recent load in plain "above your usual range" terms rather than reciting ACWR by name. On the dashboard the strip is one line: the value out of 10 and its word in the zone's color, over a thin bar of the four zones with a marker at the value. It is live: it moves through the day as training and rest change readiness, the same value the readiness breakdown shows. It shows only for today's night, and not when the Fitness tab is hidden or training load is paused. Tap it for the breakdown, which links to Load & Trajectory. The morning report keeps the value frozen when the night was accepted.
- **Comeback mode:** When you turn on Settings → Modes → "Comeback mode" (for coming back from illness or injury), a score that includes vitals (Tier 3) shifts its weights to **HRV 80% / Sleep 20% / Vitals 0%** for 21 days; a score without vitals keeps its usual weights, and the SpO₂ penalty still applies. RR, RHR, and wrist temperature can stay elevated for weeks after a viral infection; Comeback mode prevents those slow-recovering signals from pulling your score down while HRV catches up. Auto-deactivates on day 21.
- **Verdict** next to the score, by band:
  - **Excellent** (90+)
  - **Good** (75-89)
  - **Fair** (60-74)
  - **Pay attention** (45-59)
  - **Low** (30-44)
  - **Very low** (below 30)
- Tap the score to open the morning report. Long-press it for **Share recovery card**, **Re-analyze** and **Copy data**.

### Today's Loop
One sentence under the score: the verdict's line for the morning, or, once a workout or the day's fatigue has moved your readiness, what changed. When it carries that story, tap it for the readiness breakdown.

### Feeling Chip
Below Today's Loop: how you said you felt this morning (for example "Felt good · Edit"), or **"Tap how you feel"** if you skipped the question. Tap to set or change it. It's the same answer the pre-score prompt records, saved on that night's session, so Trends and Flo see it too.

### HRV / Sleep / Vitals / Load Chips
A row of four chips, each opening its detail view:
- **HRV** — last night's RMSSD. Opens the HRV Detail View.
- **Sleep** — last night's sleep duration. When a daytime nap from Apple Health counts toward that night's score, the nap shows under it (for example "4h 13m" over "+ 2h 16m nap"). Opens the Sleep Detail View.

When your latest night is older than last night, the HRV and Sleep chips say when it was recorded ("yesterday", "3 days ago", or the date after a week).
- **Vitals** — overall vitals status, plus any vital that stands out (respiratory rate, wrist temperature or SpO₂), or "No data". Opens the Vitals Detail View.
- **Load** — the load trajectory verdict and today's load. Opens the Load & Trajectory page (ATL / CTL / TSB, the Acute:Chronic Ratio and the Foster monotony banner). Hidden when the Fitness tab is hidden or training load is paused. Load does not feed the recovery score (see "Architecture" above).

### Recent Strip
Your last 7 days. Tap a day to open that reading's report; tap today's empty slot to start a reading. **View all** opens History. Verdict words show on the days once you have 30 nights of baseline.

### Multi-Segment Recovery
When you pause and resume overnight recordings (split sleep), or record two separate sessions on the same night within your merge window (Settings → Sleep → Combine Segments), the app combines both sessions' HRV data for analysis. Window selection runs on the combined data so the best recovery window is found across the entire night. The readiness score reflects the combined analysis, and sleep is displayed as both sessions. The morning results header indicates when a session is part of a multi-segment recording.

### Estimated Sleep When Apple Health Has None
On a night Apple Health returns no sleep (Sleep Focus off, or no Apple Watch worn), the app estimates the night's sleep from the overnight drop in heart rate. It looks first at the strap's own RR data, then at your Apple Watch's background heart rate. This happens automatically when the morning results open — there is no button to tap or setting to enable.

**What to know:**
- It is a heuristic estimate (adaptive HR threshold, smoothed, with artifact guards), not staged or clinically validated sleep.
- It only fills a night with no sleep at all. Sleep after the strap comes off is not added to a night that already has sleep.

### Morning Feeling Badge
- **Pre-score prompt**: When you stop an overnight session, the app asks how you're feeling on a 1–5 scale (Terrible → Great) while it downloads and analyses the night, **before revealing your recovery score**, so your answer isn't anchored to the number.
- **Body & Mind tags**: When you rate yourself a 1 or 2, an optional tag picker appears so you can mark *why* — illness, stress, hangover, allergies, poor sleep, etc. Each tag steers the morning narrative toward specific advice.
- **Editable**: The answer shows on the Dashboard feeling chip and on Morning Results. Tap to change it any time after recording.
- **Divergence detection**: If your self-rating disagrees with your HRV by more than one category (e.g., HRV says "well recovered" but you feel "poor"), the morning narrative explicitly flags it and routes coaching accordingly.

### Dashboard Toolbar (top-right)

Three icons live in the top-right toolbar:

- **🔔 Notifications** — opens the Notifications settings page. Its **Daily morning report** has a **Format** picker: **Teaser** never shows the score; **Full readout** always does; **Auto** (the default) keeps the score out of the push until you have said how you feel that morning, until you have 30 nights of readings, and while Show Previews in iPhone Settings → Notifications is set to Always, so it usually sends the teaser: the score never reaches you before the feeling question or onto a Lock Screen that shows previews.
- **📤 Send Report** (paperplane icon) — menu offering:
  - **Send recovery report** — opens **Reports** on your newest Recovery report.
  - **Send daily report** — opens **Reports** on your newest Daily report.
  - **Send workout report** — opens **Reports** on your newest Workout report.
  - **Browse all reports** — opens **Reports** on its Recovery list.
  Each report is previewed, emailed or copied from its page there (see *Reports*).
- **✨ Ask Flo** (sparkles icon, shown while the AI Assistant is on) — one-tap shortcuts to common Flo questions:
  - *Why is my score this?*
  - *Should I train today?*
  - *What changed from yesterday?*
  - *Open AI Assistant…*

  Tapping any of the questions auto-sends it and switches to the Flo tab. The "Open" entry just navigates without sending.

### Before Your First Reading
With no readings yet, a **Get started** checklist (Pair device, Connect Apple Health, Take your first reading) replaces the chips and strip; its **Take your first reading** row opens the Record tab.

---

## Detail Views

### HRV Detail View
- **Hero**: last night's RMSSD with a label and a line comparing it with your baseline. The label (Excellent / Good / Fair / Low) comes from how far ln(RMSSD) sits from your own baseline. Before you have a baseline it falls back to absolute RMSSD: Excellent 60+ ms, Good 45-59, Fair 30-44, Low under 30.
- **Min / Avg / Max HR** strip
- **Autonomic capacity**: peak RMSSD, peak SDNN, peak total power and window HR
- **Trend analysis**: Mean HR, RMSSD, SDNN and Stress index against your 30-day average
- **HRV waveform (RR intervals)** and **Poincaré plot**
- **Beat consistency**: overnight beat-to-beat deviation from your own range
- **Advanced metrics**: Time, Frequency, Nonlinear, ANS and Quality tabs
- An artifact banner when more than 10% of beats were corrected

### Sleep Detail View
- **Header**: the sleep that counts toward the score. With a qualifying daytime nap that is the night plus the nap: the total leads (for example "6h 29m"), the line under it splits it ("4h 13m night + 2h 16m nap"), and a last line names when the nap ran and that it came from Apple Health.
- **Sleep Score Card**: Composite 0-100 score using six weighted sections:
  - Duration (25%) — hours slept, including a qualifying daytime nap, vs your typical sleep target
  - Efficiency (20%) — percentage of in-bed time actually asleep
  - Sleep stages (20%) — deep sleep (10%) and REM (10%), graded against age-adjusted norms when your age is set, otherwise against 20% deep and 25% REM
  - Fragmentation (15%) — how often the night is broken up
  - Cycles (10%) — full ~90-minute sleep cycles completed
  - Architecture (10%) — how much deep sleep falls in the first half of the night and REM in the second
  - A night much shorter than your target is capped (at most 90, falling toward 60), so strong efficiency can't hide a short night
- **Sleep Duration Card**: Hours slept vs your typical sleep goal
- **Sleep Window Card**: Wall-clock start and end of the sleep window, with the span between them shown in the middle in hours and minutes. Time in bed and awake time are reported separately in the header cards — the Sleep Window card is specifically the bookend times and how long that interval was. For split nights the card shows segment count.
- **Adjust Sleep Button**: Opens a dedicated adjustment screen (see below)
- **Sleep Stages Card**: Visual bar showing deep/light/REM/awake breakdown with percentages. Stages come from Apple Watch via HealthKit when available, or are estimated from chest strap RR data when no Watch sleep exists.
- **Key Metrics Grid**: Efficiency, awake time, sleep time, time in bed, sleep latency
- **Vitals**: the night's vitals status (Normal / Watch / Elevated) over a row of four values:
  - **Resp**: respiratory rate, breaths per minute
  - **SpO₂**: blood oxygen percentage
  - **Temp**: wrist temperature, as the change from your baseline
  - **Sleep HR**: the strap's heart rate during sleep
  - Tap to open the Vitals Detail View
- **Quality Check Card**: Checkmarks comparing each metric to targets
- **Sleep Insights Card**: Auto-generated tips based on your data

#### Adjust Sleep Screen

Tap **Adjust** on the Sleep Detail View (or **Edit sleep** in its options menu) to open the sleep timeline editor.

- **One timeline** shows every sleep segment of the night, color-coded by stage. **Tap a segment** to select it.
- **Drag a selected segment's handles** to move when it starts or ends. A boundary never crosses into the neighbouring segment, and edits snap to whole minutes.
- With a segment selected, the toolbar offers **Split** (with a preview of the cut), **Carve Awake** (marks a range as awake), **Merge** and **Delete**.
- **Long-press the timeline** to add sleep the recording missed. Sleep you add counts toward your total but has no stage detail (no deep or REM).
- **Stage pills** (Deep, Light, REM, Asleep, Awake) recompute live as you drag.
- The **Total Sleep** summary shows your adjusted total and a signed change from where you started (for example "+12m").
- **Undo** steps back through your last 5 edits; **Reset** returns to where you started; **Refresh from Apple Health** pulls the latest sleep from Health and discards your current edits (it asks first when you have made any). Tap **Done** to keep Health's night: it replaces the stored sleep, and the night counts as unedited again, so later Health updates reach it.

Tap **"Done"** to accept your adjustments or **"Cancel"** to discard them (it asks first when there is anything to lose, and the sheet cannot be swiped away then). **Saving an adjustment automatically rescores the session** — your recovery score updates to reflect the new sleep boundaries.

> Opening the app does not rewrite historical sessions' sleep data. Only sessions you explicitly edit here are mutated.

### Training Detail View
- **ACR Card**: Large ACR value with zone label and gauge bar
- **Training Metrics Card**: ATL, CTL, TSB display with coaching-style messages aligned to actual scores
- **ACR labels** (descriptive, not risk verdicts):
  - **Below your usual** (<0.8)
  - **Maintenance** (0.8-1.0)
  - **In range** (1.0-1.3)
  - **Above your usual** (1.3-1.5)
  - **Sharp increase** (>1.5)
- **Monotony & Strain**: The app also tracks Foster's Monotony (how repetitive your training pattern is) and Strain (total load amplified by monotony). High monotony with high strain surfaces a banner suggesting you mix intensities — it's observational context for planning, not a score component.
- **Recent Workouts Card**: List of recent workouts with type, date, duration, training load (LOAD, on the TSS scale)

### Vitals Detail View
- **Status Banner**: Overall status (Normal/Elevated/Warning)
- **Vitals Score Card**: Score circle with quick stats
- **Expandable Cards** for each vital:
  - Resting Heart Rate
  - Respiratory Rate (with 7-day baseline comparison)
  - Blood Oxygen (SpO2)
  - Wrist Temperature (actual temperature with 7-day baseline deviation note)
- **Explanation Card**: Tips about recovery vitals
- The screen refreshes when Apple Health delivers new vitals

---

## First Launch (Onboarding)

On a brand-new install the first thing you see is the **Health Disclaimer**. This is a mandatory, scroll-to-agree gate — the app will not collect or display any data until you accept it. Acceptance is stored **device-local only** (never synced to iCloud), so if you restore onto a new phone you'll be asked to accept it again. You can re-read the accepted disclaimer any time from Settings → About → Health Disclaimer.

A **7-page** onboarding wizard then walks you through initial setup:

1. **Welcome** — Brand splash + "Get started" CTA
2. **What Emuqu does** — Three-card carousel explaining the app's value
3. **Profile** — Birthday, biological sex and body weight, all optional
4. **Sensor** — Scan and pair your Polar device (H10 chest strap or Verity Sense optical sensor — same UI handles both; the Record tab uses whichever you paired). **Skip** moves on without pairing.
5. **Apple Health** — A dedicated permission-priming page. Tapping **Connect** fires the system permission sheet inline; the page handles partial-grant and full-deny states with explicit status cards. Swiping past it counts as skipping.
6. **Backup** — Turn on iCloud sync if you want it (off by default)
7. **You're In** — says the score shows from the first night and is measured against your own baseline from the fourth, with "Take a reading" / "Skip — show me around" buttons.

Pages 1 to 6 are skippable. There is no disclaimer page in the wizard: you agreed to it before onboarding started. If you kill the app before tapping a button on page 7, onboarding reappears on next launch. Existing users upgrading from an older version skip onboarding automatically.

### What onboarding does NOT capture (set these later in Settings)

The wizard collects just the minimum needed to render the first dashboard. For accurate zones, training load, and recovery scores you'll want to visit **Settings → Biometrics** (and **Settings → Profile** for units) at least once to set:

- **Max heart rate** — falls back to 208 − 0.7 × age (Tanaka) if not set, or to 180 without a birthday. Override with a known lab or field-test value for accurate zones and TRIMP.
- **Resting heart rate** — auto-estimated from HealthKit over time, but a manual value from a lab / watch nightly-low is more accurate and feeds the HR-reserve denominator.
- **Lactate threshold HR (LTHR)** — falls back to 0.88 × max HR (never below 120). Set this to a lab value or a field-test result for accurate HRSS. The α1 aerobic-threshold estimate a workout shows is not your LTHR; it sits well below it.
- **Body weight** — if you skipped it on the Profile page. A workout's calories use the weight in effect on the workout's date: your Settings weight once you have set one, otherwise your Apple Health weight history. With neither, calories use 75 kg.
- **Units** (Settings → Profile → Units) — one Distance & Pace picker (metric or imperial, which also sets elevation) and a Temperature picker. Distance and pace follow your device region until you change them.

The Fitness tab and overnight-session scoring all work without these, but the numbers get more accurate the more of them you fill in.

---

## Record Tab

Collect HRV data from your Polar device (H10 or Verity Sense).

### Session Type Selection

The Record tab uses a session-first flow — you pick your session type before connecting:

- **Extended** — Overnight or multi-hour sleep recording
- **Quick Reading** — 2, 3, or 5 minute daytime spot check

The default is Extended. After selecting a session type, the connection and recording controls appear.

### Connection Section

**When Disconnected:**
- **Known devices list** — Shows previously connected Polar devices with device icon, name, and ID. Tap any device to reconnect.
  - *Swipe left* on a device to reveal a delete button for removing it from the list
  - *Long press* a device for a context menu with "Remove Device" option
- **"Scan for Devices"** button — Discover new Polar devices nearby
- Instruction: "Put on your Polar device and ensure good sensor contact"

**When Scanning:**
- Shows progress spinner with "Scanning for Polar devices..."
- Lists discovered devices with signal strength (dBm)
- Tap a device name to connect
- **"Stop Scanning"** button. A scan also stops on its own after 20 seconds, and when you leave the screen.

**When Connecting:**
- Shows progress spinner with "Connecting..."

**When Connected:**
- **Device Info Panel** (always visible):
  - Device type and name
  - Battery level with color coding (green/orange/red)
  - Estimated battery life for Verity Sense (~30hr from full)
  - Firmware version
  - H10 memory status (stored session or empty)
  - Last connected time
- Live heart rate display with pulsing animation
- **"Disconnect"** button
- Recording status indicator if active

**Battery Warnings:**
- **Critical (<10%)**: Recording is disabled with a red warning
- **Low (10-20%)**: Orange advisory shown but recording still allowed

### Tag Selection
- Horizontal scrollable row of system tags (Morning, Post-Exercise, Recovery, Evening, Pre-Sleep, etc.), followed by any custom tag you have selected
- Tap tags to select/deselect
- **"More"** button opens full tag picker sheet with all system and custom tags

### Extended Recording (Overnight / Multi-Hour)

For overnight HRV monitoring during sleep:

**Starting a Recording:**
1. Connect your Polar device before bed
2. Select any tags you want (Morning tag is auto-added if the recording ends between 4–10 AM)
3. Tap **"Start Extended Recording"**
4. The screen locks normally — the sensor's Bluetooth stream keeps the recording running in the background

**While Recording:**
- Shows moon icon with "Recording..."
- Displays elapsed time (HH:MM:SS format)
- Shows live heartbeat count (updates in real time as beats are received from the sensor)
- Shows current BPM
- Message: "Bluetooth keeps the recording running while your phone is locked. Don't force-quit the app."
- Instruction: "Tap 'Get Reading' when you're ready to analyze"

**Pausing & Resuming (Split Sleep):**

If you wake up in the middle of the night and want to go back to sleep later:

1. Tap **"Pause"** — the recording stops, a full analysis runs, and the segment is saved immediately (your data is never at risk)
2. A score preview card appears showing your RMSSD, readiness, and HR with "Your data is saved"
3. You can leave the app, close the screen, or do whatever you need
4. When you're ready to resume, open the Record tab — if the paused session is within your merge window (see Settings → Sleep → Combine Segments), a **"Continue Recovery"** card appears with your score and a resume link
5. Tap **"Resume"** — a new linked segment starts with hybrid recording, chained to the original session
6. The linked segments' HRV data is combined into one analysis for the night (see Multi-Segment Recovery above)

**Auto-finalize:** If the strap's battery drops to 5% or lower while paused, the night finalizes automatically. A disconnect while paused doesn't end it — reconnect the strap to resume. If the app is killed mid-pause, pause state is restored from disk on next launch.

**Discarding a Recording:**

If you started a recording you don't want (you started too early, or the strap was on wrong), tap **"Discard Recording"** under the recording controls and confirm:

- **Discard** ends the recording and keeps nothing from it: no score, no saved session, no crash-recovery backup and no iCloud backup. When the strap was also recording to its own memory, that copy is cleared too.
- **Discard and Start Over** does the same, then starts a fresh recording straight away.
- **Keep Recording** closes the prompt and changes nothing.

Discarding a resumed segment removes only that segment; the paused night it continued returns, with Resume and Done. On a paused night, **Discard Night** removes the paused night and the segments it was built from. If the strap's own copy can't be cleared (it is out of range, for example), the app says so; that copy is saved to Lost Sessions when the next recording starts rather than being lost.

**Getting Results:**
- When you're ready, tap **"Get Reading"**
- The app analyzes your data and finds the best analysis window, at least 5 minutes and at least 400 beats
- The full Recovery Report opens automatically once analysis completes — no extra tap required
- If using an H10, device data uploads in the background and silently refines the score if it's better
- Verity Sense automatically disconnects after the session to prevent battery drain

**Analysis Window:**
- The app automatically selects the optimal window for HRV analysis: at least 5 minutes and at least 400 beats, about 6.7 minutes at 60 bpm
- Uses the window selection method set in Settings (default: "Best Recovery (Default)")

### Quick Reading Section (Spot Check)

For daytime 2-5 minute readings:

**Starting:**
- Choose duration: **2 min** (Basic) | **3 min** (Standard) | **5 min** (Full)
- Sit still and relax during recording

**During Recording:**
- Countdown timer showing remaining time
- Progress ring with live HR in center
- Breathing mandala for coherence (breathe with it for better results)
- **Voice guide** — Toggle on/off for spoken "Breathe in" / "Breathe out" cues
- Stats row: Beats collected, elapsed time, average RR interval
- **"Stop Early"** button available; a reading with at least 120 beats is still saved

**After Recording:**
- "Reading Complete" card shows RMSSD, HR, and Readiness/SDNN
- **"View Full Report"** button opens detailed results
- **"Done"** button saves and resets
- Verity Sense automatically disconnects after the session

### Data Quality Verification
After recording completes, shows:
- Quality badge (Good/Issues Found)
- Analysis window duration
- Quality score percentage
- Artifact percentage (<10% is good)
- Clean beats count (200+ is good)
- Any errors or warnings

### Results Preview

**For Extended Recordings:**
- The full Recovery Report opens automatically once analysis completes
- Shows RMSSD, Readiness score, HR, sleep data (if available), training load, vitals, and overnight charts
- **"Done"** button saves the session. **"Discard"** button rejects it, after asking (see *Notes Section* below).
- If H10 device data improves the score, an upward arrow indicator appears on the readiness card

**For Quick Readings:**
- "Reading Complete" card
- Shows RMSSD, HR, Readiness/SDNN
- **"View Full Report"** button
- **"Done"** button

### Data Recovery

**If your device has stored data from a previous session:**
- "Data Found on [Device Name]" alert appears
- **"Recover Data"**: Downloads and analyzes the stored session
- **"Delete from [Device Name]"**: Deletes the recording from the device, after
  you confirm. The app never saved it, so this removes the only copy; a
  recording still running is stopped first. The card shows the delete working
  until the strap answers. A strap that hasn't finished setting up is not
  asked: Emuqu says so. Heart rate can show before setup finishes, so wait a
  minute and try again.

**If fetch fails:**
- "Data Fetch Failed" alert
- Data is still safe on the device
- **"Retry Fetch Data"** button
- **"Dismiss"** button

**If the app crashed mid-recording:**
- On the next launch a **Session Interrupted** alert names the session
  type and when it started, and says your data was backed up.
- **Resume** — picks up from where you left off (offered only while the
  session can still be resumed).
  When the night also records to an H10's own memory, the strap keeps
  recording while the app is closed. Its copy of that time is saved when
  the night resumes, and joins the night once you finish and save it.
- **Save as Complete** (or **Save to Archive** when the session can't be
  resumed) — saves whatever was captured to your archive.
- **Dismiss** — stops the alert coming back for that session. Nothing is
  deleted: the backup stays on your iPhone, and you can still restore it
  from **Settings → iCloud & Data → Recover Lost Sessions**.
- For an interrupted workout the app may already be recovering on its own
  at launch. **Resume** and **Save** then wait for that, up to two and a half
  minutes in all: once it is saved, the app says so ("Saved to your
  archive."); if it is still being recovered, the app says it will be in your
  archive when that finishes, and to recover it from **Recover Lost Sessions**
  if it is not.

**If iOS closed Emuqu during a night:**
- iOS sometimes closes an app in the background, for example when another
  app needs the memory while your phone is locked. When the strap is still
  on and connected, iOS can reopen Emuqu in the background for it. The
  night then carries on by itself: what was recorded is kept, the recording
  picks up again, and the strap's own copy of the gap (on an H10 recording
  to its memory) joins the night when you finish it. There is no alert;
  the Record tab shows the night recording when you open the app.
- If the strap does not reconnect within a minute, nothing changes and the
  **Session Interrupted** alert offers the night at your next launch. If
  the night was saved but the recording could not pick up again, it waits
  paused on the Record tab with **Resume** and **Done**.
- This needs Bluetooth already allowed, a night that stopped recording
  less than six hours ago and that you did not end or dismiss, and Emuqu
  unlocked (purchase or trial). If you open Emuqu yourself before the night
  picks up again, the **Session Interrupted** alert asks you instead. It
  does not happen after you force-quit Emuqu from the app switcher: iOS
  does not reopen an app you closed yourself.

---

## Flo Tab (the AI Assistant)

The ✨ **Flo** tab opens an in-app chat with one of six AI providers. Flo answers from your real numbers, not guesses. Every message carries the current time and your training-load headline numbers. With **Apple Intelligence**, which runs on your iPhone, it also carries your recovery context (today's and yesterday's sessions, the last 14 days, baselines, 7-day and 30-day trends, and your morning feeling). A **cloud model** gets a short block with your latest reading (recovery score and tier, RMSSD, SDNN, heart rate, overnight heart rate, sleep time and efficiency, the score's note, and Emuqu's analysis of it: likely causes, findings, suggestions and trend), the previous reading's score, RMSSD and heart rate, your location during a live workout, and the facts saved to its memory, and looks up anything else it needs with tools (see *How the assistant fetches your data* below), so beyond that block only what it asks for is sent to that vendor. During a workout with an interval plan, the coach's AI-worded interval calls also send your live heart rate, pace, power, α1, location and weather to the selected model without you asking, and its heart-rate recovery line after a workout sends those recovery numbers.

> **Naming.** Flo is the chat assistant in this tab. **Coach** is the audible mid-workout observational voice (different subsystem; you'll hear "Coach here" instead of "Flo here" the first time it speaks during a workout). **Flo Report** is the auto-generated daily/weekly email. All three are the same model + history surface; what differs is the rendering channel.

### Adaptive Routing — Quick / Auto / Deep / Manual

Routing only acts while **Apple Intelligence** is the selected model. Pick a mode in **Settings → Flo → AI routing**. With any other model selected, every turn goes to that model and the routing picker is disabled.

With Apple Intelligence selected the chat has no text field: you ask by tapping one of the suggestion chips, or by voice. Voice turns skip the tiers (see *Voice and action requests* below), so the modes below decide where the suggestion-chip questions go. Free typing, and so typed requests like "email this", needs a connected cloud model selected, and then routing does not apply.

The footer under the picker:

> "Routing applies while Apple Intelligence is the selected model. In Quick, Auto and Deep, voice turns and web searches go to a cloud model whose data-sharing notice you've accepted, if you have one. Manual keeps every turn on the selected model. If the model a turn goes to fails, Auto and Deep may answer with another model whose notice you've accepted, and Quick with Apple Intelligence; Manual and a selected cloud model never switch."

- **Quick** — questions are answered on the iPhone by Apple Intelligence. May refuse complex multi-week analyses (Apple's safety filter occasionally blocks health-adjacent prompts).
- **Auto** — **session-sticky** with **capability-axis classification**. An on-device classifier asks four binary questions of every message:
  - **Does it need a tool?** ("email this", "save this route", per-workout deep-dive). Apple Intelligence runs the app's tools itself, so this alone keeps the question on Apple.
  - **Does it need the web?** (weather, news, product recommendations)
  - **Does it need historical depth?** (trend over 8 weeks, since I started)
  - **Does it need speculation?** ("predict next week", "what if I rest")

  No web, history or speculation flag → Apple. Any of those → xAI Grok, then DeepSeek: the first of those you've added a key for and whose data-sharing notice you've accepted. With neither, the turn stays on Apple. Each axis is read from on-device phrase patterns, in English and the app's other languages; a remark like "the weather was perfect yesterday" asks for nothing and stays on Apple.

  Tier persists once chosen so the conversation doesn't drift mid-thread. Within the first **3 settling turns** the proposed tier is taken as-is; after that the session sticks to the higher tier unless a message scores zero capability flags (clean lookups can drop back to Apple).
  - **Adversarial-spend cap.** After 50 Deep turns in a day that go to a cloud model, further Deep turns are marked as Auto for the rest of the day. While Apple Intelligence is selected, Auto and Deep use the same Grok or DeepSeek model, so the cap does not move those turns to a cheaper model or keep them on the device.
- **Deep** — every turn goes to the same consented Grok or DeepSeek model Auto would use; Apple when you have neither. Same daily cap.
- **Manual** — every turn goes to whatever you picked in the model picker.

**Voice and web searches.** In Quick, Auto and Deep, voice turns and web searches, which Apple can't run, go to the first cloud provider whose data-sharing notice you've accepted, whatever the mode. With none accepted they stay on Apple. Sending email, adding a contact, directions and saving or renaming a route are carried out on Apple. Voice keeps one model for the whole conversation so it doesn't drift between models mid-sentence.

If no cloud model is set up, every mode answers on Apple Intelligence, and Settings says so.

**Model-name earcon.** When voice mode begins answering you'll hear "Flo here. Sonnet." / "Flo here. Apple." / "Flo here. Haiku." — the last word is the active model. So you always know who's actually talking.

**Deterministic shortcuts.** ~30–50% of voice queries are routine factual lookups ("what's my recovery score", "how did I sleep last night", "what's my RHR"). Flo answers those from a hand-curated 14-pattern catalog **without** an LLM call — zero tokens, zero cost, ~50 ms. Anything ambiguous, anything needing a tool, anything in the speculation/medical/web band falls through to the LLM. The catalog covers: recovery score / RHR / RMSSD today, last night's sleep duration / stages / latency / efficiency, last workout summary, "have I trained recently", body weight, max HR, LTHR, total session count. During a workout it also covers the workout's own pace, average pace, speed, distance, time, last mile or kilometer, cadence, climb and heart-rate zone.

**Alerts and lists by voice.** In English, Flo also sets a workout alert ("tell me if my heart rate goes over 150", "let me know when I hit 5 miles") and keeps your lists ("add milk and eggs to my grocery list", "take eggs off my list", "what's on my list", "start a packing list") without a model. It asks you a question first, and saves only when you answer yes. On any model, a reply in English that says it saved or changed something it didn't is replaced with one that says so.

**Tier-indicator dot.** Each assistant chat bubble shows a small colored dot (6 px, just below the model badge): **sage green** = Apple/Quick (on-device), **blue** = Auto tier, **purple** = Deep tier. Manual-mode and voice-bypass turns show no dot.

**AFM prewarm.** When routing might land on Apple (Quick / Auto / Manual-with-Apple-selected), the chat ViewModel fires `LanguageModelSession.prewarm()` at `.utility` priority during init so the KV-cache is resident before your first message. First-answer latency drops from ~1.5 s to ~300 ms on A17 / M-series chips.

**Cache-health card.** Settings → Troubleshooting → **AI cache health** shows the prompt-cache hit ratio for every cloud provider you've used (cumulative + last-10-turn), so you can see whether your message structure is helping the cache. All on-device — never sent off device.

### First Use

A one-time disclaimer explains:
- **Apple Intelligence** runs on this iPhone — your recovery data and questions stay on the device. Only a web search or place lookup it makes goes out, to that service.
- **Connected models** (Claude, ChatGPT, Gemini, Grok, DeepSeek) require your own API key and send your data to that vendor when used. Their privacy policy applies; Emuqu cannot control what those services do with your data or everything they say. DeepSeek and Gemini, which may train on what they receive, are not sent anything Emuqu reads from Apple Health or your iPhone's pedometer, nor the barometer's second-by-second readings. They do get the elevation gain and loss, grade and climbs Emuqu works out from the barometer, which measure the terrain, not you. Each model's data-sharing notice lists what it will see.
- **Filtering and reporting (every model):** replies are kept only in the chat on your iPhone — Emuqu has no server and keeps no other copy. Before a reply is shown or spoken, the app removes sentences that make diagnostic claims or contain offensive English words, and corrects numbers about your current data that contradict it. To flag a reply, long-press it → **Report response**; it opens a pre-filled email to the developer that you can review before sending.
- AI responses are informational coaching, not medical advice.

Tap **I understand — continue** once. You won't see this again unless you wipe app data.

### Choosing a Provider

The model picker at the top of the chat shows the active provider + model. Tap it to open **Choose model**, which lists each provider's models; tap one to switch. When the selected model cannot answer (no Apple Intelligence and no API key, or its provider is switched off in Settings → Flo) and no other model can take over, the Flo tab shows a **Set up Flo** screen instead of the chat, with an **Add an API key** button that opens Settings → Flo. Available providers:

| Provider | Cost | Where it runs | Required |
|----------|------|---------------|----------|
| **Apple Intelligence** | Free | On-device (iOS 26+) | Apple-Intelligence-capable device |
| **Claude** (Haiku 4.5 / Sonnet 4.6 / Opus 4.7) | ~$0.005–$0.20/msg | Anthropic servers | API key |
| **ChatGPT** (GPT-6 Luna / GPT-5.4 mini / GPT-5.4) | ~$0.001–$0.20/msg | OpenAI servers | API key |
| **Gemini** (3.5 Flash-Lite / 3.8 Flash / 3.1 Pro Preview) | ~$0.001–$0.10/msg | Google servers | API key |
| **Grok** (Grok 4.3 / Grok 4.7) | ~$0.005–$0.20/msg | xAI servers | API key |
| **DeepSeek** (Flash / V4 Pro, thinking mode off) | ~$0.001–$0.01/msg | DeepSeek servers | API key |

Add API keys in **Settings → Flo**. Keys are stored in the iOS Keychain on this device only and are never synced to iCloud.

### The Chat Screen

- **Top bar**: model picker chip + Stop button (during streaming) + ⋯ menu (Export chat, Refresh data context, Clear conversation).
- **Voice toggle** (top-left): mic icon that starts continuous voice conversation. Different from the dictation mic next to the text field — see *Voice conversation mode* below.
- **Pre-fab questions**: 10 suggestion chips above the input. Tap to send instantly.
- **Input row** (paid models only): text field, dictation mic button, send button.
  - Apple Intelligence path: the text input is replaced with a caption — Apple is best for the structured pre-fab questions due to its content guardrails.
- **Typing indicator**: dots with the provider's avatar appear while waiting for the first token.
- **Streaming response**: tokens appear as they arrive. Markdown (`**bold**`, lists, `code`, links) renders properly.
- **Auto scroll**: the chat lands at the bottom when you open the tab and on every new message.

### How the assistant fetches your data (tool use)

Every provider — Apple Intelligence included —
uses **tool use**. Instead of receiving a big dump of your archive
with every message, the system prompt lists every available data
lookup as a callable **tool**, and the model calls the ones it needs.
Your sessions, sleep, training load, and profile are fetched on
demand, locally on your iPhone, and handed back to the model as
structured JSON. The model then composes the answer.

Why it matters:

- **Faster.** The prompt is small and byte-identical every turn, so each
  provider's prompt cache hits from turn 2 onwards, so long chats
  stay fast.
- **More correct on specific questions.** The model asks for exactly
  the fact it needs ("the session on April 21") rather than skimming a
  flat text dump and approximating.
- **Bounded cost.** Your full archive is not uploaded on every send.
  Only the specific fields the model looks at cross the wire (and on
  Apple Intelligence, none of them do; a place or directions lookup
  still sends your position to Apple Maps or OpenStreetMap).

Hard cap: 8 tool calls per question. If the model keeps retrying a bad
argument it'll hit the cap, receive synthetic "missing" results, and
compose a brief failure response.

Apple Intelligence's 4K context window is tight, so before each send
the on-device transcript is **trimmed** — the oldest user/assistant
turn-pairs get dropped (verbatim, never summarised) once the
conversation reaches 70% of the window. The most recent user turn is
always preserved. If a long historical analysis needs the full
transcript, switch to a cloud model.

The on-device session is cached across messages so follow-up
questions feel snappier — only the first message in a sitting pays the
warmup cost. It is reused only while the last question and answer in the
chat are the ones that session gave (after a regenerate, for example, a
fresh session starts), and it rotates after 20 turns to keep the KV-cache
healthy.

### What the AI can do beyond reading your data

A small set of `[ACTION]` tools let the AI act on your data, not just
read it. The AI will only invoke these on explicit, unambiguous
instruction — never inferred — and always reads the result back to
you for confirmation. Before it saves anything (a memory fact, a saved
note or list, an email contact, your address, a route's new name), the
app shows you what would change and changes nothing until you answer
with a plain yes, even when you said the words yourself. A yes that
adds anything else ("yes, maybe later") cancels it. An email draft or a
new contact is staged only when your latest message asked for it:

- **Saved routes** — rename one ("rename Daily 1 to Morning Loop"),
  save a recent workout to your library ("save my last walk as Long
  Loop"), or follow a saved route. Listing routes is a plain read.
- **Navigation** — "lead me back to where I started" / "route home" /
  "where's the nearest hospital" / "navigate me to the Elm St
  trailhead". Engages a walking route via Apple Maps. Once engaged,
  follow-up questions ("what's next?", "how far now?", "did I miss
  the turn?", "am I there yet?") are answered against your live
  position with no network round-trip — under 10 ms response.
  "Never mind" or "cancel that" clears the route.
- **Location** — read where you are, or take a place you tell it
  ("I'm at the corner of Main St and 1st Ave") and use it for the rest
  of the conversation.
- **Email** — stage a draft and add or remove contacts in its address
  book. iOS's mail composer always presents for review before sending.
- **Memory** — add a fact, remove one, or clear them all.
- **Web search** — only when you've turned it on (see below).

It reads the receipt back ("Renamed Daily 1 to Morning Loop"), shows
you the choices verbatim if several routes share a name, and never
undoes a change on its own.

### Where am I / what's nearby

The AI answers location questions instantly during a workout because
the workout's GPS pipeline keeps a resolved-address cache warm
(road, locality, state, country, plus the **nearest cross street**
via MKLocalSearch — "Main St near 1st Ave"). Outside of a
workout, an ambient location service does the same job whenever the
app is foregrounded. The AI's `location.current` tool reads from the
cache; no more 30-second cold-fetch timeouts when you ask "what
street am I on" mid-walk.

If you're somewhere the geocoder can't resolve (deep wilderness, a
brand-new road, water), you can tell the AI verbally: "I'm at the
corner of Elm St and Hill Rd" — it'll forward-geocode
that and use it for subsequent questions in the conversation.

#### `location_situation` — one-call situational awareness

A single tool bundles everything situational into one response, so the AI doesn't have to chain four separate calls:

- Current address (road, cross street, locality, state, country)
- Heading and speed
- Nearby POIs in five categories — water / restroom / food / parking / medical (via MKLocalSearch, distance-bounded). A category that was searched and came back empty is listed as empty; one whose search failed or timed out is listed as failed, so the AI says it couldn't check rather than "nothing nearby"
- Active route's next-turn instruction (when a route is engaged)
- Journey block — shape (out-and-back outbound vs returning / loop / point-to-point / unknown), direction (toward origin vs away vs stationary), projected remaining seconds
- Recurrence sub-record when the current trail matches a historical pattern — "morning route near Elm St, you've done this 6 times, median 47 min"

The journey block is computed by `JourneyIntelligenceService` from the active breadcrumb trail alone (no new permissions, no new APIs). The recurrence sub-record is computed by `RecurrenceClassifier` against the breadcrumb archive — coarse buckets on (start coordinate rounded to 100 m, four-hour band of the start time), then polyline-signature matching at default 75 m mean per-point offset. Two prior trails in the same bucket are the minimum for a match.

The AI is rule-bound to: **never claim it doesn't know your location, route, or breadcrumbs without calling this tool first**. If the response comes back without a `recurrence` field, the archive simply doesn't have ≥2 prior trails in this hour-band yet — the AI says "I don't see this as a recurring route in your history yet" instead of "I don't have that capability."

#### `location_roads_ahead` — forward-looking road awareness

Separate from `location_situation`, this tool answers "what road am I about to hit / is there a turn coming up" without a destination route engaged. Returns the next 1–3 intersections along your current road with cross-street names and distances, built on the OSM road graph + bearing-aware map matching.

When confidence is high the engine returns a pre-built phrase the AI speaks verbatim ("on Main St, approaching 1st Ave in 220 ft"). When confidence is below 0.4 OR the phrase is null, the AI is hard-coded to say "I don't have road data for this stretch" — it is not allowed to invent a road name. This rule was tightened after a "roads ahead fabrication" incident where an earlier build let the model paraphrase even when the engine bailed.

Works globally wherever OSM has road coverage; degrades gracefully in unnamed-street regions (Japan, Korea, parts of Latin America) by falling back to neighbourhood phrasing.

### Training-load projections — composable AI primitives

Rather than ship one custom tool per scenario question, Flo exposes a small set of general-purpose projection primitives that the AI composes:

- `training.load.snapshot` — read the user's current ATL / CTL / TSB / ACR as starting state.
- `training.project_from($atl,$ctl,$daily_trimp,$horizon_days)` — project ATL / CTL / TSB forward from arbitrary starting state. Returns the final day's values plus key milestones (day 7, 14, 28).
- `training.days_until_converged_from($atl,$ctl,$daily_trimp,$gap)` — days until |ATL − CTL| ≤ gap, from arbitrary starting state. Returns notRecorded when convergence never happens within 60 days (signals the daily load is unsustainable).
- `training.projected_tsb($daily_trimp)` — single-step projected TSB for the live state.

The AI chains these for multi-stage scenarios: "if I keep days with a load of 60 until convergence, then switch to 80, what's my TSB at day 28?" — three primitive calls, one composed answer. No per-scenario custom tool.

### Pre-fab Questions

| Chip | What it asks |
|------|--------------|
| How am I doing today? | Plain-English summary of today's recovery state |
| Why is my score what it is? | Factor breakdown + probable causes (uses your scoring rationale, not guesses) |
| Should I train hard today? | ATL/CTL/TSB analysis + readiness recommendation |
| What changed from yesterday? | Day-over-day delta across HRV, sleep, training, vitals |
| How do I compare to my baseline? | Z-score interpretation against your rolling baseline |
| Was my sleep good? | Sleep-stage breakdown + quality assessment |
| Is my training load okay? | Recent-load-vs-usual-range read + Foster's monotony interpretation |
| What should I focus on this week? | 7-day trend insight |
| Am I trending up or down? | Direction + slope analysis |
| What does my HRV tell you? | Translates RMSSD/SDNN/LF-HF/DFA α1 into plain English |

### Voice Input — two modes

There are two different voice affordances in the chat tab.

**Dictation (the mic icon next to the text field).** Tap to start, speak
your question, tap again to stop. Once the recognizer's final words are in,
the transcript fills the input after anything you had already typed; you tap
Send. One-shot. Good when you want to review and edit before sending.
Speech recognition runs on-device (`requiresOnDeviceRecognition = true`),
even when the chat is going to a paid model.

**Speech recognizer.** Settings → Flo → Speech recognizer picks the recognizer for voice conversation mode. Dictation always uses Apple on-device recognition.

- **Apple Speech (default)** — `SFSpeechRecognizer`. Zero setup, low CPU, immediate. On-device where the language supports it, otherwise Apple's speech recognition service. Solid in quiet rooms; degrades in wind / footfall / traffic and can stall without finalizing in noisy environments.
- **WhisperKit (open-source)** — CoreML port of OpenAI Whisper, English only. Better accuracy in wind / footfall / noise; transcribes per turn, with no live partials. First use downloads a ~150 MB model, a fixed version checked file by file against hashes built into the app (a file that does not match is not used, and voice stays on Apple), then it runs entirely on-device with no API key. Apple stays as the fallback, and is used when the app language isn't English.

Selection switches at the next listening start, not mid-session.

**Voice conversation mode (the mic icon at the top-left of the chat).**
Tap once to open a continuous, hands-free conversation. Speak; the
assistant answers out loud through AirPods / speaker; you interrupt
by speaking. Tap again to end.

Voice conversation is tuned for earbuds + walks — the AI gets an extra
directive to keep replies to 1–3 sentences, no lists or headers. For
full written replies with formatting, use typed input.

#### Interrupting the AI

While the AI is speaking you can interrupt by saying **at least two
words**. One word ("stop!") won't fire — the gate deliberately requires
two to avoid cutting the AI off every time you cough, take a loud step,
or pass a truck. Sustained loud noise alone (wind, traffic) never
triggers an interrupt; only decoded speech does. The phone takes the
AI's own voice out of what the mic hears. A message about self-harm, an
injury or an emergency symptom that interrupts is answered at once with
the crisis or emergency reply (unless the AI is already giving that
reply), so you don't have to say it again.

The mic button (when the AI is speaking) also forces an immediate
interrupt. The chat's **Stop** button does the same — it stops
both the LLM response AND the text-to-speech so you don't keep hearing
an answer you've already canceled.

If voice mode keeps mishearing background noise as speech, or stalls
without finalizing, use the **Send now** button in the voice status pill
(visible while listening). It force-commits whatever transcript has
been captured.

#### Known voice limitations

- AirPods are recommended. On the phone speaker the AI's voice is
  loud at the mic; the phone's echo cancellation removes it, but if the
  AI still cuts itself off mid-sentence, use AirPods.
- Whispers below ~−40 dBFS won't cross the voice-activity threshold and
  won't register as speech. Speak normally or tap **Send now**.
- System interruptions (phone call, Siri, alarm) tear voice mode down
  entirely. You re-tap the mic to resume — we don't auto-resume
  because your context has usually shifted during the interruption.
- Voice is an MVP cut. Expect rough edges. When the AI talks over
  itself, misreads a number, or refuses to stop, tell it so — the
  system prompt is written to respect what you report hearing rather
  than flatly deny it.

### Long-Press Any Message

Context menu options:
- **Remember this** — Saves the message text as one of your own facts in cross-session memory (see below).
- **Copy** — Copies the message text to the clipboard on this iPhone; it clears after 10 minutes.
- **Share** and **Send email** — Hand the message to the share sheet or a new email.
- **Regenerate** (last assistant message only, not while a reply is streaming) — Drops the response and re-runs against the same prompt with the current model. Useful when you switch models and want the new one's take, or the answer was bad. If that model's data-sharing notice still needs accepting, it asks first; with Flo turned off it does nothing and says why.
- **Report response** (assistant messages) — Opens a pre-filled email to the developer.

Remember and Copy take the text as shown, without the pronunciation marks used for speech.

### Web Search (optional, opt-in)

The AI can search a curated whitelist of authority sources for questions
your on-device data can't answer (recent research, manufacturer
firmware, hardware specs, normative ranges).

**Setup:** Settings → Flo → Web Search section.
1. If you've set up Claude (its key added and its data-sharing notice
   accepted), you can skip this step: with no Tavily key, searches use
   your Claude key. The search query alone goes to Anthropic, which runs
   the search, whichever AI provider you're using. Otherwise get a
   Tavily API key — tap the "Get a Tavily API key" link — and paste it
   in, tapping **Save key**. With a Tavily key saved, every AI provider
   searches through Tavily.
2. Flip the **Allow web search** toggle on. It can only be turned on
   once a Tavily key is saved or Claude is set up; without either it
   stays off and says what is needed.

**What it can search** (curated whitelist):
- **Research intent** (default): PubMed, scholar.google, frontiersin,
  intervals.icu, fellrnr, joefrielsblog, alancouzens, Stephen Seiler,
  Marco Altini, Kubios, EliteHRV, HRV4Training, Oura, ACSM, UpToDate,
  Mayo Clinic, Cleveland Clinic
- **Manufacturer intent**: Polar, Garmin, Stryd, Concept2, Wahoo,
  Tacx, Saris, Apple, Zwift official docs
- **Always excluded**: Pinterest, Quora, Yahoo Answers, WikiHow, eHow

**Hard rules baked into the system prompt:**
- AI prefers your own data over web results — never searches for "your
  CTL" when a fact already has it
- Web results are reference material, NEVER medical advice; the AI
  won't synthesise new training/diet/supplement protocols from search
  content
- Source URLs always cited in Markdown link syntax so you can verify
- One search per turn unless you explicitly asked for a survey
- Your own figures stay out of the query: the AI searches the general
  question and compares the results with your data itself. Emuqu
  refuses any query that carries a number (in digits in any script, or
  spelled out in English or another of the app's languages, ordinals,
  decades like "forties", "dozen" and Roman numerals like "XII"
  included), an age band ("teenager", "middle-aged") or a sex (including
  "she" or "his", "pregnancy" or "menopause"). Words are read in the
  languages the app is translated into: a number, age or sex spelled out
  in another language is not recognized. When it refuses a query, Flo
  searches the general question instead and tells you your details were
  kept out

Off by default. Your Tavily key is stored in the iOS Keychain on this
device, never synced to iCloud. Search queries are sent to Tavily, or
to Anthropic when no Tavily key is saved — their privacy policies apply.

### Cross-Session Memory ("What the AI Remembers")

The assistant maintains a persistent list of facts about you that get injected into every conversation across all providers:

- Add manually: **Settings → Flo → What the AI Remembers** → type a fact (e.g., "I'm prepping for a marathon", "I have a stress fracture", "Always answer concisely"). Tap +.
- Add from chat: long-press any message → **Remember this**.
- Auto-add: toggle **Auto-remember things** in Settings. After every response that completes the assistant runs a tiny background extraction pass and lists any new facts it finds under **What the AI Remembers**, each with **Keep** and **Discard**. A fact is remembered only when you tap Keep; the suggestions are gone when you clear the chat, forget everything, switch the toggle off or quit the app. It runs only while Flo is on, with a model that can take a turn and whose data-sharing notice you accepted. Free on Apple, a fraction of a cent on connected models. Off by default.
- Facts you added yourself (typed, or with Remember this) are sent as things to remember about you; facts Flo noted on its own are sent as background it should ask about before relying on.
- At most 25 facts are kept; the oldest go first, and a fact already on the list is not added twice.
- Remove: swipe a fact in Settings, or **Forget everything** to wipe.

Stored on this device only — never sent anywhere except the AI provider you're chatting with at the time.

### Tappable Date Citations

When the AI mentions a date that matches a session in your archive (e.g., "your session on April 14, 2026"), the date renders as a tappable link. Tap it to open a quick-view sheet showing that session's score, HRV, sleep, training, and cached analysis. Read-only — for full editing, open the session from **Dashboard → Recent → View all**.

### Switching Models Mid-Conversation

The chat history carries over when you switch providers. The new model receives the full conversation (truncated to its token budget), the same recovery context, the same remembered facts, and any earlier conversation summary. From its perspective, it has been there the whole time. DeepSeek and Gemini are the exception: they get only the replies, remembered facts and notes written without your Apple Health data, and they keep a summary of their own older turns, separate from the one the other models share.

One nuance: Apple Intelligence has a tighter chat-history budget than paid models. Switching to Apple in the middle of a long chat truncates more aggressively, but the auto-summary of dropped turns still flows through, so context isn't lost.

### Long Conversations

When the conversation grows past the active model's token budget, older turns are dropped from the *send window* (your local chat history is unchanged) and replaced with an auto-summary preamble. The model still sees what was discussed, just compressed. Tap **Clear conversation** in the ⋯ menu to start fresh: it deletes the history, the summary and the chat exports, and an unfinished summary update writes nothing. If something could not be deleted, it says "The conversation couldn't be fully erased. Try again."

### Keyboard Dismissal

Three ways to dismiss the keyboard so the bottom tab bar reappears:
1. **Swipe down** on the message log.
2. **Tap any blank area** in the message log.
3. **Done button** on the keyboard accessory bar (top-right of keyboard).

Sending a message also auto-dismisses the keyboard.

### Cost Notes (Connected Models)

Emuqu does not show real-time cost in-app to keep the UI clean. Token usage is reported by each provider on their dashboard:
- Anthropic, OpenAI, Google: their respective consoles
- Grok: xAI console
- DeepSeek: DeepSeek console

To minimize cost on paid models:
- **Anthropic prompt caching** is enabled automatically — sends within ~5 minutes after the first reuse the cached system prompt at ~10% cost.
- OpenAI, Grok, and DeepSeek do automatic caching server-side; no extra cost optimization needed.
- Apple Intelligence is always free (on-device).

### Known Limitations

- Apple Intelligence may refuse some health-adjacent questions (its built-in safety filter). When this happens, switch to a connected model.
- First Apple Intelligence call has a few-second cold-start (model loading). Subsequent calls are instant.
- With the phone locked or a workout running, Apple limits how many questions its on-device model answers in a row, then pauses it for a few minutes. Flo then sends it nothing until the time Apple gives, answers what it can from your own records, and says when to ask again; in voice it says so out loud, including when an answer is cut off partway. During a workout or with the screen off, Flo also asks Apple for each answer whole instead of word by word, and skips its background summary and number re-check, so your questions get Apple's requests. Each time Flo opens on Apple Intelligence a notice explains this; tap **Don't show again** to stop it. Keeping the screen on, or adding your own AI key, avoids the limit.
- Apple Intelligence uses the same tool catalog as the connected models, so it can fetch specific sessions on demand. But its 4K context window is tight — long conversations get aggressively trimmed, so a deep multi-week historical analysis is still better run on a connected model.
- The Fact Catalog covers sessions, walks, training load, user profile, and recent sleep. Monthly / yearly aggregations are not yet exposed as tools, so "how is my sleep compared to six months ago?" and similar aggregate queries will often come back "I don't have that" (or, worse, hallucinate) until those tools are added.
- Models occasionally still fabricate numbers despite prompt rules. When you catch one, call it out — the assistant is instructed to investigate rather than deny.
- Every Claude model ID is a pinned snapshot. The OpenAI, Gemini, Grok and DeepSeek IDs are names the provider can repoint to a newer model (DeepSeek's `deepseek-flash` moved to V4.1 Flash, for example), which can change answers and briefly disrupt prompt caching. Gemini 3.1 Pro is a preview model: Google publishes no stable Pro, and a preview can change or be withdrawn at short notice.
- Single rolling conversation thread — multi-thread history is not yet supported.
- A date citation links only when it matches a day with a session in your archive; on a day with several sessions, the latest one opens.
- Voice conversation mode is an MVP: wind / traffic / phone-speaker acoustics can occasionally confuse the four-gate barge-in. AirPods recommended. See [VOICE_AND_TOOL_USE.md](VOICE_AND_TOOL_USE.md) for the full list of known failure modes.

---

## History

Browse all your past HRV sessions. Open it from **View all** on the Dashboard's Recent strip. The list loads quickly using in-memory metadata — full session data is only loaded when you tap a specific session.

### Session Type Filter
Horizontal buttons at top:
- **All**: Show all session types
- **Extended**: Overnight sleep recordings
- **Naps**: Shorter sleep recordings
- **Quick**: Streaming spot checks
- **Breathe**: Apple Watch Breathe app readings

### Tag Filter
Scrollable row below type filter:
- **"All"** button clears tag filters
- System tags with color coding
- Tap multiple tags to filter (shows sessions matching ANY selected tag)

### Search
- Search bar at top
- Search by date (as the app writes it in your language), tag name (system tags in the app's language), or notes content

### Session List
Sessions are paginated (10 at a time) and grouped by time period. Scroll to the bottom to load more:
- Today
- Yesterday
- This Week
- Last Week
- [Month Year] for older sessions

**Each Session Row Shows:**
- Session type icon (moon for overnight, clock for quick, etc.)
- Time (analysis window end time for overnight, or session start time)
- Session type badge ("Nap" or "Quick" if applicable)
- Date
- Tags (first 3 shown, "+N" if more)
- RMSSD value (large, right-aligned)
- Recovery score (0-100) with its verdict glyph, colour and a small bar, on the same ladder as the Dashboard (workout rows show duration and sport instead)

### Swipe Actions
- **Swipe Left (trailing)**: Red "Delete" button (a full swipe does not delete; it asks first)
- **Swipe Right (leading)**: Blue "Edit Tags" button, which opens the reading at its tag editor. Offered on readings with an HRV analysis, not on workouts

### Long-Press a Row
Context menu with **Ask Flo about this session** — pre-fills a question in the Flo tab with that session's date, score, and key metrics, then switches to the chat. Works for any session in the last ~30 days.

### Tap Session
Opens the full MorningResultsView in a sheet. If the reading can't be read, the screen says "Couldn't open this reading. Try again."

### Empty State
- Shows when no sessions exist or no sessions match filters
- **"Clear Filters"** button appears when filtering

---

## Trends

Patterns across your overnight readings. Open it from **More → Trends**. Quick spot-checks, post-workout HRV and naps don't feed Trends.

From top to bottom:

- **Tag chips** — "All" plus your tags. Pick one tag to see only readings with it.
- **Range** — 7 / 14 / 30 / 90 days, or All.
- **Overall trend** — Rising, Stable or Falling (or "Building trend" with too few readings), with the count of overnight readings in the range.
- **Metric chart** — pick Recovery, RMSSD, SDNN, Mean HR, Balance (LF/HF), HF Power or Stress. Drag across the chart to read a day's value against your baseline. A ±1 SD band appears once there are 4 overnight readings in the last 60 days.
- **Stats grid** — Recovery avg, RMSSD avg, Heart Complexity and Stress avg, each against your baseline.
- **Insights** — direction of the chosen metric, day-to-day variation and outliers. Trends need at least 3 readings in the view.
- **Calendar** — a Sun–Sat month grid. Each cell is shaded by that day's training load, with a small dot for how you said you felt that morning. Swipe or use the chevrons to change month; weekly totals sit at the end of each row and the month total in the header. Tap a day to list its readings with their headline numbers; long-press a reading to delete it. Open a reading from History. An overnight sits on the morning it ended.

---

## Detailed Report View (MorningResultsView)

Comprehensive recovery report accessed from Dashboard or History.

### Header Section
- "Recovery Report" title
- Session date
- Quality badge (Excellent if artifact <5%, Good otherwise)
- Beat count
- Analysis window info (e.g., "Best 4.9 min window from overnight recording")

### Key Metrics Section
- **HRV card** (half width, beside the Sleep card): RMSSD in ms with a label (Excellent / Good / Fair / Reduced / Low) from how it compares with your own baseline; before you have a baseline, from bands adjusted for your age and sex when set. Tap it to open the HRV detail view, which shows the same label for the night along with heart-rate stats.
- **Sleep card**: tap it to open the Sleep detail view.

### Readiness Section
- "Recovery Readiness" header with info button
- Large gauge (0-10 scale)
- Color-coded score
- Interpretation text

### Training Load Section
*Only appears if training data available*
- ACR gauge with zone indicator
- ATL/CTL and yesterday's load (TSS scale)
- Recent workouts list (if available)
- Tap it to open the Training detail: on today's reading it shows your live training load and keeps it current; on a past night it shows the load as it stood that night

### Analysis Summary Section
- Dynamically generated paragraph summarizing your recovery status

### Analysis Window
*Only for overnight sessions with raw data and reanalysis support*

**Method Dropdown**: A dropdown menu lets you switch how the app picks the analysis window:
- **Best Recovery (Default)** — Picks the most stable, organized recovery window during deep sleep. This is what most HRV apps report.
- **Highest RMSSD** — Finds your highest parasympathetic activity regardless of stability.
- **Highest SDNN** — Finds your highest total heart rate variability (sympathetic + parasympathetic).
- **Highest Total Power** — Uses SDNN as a stand-in for total power, so it picks the same window as Highest SDNN: your highest total heart rate variability (sympathetic + parasympathetic).

Selecting a method first asks you to confirm, because it replaces the night's saved score: it then re-runs this night's analysis, saves the new score and updates all metrics on the page. If the re-analysis cannot run, an alert says so and the score stays as it was. A pick made on today's report is also remembered: every report you open afterwards shows it in this picker, and the Dashboard's re-analyze uses it, even though each of those nights keeps the method it was analysed with until you re-run it. A pick made on a past night re-scores that night only. New recordings are always analysed with Best Recovery.

**Choose Your Own Window**: Tap the "Choose Window" button to enter manual mode. In this mode:
1. The HRV chart shows a hint: "Drag across the chart to analyze that window"
2. Tap or drag on the chart to place a cursor — when you lift your finger, the tooltip and "Analyze Here" button stay pinned so you can tap it
3. Tap "Analyze Here" to preview that window
4. A **Comparing Windows** banner shows **Auto** (the algorithm's pick), **Yours** (your window), and the **Diff** between them, with **Cancel** and **Apply** buttons
5. On the chart, the auto-selected window dims and your manual window highlights in green
6. Nothing changes until you tap **Apply**. Tap **Cancel** to drop the preview, or **Exit** to leave manual mode

**Apply** replaces this night's analysis and recovery score with your window, so it counts toward your trends and baseline like any other night. The automatic pick is kept, and the report shows a **Your Window vs Auto** comparison of the two.

**Provenance**: Below the method picker, the exact time range and sleep segment of the current analysis window are shown.

### Peak Capacity Section
- Highest sustained 5-minute HRV period
- Shows RMSSD value and time

### Session Charts Section

Chart labels adapt to context: "Overnight Summary" / "Heart Rate Overnight" / "HRV Overnight" when sleep data is present; "Session Summary" / "Heart Rate" / "HRV (Rolling RMSSD)" when no sleep data exists.

**HRV Chart** (shown first — primary interaction surface):
- Rolling RMSSD trend throughout the recording
- Analysis window highlighted with time range pill
- When in manual mode, the auto window dims and the manual window shows in green with "Auto" and "Yours" labels
- Tap or drag to explore — tooltip shows RMSSD value and time at cursor position
- After lifting your finger, the cursor pins in place with an "Analyze Here" button
- Tap elsewhere on the chart to move the cursor, or tap "Analyze Here" to run analysis at that point

**HR Chart** (shown below HRV):
- Heart rate trend during the recording
- Sleep stage overlay (if HealthKit data available)
- Analysis window highlighted to match the HRV chart

### Tags Section
- Current tags on session
- Tap to add/remove tags

### Notes Section
- Text field for session notes
- Notes and tag changes are saved when you tap **Done** or close the report (a swipe down included). **Discard** first asks you to confirm, saying what you lose (a night is left out of your baseline and, if it was already saved, moves to the Trash, while a night that was in your history before this recording stays as it was; a quick reading moves to the Trash; an import is dropped unsaved), then throws the reading away, and its tag and note changes with it

### Action Buttons
- **"Export PDF"**: opens **Reports** on this night's Recovery report, where you pick its sections and preview, email or copy it (see *Reports*). A reading that isn't saved yet has no report.
- **"Export RR"**: this reading's beats as a CSV, in the same format as **Settings → Export Data → Export RR Intervals (CSV)**, one row per beat with the recording's start, type, arrival time and removed-beat mark.
- **"Delete"** (if viewing from History): after a confirmation, moves the reading to the Trash. You can restore it from **Settings → iCloud & Data → Trash** for 90 days; after that it is deleted
- **"Reanalyze"**: Re-runs analysis using the current window selection method. Useful when algorithm updates improve scoring. It asks first, because the new score replaces the saved one (the beat data is not changed); if the re-analysis cannot run, an alert says so and the score stays as it was.

---

## Reports

One screen holds every report. Open it from the Dashboard's paperplane menu, **Export PDF** on a morning report, **Share PDF Report** on a workout summary, **Settings → Reports → View All Reports**, or ask Flo to open one. Pick the report at the top:

- **Recovery** — one night: recovery score and its breakdown, RMSSD, sleep, vitals, training load, charts and methodology, from what was stored with the night. **Report Sections** picks what it holds: the **Summary**, **Full Report** and **Sleep Report** presets, or single sections; sections the night has no data for are greyed out. **Generate** opens the report made with them.
- **Workout** — one workout: hero verdict, autonomic and cardiopulmonary analysis, route map, splits and methodology.
- **Daily** — one day with a workout: the morning's recovery summary, sleep, training load and readiness, then a one-page summary of each workout that day. A day with no night before it shows "No morning data" on its first page.

The list covers the last 90 days, newest first. Tap a report to open its page:

- **Preview** — the PDF, with the share button in its corner.
- **Email Report** — always shown. With Apple Mail set up, the mail composer opens with the PDF attached, addressed from **Settings → Profile**: the Recovery report to your recovery recipients, the Workout and Daily reports to your training recipients. Without Apple Mail, your own mail app opens with the same To, Cc and subject and the report's first page as text, and the share sheet opens with the PDF, because iOS attaches files only through Apple Mail.
- **Copy as text** — the report's text on the clipboard. This one copy can reach your other Apple devices through Universal Clipboard; everything else Emuqu copies stays on this iPhone. Every copy clears after 10 minutes.

A report's PDF stays on the iPhone while the app runs, so its page opens it again without remaking it, and is deleted the next time the app starts.

---

## Fitness Tab

The Fitness tab is where you record workouts, get live coaching, and review
the full post-workout report. Chest-strap + GPS gives the most complete
picture; Apple Watch and pure motion-only sessions also work.

### Fitness tab dashboard

When you open the Fitness tab without a workout in progress, you see a
**hero card** for your latest workout. Tap anywhere on the card to open
the full post-workout report. The hero shows:

- Sport badge (icon + activity label) + relative time (e.g. "2 hours ago")
- **Big distance readout** + duration + pace
- **Mini route polyline** traced from the GPS track (no map tiles — fast)
- **Scrollable badge row**: peak HR, elevation gain, α1 average, training
  load (LOAD), HRSS — only renders the badges with real data

Below the hero: workout-count tiles for the past 7/30 days, a passive
activity card (phone-tracked steps/distance; today's split into workout and
passive shows "—" while Apple Health can't be read, rather than 0), the **Get Me Back card**
(see below), and a recent-workouts list. Long-press a recent workout for
**Delete Workout**: it asks first, then moves the workout to the Trash
(restore it from **Settings → iCloud & Data → Trash**). If the move fails,
the tab says so and the workout stays.

### VO2max from your workouts

The **VO2max** card on the Fitness tab estimates your VO2max from ordinary
outdoor walks, hikes, runs and rides with a power meter. It works out the
oxygen cost of each moment from your speed and the grade under you (or
from your power on the bike), predicts the heart rate that effort should
give, and compares that with your strap's heart rate. A hilly route does
not lower the number: a climb counts as the work it is.

- **Setup.** The card first asks whether you take a medication that
  limits heart rate, such as a beta blocker (with its dates), and,
  optionally, your waist and three questions about how you exercise.
  Birthday, sex and weight come from Biometrics settings. While you take
  such a medication the card shows no number and says why; workouts from
  then until two weeks after you stop are not used.
- **The number.** The middle of the estimate, with a range that should
  hold the true value about two times in three. The label says how much
  to trust it: a starting estimate from body data, still learning you,
  estimated, or anchored by a lab or ramp test with its month.
- **Trend.** 12-week and 26-week lines: improving, declining, steady or
  no clear change. Change that came only from body weight is listed
  separately. With no used workout in each of the last two weeks it says
  so instead of calling fitness steady.
- **Last workout.** The card shows the latest workout's useful minutes,
  whether it counted or the plain reason it was not used (too little
  steady effort, heart rate that did not match the effort, missing
  altitude, trekking poles, indoors), and the estimate before and after
  it, such as "Estimate 45.6 → 46.0 (+0.4)".
- **History and details.** A chart of the estimate week by week with its
  likely range, a dot at each workout that counted. **How it got here**
  gives the starting value with its date and what it came from (age,
  sex and weight, plus the waist and activity answers when the estimate
  started from them, or a lab or ramp test on the first day), how many
  workouts were used and not used with each reason counted, the max
  heart rate in use and where it came from, and how much a climb costs
  you compared with the average walker. **Workouts** lists every workout
  the estimate read, newest first: sport and date, used or why not,
  useful minutes, and the estimate before and after it. Tap one this app
  recorded to open its summary; Apple Health workouts don't open there.
- **Older walks.** Walks recorded before the app saved the barometer
  readings have only GPS altitude, which is too rough for the grade
  minute by minute. Every walk recorded now adds the heights of the
  streets it covered to a map kept on your phone, and an older walk on
  those streets takes its grade from that map instead. Walking a route
  again brings in your older walks on it.
- **Grade over a longer stretch.** The grade is worked out over about
  50–60 m of route. Where that is too uncertain, because the altitude
  wobbles or the slope changes sharply, longer stretches are tried, up to
  about 400–480 m, and the first certain one gives the grade, so a
  reading too steep to be real over the short stretch can still give a
  grade over a longer one. A longer stretch must reach both ways along the
  route, so near the start or end of a workout or a gap in it there may
  be no room to widen, and an older walk whose GPS altitude is too
  uncertain overall never widens. A stretch still uncertain is left out. A longer stretch gives the average grade
  over its length, so a short rise or dip inside it counts at that
  average.
- **On the workout summary.** A workout this app recorded shows a VO2max
  card with the same lines: used or why not, useful minutes, and the
  estimate before and after it.
- **Apple Health not answering.** Once setup is done the card says it
  is working out your VO2max. If Apple Health cannot be read (a read
  fails or takes too long), it says so and tries again the next time the
  tab opens, a workout is saved, a setting changes or the phone unlocks.
- **Max heart rate.** When your strap reads above your max heart rate
  setting for about half a minute, the card asks whether to change the
  setting to that number. You decide; zones and training load use the
  new value only if you say yes.
- **Tests.** In **History and details** you can add a lab VO2max (treadmill or bike)
  or a ramp test on a trainer (15 W more each minute until you cannot
  continue; enter the average power of the last full 30 seconds).
  A treadmill lab test can start the estimate before Apple Health has a
  resting heart rate for you; workouts are used once it does.

It runs on the phone, from workouts this app recorded and walks, hikes and
runs Apple Watch saved to Apple Health. A workout this app recorded before
it saved the barometer uses the route of an Apple Watch workout covering
the same time, when there is one; otherwise its own altitude, only when
that altitude checks out. It is a fitness estimate, not a
medical measurement, and has not been compared with laboratory gas
analysis.

### Get Me Back mode

An offline breadcrumb trail plus a compass arrow that points in a
straight line (the bearing) to where you started. The arrow does not
lead you back along the path you walked — it points at the start. Tap **Get Me Back** to
drop a pin where you start; the app captures fixes every 30 s OR 25 m
of movement. Tap **Open** later to see a compass arrow physically
pointing back to the origin — hold the phone flat, rotate your body
until the arrow points up the screen, walk that direction.

Honest about accuracy: the arrow visually fuzzes when GPS is poor
(canopy, urban canyon) and disappears entirely above 100 m of
horizontal accuracy with "Wait for a better fix" — never projects
false confidence. Atomic save on every fix means it survives a crash,
a kill, or a phone-locked-in-pocket day-long use.

Buttons inside the navigation view:
- **Talk to AI** — opens voice chat. The AI sees `breadcrumb.active`
  so it can reason about the trail ("how far back is the trailhead?",
  "should I turn around now?", "what direction is home?").
- **SOS** — confirmation alert that calls the emergency number of the
  country you are in (911 in North America and the Philippines; 999, 000,
  111, 119, 120 or 193 in a few other countries; 112 elsewhere). When the
  app can't tell which country you are in, it dials 112, or 911 if your
  phone's Region uses 911. The alert also has guidance on
  Emergency SOS via satellite, which may work on iPhone 14 and later in
  supported countries and regions with a clear view of the sky.
- **Clear** — three-way alert: Keep going / End and save (stops the
  arrow and keeps the trail in your history, where Flo can say where it
  started) / Discard (permanent delete).
- **Settings disclosure** — brightness slider that reverts when you
  leave the screen. Drag down to save battery in daylight.

**Auto-archived workout trails.** Every GPS-bearing workout's track
is saved to the breadcrumb archive automatically when the workout
ends — labelled "Run on Apr 29, 8:13 AM" etc. So you can ask the AI
"where did I park for my morning run?" without having engaged Get Me
Back beforehand. Flo can say where an archived trail started, but a
walking route back leads only to the start of the active Get Me Back
trail. Up to 50 trails kept; oldest evicted.

### Starting a workout

When you tap Start, paired secondary sensors auto-reconnect: a
previously-paired Polar strap (H10 or Verity Sense) reconnects via
its remembered peripheral ID, and a previously-paired Stryd footpod
reconnects in parallel. You don't have to dig through Settings to
re-pair every session. After the workout ends, the strap stays
connected for the post-stop HRR window (~120 s) so the 1-min /
2-min HR drops capture cleanly, then disconnects automatically.
Footpod disconnects the moment the workout ends.

1. Pick a sport — Run, Trail Run, Walk, Hike, Ride, Indoor Ride, Treadmill,
   Row, Air Bike, CrossFit.
2. Heart-rate source is automatic — your strap when one is connected or
   paired (it reconnects in the background while the workout starts),
   otherwise Apple Watch.
3. Optionally set a **target HR zone** (1–5). The voice coach does not
   speak up when you drift out of the zone; ask it "am I in my zone?"
   for an answer.
4. Optionally pick a **structured interval plan** — the coach will announce
   each step as it starts.
5. Optionally add **ambient-coach thresholds** — pre-declare cues in
   plain words ("HR over 135", "tell me when 30 minutes have passed",
   "over 90% of FTP", "1000 feet of climb", "8 percent grade", "5 km").
   The coach stays silent (your audiobook keeps playing) and only ducks
   in when a threshold breaches past its debounce. Each threshold has its
   own debounce + cooldown so it never nags. Supported: heart rate (bpm),
   power as % of FTP, elevation gain, grade, elapsed time and distance.
   With imperial units (Settings → Profile → Units), a distance or climb
   cue is spoken in miles or feet.
6. Optionally bind a **route** — three ways to do this:
   - **Discover trails near me** (the big terracotta button) searches
     OpenStreetMap for hiking / mountain biking / road cycling trails in
     a radius you pick (2–50 km), filtered by length and difficulty.
     Results show a map preview, length, distance from you, and a
     colour-coded difficulty badge. Tap "Use this trail" — it binds as
     today's route AND saves to your library so the road-name
     enrichment fires before you start.
   - **Load GPX** — import a one-off GPX file from Files / iCloud /
     anywhere.
   - **Saved routes** — recognised automatically once you've covered
     ~500 m of GPS movement matching one in your library (in either
     direction).

   With a route bound, the AI coach gets the full topography (climbs
   ahead with road names + grade + length, peak altitude, total ascent
   remaining) and can speak about it precisely — "the climb on Hill
   Rd in 0.4 miles" instead of "a climb ahead."

### Live road context

Whenever you're outdoors with a GPS fix, Apple Maps (its map data first,
then Apple's geocoder) turns your position into a street name + city + state after ~15 m of movement
or 60 s, whichever comes first, so a corner turn shows up quickly. After
8 failed lookups in a row it backs off and retries every 30 s. The AI
coach gets these in its live context, so:

- "What street am I on?" → real answer, not raw coordinates
- "How far to the climb on Hill Rd?" → answered against the
  road-named climb queue
- "You're on Main St in Springfield" → contextual spoken cues

Free, no API key; the lookup goes to Apple's geocoding service. Falls back to silence
when you're somewhere CLGeocoder doesn't recognise (water, deep
wilderness) — never fabricates a wrong street name.

### Power meters

Emuqu treats running, cycling, and rowing power as first-class
metrics:

- **Stryd foot pod** — running power comes over the standard BLE Cycling
  Power service (Stryd uses it despite the name); speed, cadence and
  distance come over Running Speed and Cadence (RSC). Streams running power at 1 Hz.
- **FTMS bike trainers** (Wahoo Kickr, Tacx, Saris, etc.) — pair over BLE
  FTMS. Streams cycling power.
- **Concept2 PM5 rower** — pairs over the PM5 Rowing service. Streams
  stroke rate, distance, drag factor, and instantaneous power.

A sensor that drops mid-workout is reconnected on its own. If the reconnect
keeps failing, Emuqu waits longer between tries (2, 4, 8, 16, then every 30
seconds) until the sensor answers again. A scan for a sensor stops after 20
seconds, and when you close the Sensors sheet.

Set your **running FTP** and **cycling FTP** separately in **Settings →
Biometrics**. Every workout with power records average and peak power,
**Normalised Power (NP)** and **Variability Index (NP / average)**; with an
FTP for that sport it also records **Intensity Factor (IF = NP / FTP)** and
**power-based training load** (`(NP/FTP)² × hours × 100`). Without an FTP,
IF and the power-based load are left out (the app never invents a
denominator) and the summary shows no prompt to set one.

Where they appear: the post-workout summary's **LOAD** tile shows the
power-based load when there is one, with an **HRSS** tile beside it for
the HR-based number; the History calendar's workout row shows NP. IF and
Variability Index are not shown on any screen; Flo can read them when you
ask about a workout.

### My Routes (route library + route-aware coaching)

After any GPS workout, the post-summary shows an **"Add to my route
library"** action. Name it ("Daily 1", "Long loop", "Saturday hill") and
the route is saved. Manage them in **Settings → My Routes** (rename,
delete; a delete asks first, and the coach stops recognising that route).

Next time the app sees you running a saved route — **in either
direction** — it recognises it after about 500 m and binds it to the
session. The AI coach then knows:

- Which route you're on, and which direction
- The next climbs ahead (length + grade + total gain)
- Total ascent still to come
- Peak altitude on the route + how far away the peak is
- Steepest grade still ahead

So instead of a generic "climb ahead", the coach can say:

> "Climb in 200 yards — 0.4 miles at about 7 percent grade. First of 3.
> Save some power."

Routes match direction-agnostically, so a single workout that runs the
loop one way, returns home, then runs it the other way maps to the
**same** saved entry in both directions.

### Live weather context

Whenever you're outdoors with a GPS fix, the AI coach also gets current
weather — temperature, wind speed + direction, humidity, conditions
(Clear / Overcast / Light rain / Thunderstorm / etc.) — from MET Norway
(the Norwegian Meteorological Institute; weather data: MET Norway,
CC BY 4.0), with your location rounded to about 1 km. It refreshes about
every 30 minutes during the workout, never more than once every
10 minutes. The weather at the end of an outdoor workout is saved with
it, and heat tracking reads only that saved weather. Lets the coach make weather-aware
suggestions ("you're already 80 % VO2max in 92 °F heat, ease back").

### Zwift / TrainerRoad / Rouvy broadcaster

When the `enableZwiftBroadcast` toggle is on (**Settings → Wearables**, with a first-enable explainer
sheet that each device has to accept: a setting restored from iCloud on a new
device stays off there until you accept it), Emuqu advertises itself as a standard Heart Rate Service +
Cycling Power Service peripheral. Lets a user who's already paired their strap
+ Stryd / bike trainer to Emuqu share that data with their
indoor-trainer game without re-pairing each device. Off by default —
only useful indoors.

### During a workout (live view)

- **HR / Pace / Distance / Elevation / Steps** tiles update every second.
- **DFA α1** tile shows your aerobic/threshold/hard band and reports why
  if a value isn't available — "warming up 45 %", "strap silent 32 s",
  "fit failed".
- **Power / METs** tiles appear when the data source is live.
- **Live map** shows your route and current GPS accuracy.

### Voice coach

The voice coach (AirPods recommended) evaluates a rule engine each tick.
The thresholds you add before starting (step 5 of *Starting a workout*)
are spoken and buzz the phone and the Watch. A dropped strap is spoken
and buzzes too: "Strap just went quiet — switching to your Watch's heart
rate." when your Watch's heart rate is coming in, otherwise "Strap just
went quiet — check its fit and battery." A heart-rate spike without the pace to match, and a
cadence that has dropped from where you started, only buzz the phone and
the Watch. The other built-in signals (α1 crossings, HR drift, zone
drift, climb ahead) are kept in the workout's event history but are not
spoken. Coach alerts off, or the coach muted, silences all of these.
Silence is a feature. When active,
the AI receives a complete live snapshot each tick including wall-clock
time, GPS position + heading, grade, current/peak HR, α1 status, units
preference, recent splits, strap quality. This is what lets the coach
answer "what's my pace?" / "how much farther to the top?" / "am I in my
zone?" with real numbers instead of guesses.

### Post-workout summary

The summary opens instantly when you tap Stop. HRR captures in the
background for the next 120 s and fills in when ready. With an H10 whose
live stream caught every beat, the summary does not wait on the strap: its
own backup recording is stopped after the workout is saved. The summary
waits for the strap only when the stream missed beats the strap holds.

Cards shown (each appears only if its underlying data is present):

- **Map** with your route.
- **Headline stats** — distance, duration, avg pace, top speed, elevation
  gain, HR avg/peak, cadence, power, METs, calories, training load (LOAD), HRSS.
  Avg HR is the mean of the per-second heart rate, the readings each split
  averages. Calories are active energy from your speed (Compendium METs)
  plus the climb: 1.8 mL of oxygen per kg for each meter of measured
  elevation gain on a walk or hike, 0.9 on a run (the ACSM metabolic
  equations), worked out just after the workout is saved, once your weight
  for that date is read. Until then, or when Apple Health does not answer,
  calories use the METs at your Settings weight, with no climb.
- **Heart Rate Recovery** — 1-min and 2-min drops from your heart rate at Stop, with
  colour-coded thresholds. Each workout keeps both drops: from the heart
  rate at Stop and from its highest heart rate (the Peak HR above). With
  **Settings → Training → Measure from peak heart rate** on, the drops are
  shown from the peak; the card says "from peak" and shows the numbers
  without a grade, since the 12 bpm guideline is measured from the heart
  rate at Stop. Turning the setting off shows them from Stop again.
  Workouts recorded before the peak was stored stay measured from Stop.
  Averages (the 7-day Mean HRR@1m tile, Flo's HRR averages and trend)
  compare only drops measured the same way. "No signal" appears when the capture window
  ran but the strap was off, and when no heart rate was coming in at Stop
  (nothing from the strap or Watch in the last 10 seconds): recovery is
  then not measured at all, rather than measured from an old reading.
  When your heart rate rises again between the first and second minute,
  you were moving again: the 2-minute figure is shown as a heart rate,
  not a drop, and is left out of grades and averages.
- **Charts** — HR / Pace / Cadence / Power over time, Elevation profile.
- **DFA α1 Timeline** — your α1 curve with reference lines at AT1 (0.75,
  aerobic threshold) and AT2 (0.50, anaerobic threshold), plus a
  summary of minutes spent in each band.
- **Route by α1 Band** — a second map colouring your route green/yellow/
  orange by physiological zone so you can SEE where you crossed
  thresholds on the course.
- **α1-Estimated LT1** — the HR at which α1 crossed 0.75 this session.
  In lab comparisons this lands within about ±10 bpm of the gas-exchange
  aerobic threshold (Rogers & Gronwald 2021 and later cohorts). It is
  not a lactate threshold, so the card does not suggest changing your
  LTHR: LT1 sits well below LTHR, and swapping one for the other would
  inflate every HRSS.
- **Threshold Crossings** — timestamp, HR, pace at each AT1/AT2 crossing.
- **HR Zone Distribution** — stacked bar + per-zone minutes (Z1-Z5 based
  on YOUR max HR, not session peak). Zones are shares of max HR, so they
  do not locate your thresholds; the α1 timeline estimates your aerobic
  threshold for the workout.
- **Derived Metrics** — moving-time %, VAM (vertical ascent m/h),
  grade-adjusted pace, calorie rate (kcal/h), avg stride length,
  power:HR ratio.
- **Physiology** — Pa:Hr decoupling, Efficiency Factor. Decoupling is read
  as cardiac drift only when your pace changed by no more than 5% between
  the two halves; when you sped up or slowed down, it says so instead.
- **Splits** — per-km (metric) or per-mile (imperial), with pace + HR. The
  distance after the last full split gets its own row.
- **Export** — GPX / CSV / TCX to Strava, Garmin Connect, TrainingPeaks,
  etc. A workout recorded with this version keeps the time of each GPS
  fix, so the GPX and TCX points carry when you were there; for an older
  workout the times are spread evenly and the file says so.
- **Share PDF Report** — opens **Reports** on this workout's report (see
  *Reports*).
- **Generate & Email Coach Report** — builds the coach report PDF and
  stages an email with it. While it is being prepared the button says so
  and can't be tapped again; then a line under it says "The coach report
  email is ready.", or, when the PDF couldn't be made, that the email has
  the summary only and you can tap to try again.

Deleting a workout from the summary asks first, then moves it to the
Trash, where you can restore it from **Settings → iCloud & Data → Trash**.

### Training load — how TRIMP and HRSS are computed

Both values are **anchored to your configured max HR, resting HR, and
LTHR** — never to session peak (which inflated scores on hot/hard days
and made the same walk read differently from cool-day to hot-day).

- **TRIMP** uses **Banister 1991**: continuous, sex-dependent
  exponential integration on heart-rate reserve. Formula:
  `TRIMP = Σ(dur_min × HRR × A × e^(k·HRR))` — male users: A = 0.64,
  k = 1.92; female users: A = 0.86, k = 1.67. Sex is taken from your
  Profile setting and applied per-session. Accepted baseline across
  endurance sports.
- **HRSS** (heart-rate stress score): session TRIMP divided by
  the TRIMP of exactly 1 hour at your LTHR, ×100. This is what a stress score
  was designed to mean — *one hour at threshold = 100 points*.
- **LTHR** defaults to 0.88 × your max HR (Friel's recommended midpoint
  for fit athletes). You can override it in **Settings →
  Biometrics** if you've done Friel's 30-min time-trial field
  test.
- **Resting HR** preference order: user override (Settings →
  Biometrics) → tracked HRV baseline → 60 bpm fallback.

### Power-based training load (when you have a power meter)

When the session was recorded with a power source (Stryd / FTMS bike /
PM5 / cycling power meter) AND the matching FTP is set, the post-summary
adds:

- **Normalised Power (NP)** — Coggan's 30-second rolling average → mean
  of the 4th power → 4th root. A gap in the power data (a dropout, or
  seconds the phone did not record) ends a window rather than being
  averaged across, and with no 30 seconds of unbroken power there is no NP.
  A 0 W reading (coasting) counts as a reading. Better matches the physiological cost of
  variable-effort sessions than raw average.
- **Intensity Factor (IF)** = NP / FTP. 1.0 = exactly your hour-power.
- **Power-based training load** = `(NP / FTP)² × hours × 100`. The canonical
  TrainingPeaks formula — same one Strava, Intervals.icu, TrainerRoad
  use.
- **Variability Index** = NP / avg power. > 1.05 means a punchy,
  variable session; ~1.00 means steady.

If FTP isn't set, these all sit out and the card tells you where to set
it. The app never invents a denominator. When the workout's training load
is power-based, an HRSS tile shows its heart-rate load beside it.

### Running FTP auto-estimator

Most users have never done a 20-minute FTP test and never will. If you have a Stryd foot pod that's been recording normalized power on your runs, Emuqu can derive a credible running FTP from your archive without asking you to do anything.

**What it does:**
- Scans workouts from the **last 90 days** in the running family (run, trail run, walk, hike, treadmill) where Stryd power was captured, so the estimate follows you down after a lay-off as well as up.
- Slides a 20-minute window over each workout's moving time (at least 90 % of its seconds must carry a power reading; 0 W while coasting counts as a reading and lowers the mean, as in every mean-maximal power curve) and keeps the **best 20-minute mean power**: a single hard 20 minutes is a better threshold proxy than a whole-session average diluted by warm-up and cool-down.
- Applies the TrainingPeaks convention: `FTP = best 20-min mean power × 0.95`.
- Keeps the estimate and the workout it came from sealed with the app's key in `UserDefaults`, as the other health caches are, along with the date the scan ran. Recomputed weekly off the main thread, and sooner when a workout was added or the one it came from was deleted. If no recent workout qualifies (or the one it came from was deleted), the estimate is cleared rather than kept.
- A workout that can't be read for now (the phone is locked, the disk is full) leaves the scan open: it runs again at the next launch, and meanwhile the estimate is never lowered or cleared. A workout that can never be read (a damaged file) doesn't hold the scan open; the weekly rescan tries it again.

**Where it's used:** the estimate fills in for power-based training-load computations when you haven't set a running FTP manually. Settings → Biometrics still wins if you set one yourself.

**Limitation:** if your last 90 days only contain easy walks and no hard 20 minutes, the estimate will under-predict your real threshold and inflate every workout's power-based training load. Set your FTP manually in that case; a manual value always wins. With no 20-minute power window at all, the estimator sits out rather than guess.

### One-shot load backfill

A workout whose strap dropped mid-session (common cause: sweat or contact loss after the warmup) has too little heart-rate data for a real TRIMP, so without an estimate the Load page would show a near-zero value such as "1 TRIMP".

A one-time backfill (`WorkoutLoadBackfill`) runs once per week to retroactively apply `RouteTRIMPEstimator` to archived workouts that match a saved route shape:

- Lookback: 90 days.
- Idempotent — once an estimate has been written, that workout is skipped.
- A workout that can't be read or written for now (the phone is locked, the disk is full) leaves the scan to run again at the next launch; one that can never be read (a damaged file) is skipped until the weekly rescan.
- Runs in the background at launch after the iCloud sync, and not in Low Power Mode.
- Gated on saved-route count: if you add a new saved route, the scan re-runs so workouts that now match the new route get covered.
- Cheap: O(N) over recent workouts, each step is a polyline-shape match against `RouteLibrary` plus a handful of archive reads.
- Priors are only earlier runs whose own track matches the same saved route, that ended before the workout being estimated (so a workout never counts itself), and whose own heart rate didn't drop out; a prior under half the median of the others is ignored as an outlier.
- The estimate replaces the recorded heart-rate load only when it rests on at least one prior run and the recorded TRIMP is under half of it; otherwise it counts only when the workout has no other load at all. An easy day on a familiar route keeps its recorded value.

Once it has run, the Load page, recent-workouts list, ATL/CTL chain, and the AI coach all read coherent numbers for your historical workouts without you re-recording anything.

### Turn-by-turn alerts (opt-in)

Two toggles live in **Settings → Notifications → Navigation**:

- **Turn-by-turn voice alerts** (default **off**) — when you have a route engaged (via "Save my run" / "Load my Saturday loop" / a discovered trail), you'll hear proactive voice alerts at ~500 ft, ~200 ft, and AT each upcoming turn. Built on a debounced `TurnAlertEngine` so you don't get re-alerted on GPS jitter.
- **Turn-as-marker split updates** (default **off**) — after each completed turn, the voice coach reads a per-leg recap (HR + pace + elapsed time on that leg). Useful for structured workouts where each leg matters; noisy on casual walks. Both can be on simultaneously.

Both toggles are off by default specifically because the casual-walk user doesn't want continuous talking. Turn-the-toggles-on athletes get the proactive routing without affecting everyone else.

### Validated physiology references

The app cites, in the source code and here, the studies it relies on:

- TRIMP — Banister 1991 (Fellrnr summary: https://fellrnr.com/wiki/TRIMP)
- DFA α1 threshold detection — Rogers & Gronwald 2021 (PMC7845545), with
  Schaffarczyk 2022, Van Hooren 2023 and Sempere-Ruiz 2024 as the later,
  weaker cohorts
- HRSS method — intervals.icu / Fellrnr derivation
- LTHR protocol — Joe Friel's 30-min TT method
- Elevation gain via DEM + sustained-climb threshold — Strava's
  documented approach when barometer data isn't available
  (https://support.strava.com/hc/en-us/articles/115001294564). Strava
  uses 10 m; Emuqu uses 15 m, which matched barometric ground truth
  better on US 10 m terrain data

Why not more-individualised TRIMP? **TRIMPi** (Manzi 2009) correlates
better with race performance (r = 0.77-0.87) but requires individual
blood-lactate testing in an exercise lab. Most users don't have that.
For users who do, the LTHR override in Settings is the way to feed
lab-tested anchors into the app's calculations.

### Elevation accuracy — how Emuqu actually measures it

The headline elevation gain and loss come from the barometer alone —
there is no barometer + GPS fusion, and raw deltas are not
accumulated at a threshold. The smoothing window borrows its time
constant from the sensor-fusion literature (Barczyk & Nemra 2014),
but only the barometric low-pass idea is used. Per-split elevation
is the exception: it is computed from GPS altitude (see below).

**New recordings** on any iPhone with a barometer (every model
since iPhone 6):

1. The app collects every `CMAltimeter` barometric altitude sample
   (~1 Hz native rate) into a buffer during your walk.
2. At session stop, a post-hoc processor applies:
   - A 15-second symmetric moving-average smoother, timed by each
     sample's own timestamp (zero phase lag since it runs offline) —
     matches the ~8 s time constant
     recommended in the sports-fusion literature.
   - Hysteresis on the smoothed signal: the app tracks the highest
     (or lowest) point of the current climb (or descent), and commits
     that climb's full rise to gain (or the descent to loss) only once
     the altitude has turned back from that extreme by 2 m — well
     above the smoothed noise floor. A wobble smaller than 2 m never
     ends a climb, and the climb in progress at the end of the
     workout is committed too.
3. The processed value is written to the archive.

Result: elevation numbers consistent with iSmoothRun / Apple
Fitness / FITIV, all of which also read the same barometer sensor.

**Older recordings** (from before the barometer-buffer fix) have no
stored barometer samples to process. The "Look up real elevation"
button in the summary queries a real terrain DEM (USGS NED 10 m for
US / SRTM 30 m global fallback) for the elevation at each of your
GPS coordinates and re-computes gain with a 15 m sustained-climb
threshold (empirically calibrated against barometric ground truth
in rolling terrain). Writes the result to the archive. Always an
approximation — future walks will be more accurate via the live
barometer path.

**Without the barometer** (pre-iPhone 6, or Motion & Fitness access
turned off for Emuqu) the app falls back to GPS altitude
with a tight noise gate — clearly labelled as an estimate in the UI.

**Per-split elevation** is computed from the GPS altitude of each
split's track points (the barometer buffer is not split), run through
the same 15-second smoother and 2 m hysteresis; splits too short to
smooth use the raw sum of upward steps. Split gains therefore need
not add up exactly to the barometric headline total.

**Why not use GPS altitude for the headline?** GPS vertical accuracy is ±5-10 m
per fix. Over a 60-min walk with 500+ fixes that noise integrates
to either 2× overcount or severe undercount depending on the
threshold. It isn't signal to be extracted — you need a different
sensor. That's what the barometer is for.

### Repairing α1 on historical walks

Pre-filter sessions carried an inflated α1 reading because the live
analyzer was feeding raw RR (including ectopic beats and movement
artifacts) directly into DFA. The summary has a **"Re-analyze α1 for
this session"** button that replays the current Kubios-style artifact
filter + DFA over the stored RR data and writes corrected per-sample
α1 values back to the archive. After tapping, reopen the summary and
the α1 timeline + LT1 estimate reflect the clean values.

### Data quality filters

- **Cadence**: sport-aware cap — 125 spm for walks / hikes, 220 for
  runs and treadmill, 140 RPM for bikes, 60 for rowing and CrossFit. Foot-pod readings above the sport's
  physiological maximum are rejected as artifact (jogging cadence
  starts around 150 spm, so a walk seeing 140 is mechanically
  impossible).
- **Tail spike filter**: checks the last few samples of a cadence
  chart (up to 15, a quarter of the series at most) against the median of
  up to 30 samples before them, and cuts the series at the first one at
  1.5× that median or more. A chart under 20 points is left alone.
  Common foot-pod behaviour at stop-time.

---

## Home-screen Widget + Live Activity

Emuqu has no home-screen widget or Live Activity. Today's recovery score lives
on the Dashboard tab inside the app.

---

## Apple Watch Companion App

> **Status:** the iOS app embeds the `Watch App` target directly. A build installed to your phone installs the Watch app on a paired watch. The design below is confirmed as **phone-mirror + wrist controls**; some mirror-mode wiring (reachability gating, pre-workout strap-state display) is still being validated on-device, so treat specific wrist behaviors as the intended design.

The watchOS app extends an in-progress iOS workout to the wrist. It is **not a standalone recorder** — every canonical workout is still written by the iOS app, with one entry per workout in HealthKit. The Watch app exists for three reasons:

1. **Live workout view on the wrist** (`WatchLiveView`) — current HR, elapsed time, distance, pace, and current sport, mirrored from the iOS recorder via `WCSession`.
2. **HKWorkoutSession keep-alive** (`WatchWorkoutManager`) — while iOS is recording via Polar, the Watch keeps a parallel `HKWorkoutSession` running so wrist HR is dense (1 Hz) and the Watch stays awake without dimming. The Watch's session never finalizes into a separate `HKWorkout` — `session.end()` is called without writing one, which is what prevents the duplicate "Apple Watch — Outdoor Walk" entries that competitor apps produce. The iPhone normally ends it when the workout stops. If you tap End on the Watch while the iPhone is unreachable, or the iPhone app sends nothing for 30 minutes, the Watch ends its session and stops the heart-rate sensor on its own, and shows "Ended on Watch. Open Emuqu on your iPhone to finish the workout."; a session ended for silence starts again if the iPhone comes back still recording.
3. **HR fallback** — if the phone's Polar strap disconnects mid-workout (sweat, the user takes it off for HRR capture, range loss), the Watch's wrist HR is forwarded back to the phone via `WCSession.sendMessage` so HRR capture and live HR can still succeed.

### Watch strap pairing

A separate Bluetooth pipeline on the Watch (`WatchStrapConnector`) lets the Watch itself pair directly with a Polar H10, Polar Verity Sense, or any Bluetooth Heart Rate Service device (UUID 180D, characteristic 2A37). This matters when the iPhone is out of range, in another room, or its app has been terminated — without this pipeline the Watch's "strap" pill went stale and live HR vanished.

- Pair from **Watch app → Strap → Scan**.
- Last-paired peripheral identifier persists on the Watch in `UserDefaults`, so reconnect is automatic on Watch app launch.
- Live HR and RR are pushed back to iOS as `watchStrapSample` messages — the iPhone-side recorder folds them in as a fallback when its own BLE path is empty.
- Permission and connection state (Bluetooth off / not authorised / scanning / connecting / connected) renders in the strap pill so you get a clear status instead of a silent failure.
- BLE in watchOS background is intentionally left to the system. The app does not request `bluetooth-central` background mode and stops scanning aggressively when the Watch app backgrounds — continuous background BLE on the wrist is a battery sink.

### Known Watch limitations

- The Watch app is a **viewer + remote + HR source**, not a standalone recorder. If your iPhone is dead, the Watch alone will not produce a workout.
- Start on the Watch is refused while the iPhone is already recording a workout ("A workout is already recording on your iPhone.").
- HealthKit authorization on the Watch is separate from iOS — the Watch app prompts the first time you tap Start. The auth-failure case is surfaced, so the strap-drop fallback does not fail silently when the prompt was denied or never appeared.
- watchOS `HKWorkoutSession.start()` can throw at app cold-start before `HKHealthStore` is fully booted; the manager logs the start failure into `lastStartError` and surfaces it to the Watch UI so the user knows wrist-HR fallback won't fire.

**Note.** Watch ↔ iPhone communication is over `WatchConnectivity` (`WatchConnectivityBridge` on the phone, `WatchSessionManager` on the wrist), not the App Group.

---

## Help Center

The Help Center (**More → Help & Learn**) provides a searchable library of articles organized into 12 categories:

- **Getting Started**: What is Emuqu, your first reading, building your baseline, setting up your device
- **Recording**: Extended recording, quick readings, split sleep, data quality
- **Your Recovery Score**: Understanding the score, how it's calculated (HRV / Sleep / Vitals 60/25/15 three-tier system), Comeback mode, vitals and how you feel, the analysis window
- **Sleep Analysis**: Sleep score components, sleep latency, understanding sleep stages
- **Training Load**: ATL/CTL/TSB/ACWR metrics explained, ACWR training zones
- **Recovery Vitals**: Respiratory rate, SpO2, temperature, and resting HR as recovery signals
- **HRV Science**: What is HRV, complete metrics reference (age-personalized when birthday is set), DFA α1 explained
- **AI Assistant**: What Flo does, choosing a provider, privacy and what's sent, memory, voice conversation, navigation
- **Get Me Back**: What it does, its buttons, your trail history
- **Your Data**: Data protection layers, recovering lost data, iCloud sync
- **Personalization**: Language switching, color themes, lifetime access
- **App Navigation**: Dashboard guide, History guide, Trends guide, Breathing Mandala guide

All articles are searchable — type in the search bar to filter across all categories.

---

## Settings Tab

Settings uses an iPhone-style hub page with drill-in sub-pages:

### Profile
- **Birthday**: Set your date of birth (used for age-based HRV interpretation and personalized Help content). With none set, the row reads "Birthday — Not Set" instead of showing a made-up date
- **Age**: Auto-calculated from birthday
- **Fitness Level**: Not Set / Sedentary / Lightly Active / Moderately Active / Active / Very Active / Athlete
- **Biological Sex**: Not Set / Male / Female / Other
- **Temperature Unit**: Celsius (°C) or Fahrenheit (°F)

### Sleep
- **Typical Sleep**: Your normal sleep duration (5-10 hours, 0.5 hour increments; a value saved outside those steps stays listed)
- **Bedtime**: Your expected bedtime (hour and minute picker). Defines the overnight search window for HealthKit queries, reading detection, daytime HR queries, and baseline classification. Defaults to 10:00 PM.
- **Wake Time**: Auto-computed from bedtime + typical sleep hours (read-only display)
- **Combine Segments (Split Sleep)**: Controls whether separate overnight recordings count as one night
  - **Off**: Segments scored independently
  - **Default (4.5 hrs)**: Segments within 4.5 hours count as one night
  - **Custom**: 1–12 hours in 0.5h steps
- Note: Shift workers should set their actual bedtime for accurate results.

### Profile, Biometrics, Sleep, Training, Wearables

Each is its own row in Settings.

**Profile** — birthday, fitness level (training background), biological sex,
temperature unit, distance &amp; pace units.

**Biometrics** — Max HR (80–230 clamped), Resting HR (30–110), Lactate
Threshold HR (80–220), Body Weight (25–250 kg). The **Apple Health VO2max**
switch lets the app use Apple Health's estimate while its own VO2max estimate
is still a starting value or learning; once the app's estimate rests on two
weeks of workouts or a lab or ramp test (added in the VO2max card's History and
details), that estimate is used. A VO2max typed into the old override field
is moved into the estimate as a lab test. **Home Address** (free-text) — used by the AI's "lead me home"
routing when you ask things like "navigate me back home" / "route to my
house". Apple's geocoder accepts loose phrasings ("123 Main St Springfield",
"the house on Pine Lane"). Stored on the device, and in iCloud when iCloud
sync is on (same as the rest of your settings); never auto-populated.

**Sleep** — expected bedtime, typical sleep hours, "Use Apple Health Sleep
Data" (enable/disable sleep in recovery scoring), "HRV-Enhanced Watch Stages"
(refines Apple Watch sleep stages using chest strap HRV, overriding deep vs
core and REM vs awake where the HRV evidence strongly disagrees; the result is
an estimate. Applies retroactively. Without a Watch, HRV classification always runs.),
"Lower Score Without Sleep" (−10 penalty when sleep integration is enabled
but no HealthKit data is available), Combine Segments (Split Sleep) merge
window (default 4.5 hrs, 1–12 hrs in 0.5h steps), and session merge mode.

**Training** — Training Load Integration toggle; Training Break start/end
dates + reason (hides training metrics during sick days, vacation, surgery
recovery).

**Wearables** — Foot Pod pairing; Apple Health Export (master toggle + Export
SDNN / Heart Rate / Resting Heart Rate / Sleep Data sub-toggles); "Delete
Emuqu sleep samples from Apple Health." On nights Apple Health has no
sleep, sleep export writes the sleep detected from heart rate as asleep and
awake samples plus an in-bed sample. Stages are estimates, so they are not
written as deep, REM or core. Resting heart rate is written for overnight
readings only, one per night. Sessions and workouts built from Apple Health
data never write their readings back; a workout rebuilt from Apple Health
adds only the workout itself. A workout's active energy is written net of
your resting metabolism (which Apple Watch already records as resting
energy), the same active calories the app's own summary shows. When a
reading or workout is exported again (after you trim a workout, for
example, or from another of your devices), the new copy
replaces Emuqu's earlier one in Apple Health; samples from other apps and
devices are never touched. A workout saved while your iPhone was locked,
when Apple Health would not show the earlier copy, has that copy removed
the next time you open the app.

### Appearance
- **Background Theme**: Light / Dim / Dark — choose your preferred look with a color preview for each option
- **Color Theme**: Blue (default) / Teal / Indigo / Purple / Rose / Orange — sets the primary accent color throughout the app. Each theme has distinct light and dark mode variants.

### Language
Its own row in Settings, under Appearance. System Default or choose from 17 languages — English, Danish, German, Spanish, Finnish, French, Icelandic, Italian, Japanese, Korean, Norwegian Bokmål, Dutch, Portuguese (Brazil), Russian, Swedish, Simplified Chinese, and Arabic. Switching takes effect immediately without restarting. Analysis summaries, score explanations and coaching text are translated too, on every supported iOS version.

### Custom Tags
- List of your custom tags with color indicators
- Swipe left to delete custom tags
- A new tag's name is trimmed of spaces, and a name already in use is refused
- **"Add Custom Tag"** button opens creation sheet with name, 12-color grid, and live preview

### Flo (AI Assistant)

There is no on/off switch on this page. To turn Flo off, use **Settings → Performance & Battery → AI Assistant**; it takes effect the next time the app launches. When off, the Flo tab disappears and the chat and Flo Report subsystems don't start.

**Connected Models** section:
- Each row shows a provider (Claude, ChatGPT, Gemini, Grok, DeepSeek) and whether a key is set ("Connected · key •••••wxyz" or "Not set up — tap to add a key").
- Tap to open a per-provider editor:
  - Paste your API key (use the right format — `sk-ant-...` for Claude, `sk-...` for OpenAI, `AIza...` for Gemini, etc.)
  - **Save key** / **Replace key** / **Remove key** buttons
  - Link to the vendor's privacy policy
  - Footer reminder that the key is sent only to that vendor when you select it

**On-Device** section:
- Apple Intelligence row showing availability ("Available" or "Unavailable on this device or iOS version").

**AI routing** section:
- Segmented picker: **Quick mode** / **Auto** / **Deep mode** / **Manual**. It only acts while Apple Intelligence is the selected model, and is disabled otherwise (see *Adaptive Routing* above).
- A caption beneath the picker describes the chosen mode, or, with a cloud model selected, says every turn goes to it.
- Footer: *"Routing applies while Apple Intelligence is the selected model. In Quick, Auto and Deep, voice turns and web searches go to a cloud model whose data-sharing notice you've accepted, if you have one. Manual keeps every turn on the selected model. If the model a turn goes to fails, Auto and Deep may answer with another model whose notice you've accepted, and Quick with Apple Intelligence; Manual and a selected cloud model never switch."*
- When no cloud model is set up (and the mode isn't Manual): *"No cloud model is set up, so every mode answers on Apple Intelligence."*

**What the AI Remembers** section:
- List of stored facts (cross-session memory). Each shows the text and the date it was added.
- Swipe a fact to delete; tap **Forget everything** to wipe all.
- Type a fact in the input row and tap + to add manually (e.g., "I'm prepping for a marathon").
- **Auto-remember things** toggle: when on, the assistant runs a background extraction pass after every response and suggests new facts above the toggle. Each is remembered only when you tap **Keep**. Free on Apple Intelligence; a fraction of a cent per turn on connected models. **Off by default.**

**Disclosure** section: standard reminder that AI responses are coaching, not medical advice; that connected models receive your data per their privacy policy; that Emuqu cannot control what those providers do with your data or everything they return.

API keys are stored in the iOS Keychain on this device only — they are never synced to iCloud and are sent only to the corresponding provider when you actively chat with it.

### iCloud & Data
- **iCloud Sync**: Toggle automatic CloudKit backup (off by default). Readings from Apple Health or your iPhone's pedometer (steps, cadence, step-counted distance and pace) are never uploaded, nor the zones, max heart rate and calories worked out from a birthday or weight filled from Apple Health, nor the METs and calories worked out from the pedometer's pace; scores and load Emuqu computes from them are, encrypted on your iPhone first. The barometer measures the terrain, not you: the elevation gain and loss, grade and climbs worked out from it are uploaded, its second-by-second readings are not. Each device reads Apple Health itself and keeps the readings it took. Sample nights are never uploaded
  - Sync belongs to the iCloud account it was turned on for. If this device is later signed into a different iCloud account, or Emuqu's data in iCloud is deleted (by **Delete All My Data** on any of your devices, or in iCloud settings), sync turns itself off, nothing is uploaded, and a line under the switch says why. Your sessions stay on the device. Turn iCloud Sync on again to back up to the account you are signed into now
- **Sync Status**: Current state (idle / syncing / error) and last sync time
- **Force iCloud Sync**: Runs a sync now and says how many sessions it uploaded, or that nothing was synced because another sync may still be running
- **Back Up Settings to iCloud** / **Restore Settings from iCloud**: Back Up replaces the settings copy in iCloud with this device's, even a newer one; the automatic backup after a change only replaces an older copy. Restore asks first
- **Import RR Data**: Import RR interval data from other apps and devices. Supported formats:
  - **CSV** — Comma-separated RR intervals (auto-detects milliseconds vs seconds)
  - **JSON** — Array of RR interval values
  - **TXT** — Plain text, one interval per line
  - **Kubios** — Export files from Kubios HRV software
  - **EliteHRV** — Summary CSV exports with pre-computed metrics (batch import of multiple sessions). RMSSD, and SDNN and pNN50 when the export has those columns, are Elite HRV's own values, and so are mean HR and the reading's length when the export states them. Metrics the export doesn't carry (mean RR, mean HR and the length, when it has no mean HR, are worked out from its RR extremes) are shown marked "estimate" and are left out of baselines, trends, the assistant and Apple Health; no stress index, score or beat count is made up (earlier imports lose the ones they were given)
  - A CSV, JSON, TXT or Kubios file, and an Emuqu export from before it carried each recording's type, does not say what kind of reading it holds: a recording of at least 4,000 beats over at least an hour is imported as an overnight, a shorter one as a quick reading, which is never merged into the night beside it
  - An imported overnight or nap gets its recovery score when it is saved, scored as a recorded one is, against your nights before it (in a batch, the batch's earlier nights included, oldest first); quick readings and workouts are saved unscored, as when recorded. Slash dates are read day/month when any date in the file has a day over 12, and month/day (the US order) when every date could be either. If a batch import fails partway, the sessions it saved still join your baseline and iCloud. Leaving the Import screen while it reads or analyzes stops the import and saves nothing, so the file can be imported again; once the save has started, the screen cannot be left until it ends, and the save finishes
  - Minimum 60 RR intervals required; at least three-quarters of them must be in the 300–2000 ms physiological range. A file is rejected as damaged when its intervals add up to more than a week, or (Emuqu exports) when a session's timestamps cannot belong to one recording
- **Export Data**: Opens export options view with three formats:
  - **Export RR Intervals (CSV)** — Raw RR data with timestamps, for every session (a morning report's **Export RR** writes the same format for its one reading). Each row carries its recording's start as an exact time, to the second, with its UTC offset, so importing the file on a phone in another time zone keeps every start, and two recordings that began at the same clock time on the night the clocks go back stay two. Files from older versions, which wrote the start to the minute with no offset, still import; recordings they wrote under one start time are imported as separate recordings
  - **Export Summary (CSV)** — Session summaries with date, type, score, RMSSD, tags, notes
  - **Export All Sessions (JSON)** — Complete session data including analysis results
- **Recover RR from Strap**: Downloads missed data from your Polar device (only when connected). A recording no session of the app started is filed by its length: at least 4,000 beats over at least an hour is a night, merged into the night already saved when there is one; a shorter one is saved as a quick reading of its own
- **Recover Lost Sessions**: Find sessions from backup that aren't in the archive
- **Trash**: View and restore deleted sessions (kept for 90 days)

### Troubleshooting
- **Recent Errors**: Shows recent error log with count badge
- **Export Diagnostic Log**: Share the debug log with support. Health values and GPS coordinates are removed from it, but it can contain parts of what you said to Flo by voice and the names of nearby streets. It goes only where you choose to send it
- **Reanalyze All Sessions**: Re-runs the current analysis algorithm on all historical sessions. Useful after algorithm updates to get consistent scoring across your entire history.
- **Clear Actions**: Clear error log, clear crash report; each asks first
- **Advanced Diagnostics Toggle**: When enabled, reveals diagnostic tools (archive diagnostics, repair, raw log viewer, Clear All Logs) inline. Clear All Logs asks first: it deletes the debug log and every crash log. **Archive Diagnostics → Repair Archive** rebuilds the archive index from the session files it can read and deletes no file; if it cannot finish, it says so. Archive Diagnostics deletes no data: to delete your data, use **Delete All My Data** below.

### Advanced Data Controls
- **Delete All My Data**: erases everything the app stores on this iPhone and its iCloud copy, and removes your API keys. You type the phrase `DELETE MY DATA`, then confirm once more. It cannot be undone. It is unavailable while a recording is in progress (a reading, a night, even paused, a strap recording or a workout) or a reading is waiting to be accepted: stop the recording, or accept or discard the reading, first. The free-trial record and the encryption keys stay in the keychain; they hold no health data.
  - iCloud Sync is turned off before the iCloud copy is deleted, and stays off afterwards. Your other devices stop syncing too, with a notice under their iCloud Sync switch.
  - If a recording starts while the iCloud copy is being deleted, nothing on this iPhone is deleted and you are told to stop the recording and run it again.
  - The iCloud copy is deleted only from the iCloud account this iPhone synced with (or, if it never recorded one, from the account you are signed into, unless sync was stopped because that is a different account). When the iCloud deletion can't run (no network, not signed in, or another account), your data on the iPhone is still removed, and the report says the iCloud records were not deleted and to run it again with internet and iCloud signed in.
  - Samples Emuqu wrote to Apple Health are not removed; the report at the end says where to remove them in the Health app.

### Help & Support
- **Help Center**: Opens the searchable help article library (see [Help Center](#help-center) section below)
- **Metric Guide**: Age-personalized metric education covering time domain (RMSSD, SDNN, pNN50), frequency domain (LF, HF, LF/HF), nonlinear (SD1/SD2, DFA alpha-1), and composite metrics (Stress Index, Readiness)
- **Troubleshooting**: Error log viewer, crash reports, diagnostic log export, persistent logging toggle, reanalyze sessions (all or date range), debug mode toggle

### Purchase
- **Purchase Status**: Shows whether you own the lifetime unlock (checkmark) or links to the purchase screen
- **Paywall**: Two ways in, side by side: a **monthly subscription whose first month is free**, or the **lifetime unlock**, a one-time purchase that never renews. The paywall shows feature highlights, the subscription's terms beside its button, and a "Restore Purchases" option for previous buyers.
- **Free month**: Tapping **Try 1 Month Free** starts the subscription. The App Store charges the monthly price when the month ends unless you cancel in Settings at least 24 hours before. An Apple ID that has subscribed before is offered the subscription without the free month.
- **Subscribers**: The purchase screen still offers the lifetime unlock, with **Manage Subscription** to cancel or change the subscription. Buying the lifetime unlock does not cancel the subscription; cancel it in Settings so it does not renew.
- **Earlier free trial**: A 30-day free trial started on an earlier version runs to its end and never charges. Its daily reminder only appears in the last week.
- **Beta testers**: Testers recorded by the beta builds keep permanent free access on the App Store build, on every device signed into that Apple ID. TestFlight builds show the same paywall as the App Store.

### About
- **Version**: Current app version
- **Terms of Use**: Legal terms, including the health disclaimer and a **Navigation and Route Guidance** section: route guidance relies on location and map data that can be wrong, and Apple's required notice that use of real-time route guidance is at your sole risk and location data may not be accurate
- **Privacy Policy**: Privacy practices
- **Health Disclaimer**: Medical disclaimer

---

## Trash View

Manage deleted sessions.

### When Empty
- "Trash is Empty" message
- "Deleted sessions will appear here for recovery"

### With Deleted Sessions
- List showing each deleted session (read from the backup list, so a session whose backup file can no longer be read is still listed and can be removed for good; restoring it fails with "Failed to restore session"):
  - Date and time
  - Beat count
  - **Restore button** (green arrow): Recovers and re-analyzes the session
  - **Permanent delete button** (red X): asks first, then removes the session for good: its file, its raw backup, the GPS track and sample backup a workout cut short by a crash left behind, any duplicate copy of it the app set aside, its iCloud copy, the route a workout filed in your trail history, and everything it wrote to Apple Health (HRV, heart rate, resting heart rate, sleep and the workout). A session that cannot be removed stays in the Trash, and the screen says how many could not be removed. When some of what it wrote to Apple Health (heart rate, HRV, sleep or workouts) cannot be deleted, it says so and where to remove it in the Health app. The message stays until your next action
- Footer: "Deleted sessions stay here for 90 days unless you remove them sooner."
- **"Permanently Delete All"** button with confirmation dialog

---

## Lost Sessions View

Recover sessions that have raw backups but aren't in the main archive.

### Features
- List of lost sessions with date and beat count
- **"Recover All"** button to batch recover
- **Edit mode** with multi-select for batch deletion
- **Swipe to delete** individual sessions
- A confirmation before every deletion, swipe included: a deleted session is no longer offered for recovery, and its raw backup files stay on the device. A deletion that cannot be saved leaves the session in the list and says so

---

## HRV Metrics Explained

### Time Domain Metrics
| Metric | Description | Good Values |
|--------|-------------|-------------|
| **RMSSD** | Root Mean Square of Successive Differences. Primary HRV metric indicating parasympathetic activity. Higher = better recovery. | 40-100+ ms (age-dependent) |
| **SDNN** | Standard Deviation of NN intervals. Overall variability measure. | 50-100+ ms |
| **pNN50** | Percentage of successive intervals differing >50ms. | >20% |
| **Avg HR** | Average heart rate over the whole recording, beats the artifact filter rejected left out. This is the Avg HR at the top of the report, on the overnight chart and in the session details. | Varies by fitness |
| **Asleep RHR** | Average heart rate over the time you were asleep only, the same clean beats as Avg HR. Only the night's sleep stages count, and time marked awake is left out, so waking up and lying awake don't raise it. Shown beside Avg HR on the overnight chart on nights with sleep stages, once the strap recorded about five minutes of them. It is not the resting heart rate the score, your baseline and Apple Health use: that is Mean HR, below. | Varies by fitness |
| **Min/Max HR** | Lowest and highest heart rate over the whole recording, each taken as a 30-second average (the lowest and the highest), so one long or one fast beat can't set it. | -- |
| **Mean HR** (time-domain metrics) | Average heart rate in the analysis window the score is taken from: about five and a half minutes of calm sleep. Sleep HR, resting heart rate and your heart-rate baseline use this number, so nights compare like with like. | Varies by fitness |

### Frequency Domain Metrics
| Metric | Description |
|--------|-------------|
| **LF Power** | Low Frequency power (0.04-0.15 Hz). Mix of sympathetic and parasympathetic activity. |
| **HF Power** | High Frequency power (0.15-0.4 Hz), the band most closely tied to parasympathetic (vagal) activity at ordinary breathing rates. Breathing slower than about 9 breaths a minute, as the breathing mandala paces you, moves the power into LF, so HF drops. |
| **LF/HF Ratio** | LF power divided by HF power. Read it as a trend against your own baseline: neither LF nor LF/HF is a sympathetic index on its own (Billman 2013), and slow breathing raises it. |

### Nonlinear Metrics
| Metric | Description |
|--------|-------------|
| **SD1** | Short-term HRV from Poincaré plot. Reflects beat-to-beat variability. |
| **SD2** | Long-term HRV from Poincaré plot. Reflects overall variability. |
| **DFA α1** | Detrended Fluctuation Analysis. Values 0.75-1.0 suggest healthy complexity. |

### Composite Metrics
| Metric | Description |
|--------|-------------|
| **Stress Index** | Baevsky's stress index. Lower values indicate less physiological stress. |
| **Readiness Score** | A 1-10 score that starts at a neutral 5 and rewards being near your own norm: RMSSD close to your usual level, DFA α1 in its resting band, and the PNS/SNS balance. Recent hard training lifts it, since low HRV is expected then. Because it rewards nearness rather than height, a night well above your usual HRV can still score low. The **Training Readiness** gauge on the morning report is a different measure, built from training load (see *Recovery Score Card*). |
| **Recovery Score** | Research-informed 0-100 score from HRV (60%) + Sleep (25%) + Vitals (15%) with ln(RMSSD) z-score normalization against your personal baseline of your last 60 recorded nights. Comeback mode shifts a Tier 3 score to HRV 80% / Sleep 20% / Vitals 0% for 21 days post illness/injury. Three-tier system adapts to available data; training load is not in the score (lives on the parallel Load & Trajectory page). |
| **Comeback mode** | 21-day recovery-weighting toggle for users returning from illness or injury. Settings → Modes → "Comeback mode". Auto-expires after 21 days. |

---

## Tips for Best Results

### General
1. **Consistency**: Take readings at the same time each day
2. **Morning readings**: Best done immediately after waking, before getting up
3. **Stay still**: Minimize movement during recording
4. **Relax**: Breathe normally, don't stress about the measurement

### Device Setup

**Polar H10 (Chest Strap):**
1. **Electrode contact**: Moisten the electrode pads before putting on the strap
2. **Strap fit**: Snug but comfortable, just below chest muscles
3. **Battery**: Keep H10 charged (app shows battery level when connected)
4. **Range**: Keep phone within Bluetooth range (a few meters)

**Polar Verity Sense (Optical Sensor):**
1. **Arm band fit**: Wear snugly on your forearm or upper arm
2. **Skin contact**: Ensure the optical sensor sits flat against skin
3. **Power**: Press the button to turn on before connecting

### Extended Recording
1. **Before bed**: Start recording after you're already in bed
2. **Phone placement**: Keep within Bluetooth range but doesn't need to be right next to you
3. **App open**: Bluetooth from your sensor keeps the recording running while the screen is locked — don't force-quit the app
4. **Morning**: Tap "Get Reading" when you're ready to analyze
5. **Split sleep**: If you wake in the middle of the night, tap Pause instead of stopping. Your data is saved immediately. Resume when you go back to sleep — both segments' HRV data is combined for a single analysis that finds the best recovery window across the full night. Even if you stop and start a new session instead of pausing, the app detects same-night sessions and combines them automatically. Adjust the merge window in Settings → Sleep → Combine Segments.
6. **Partial nights**: If you stop the recording mid-night and go back to sleep, the app will update sleep data from HealthKit when you view the session later
7. **Going back to sleep**: Sleep after you take the strap off is not added to the night. If you want it counted, pause instead of stopping and resume when you lie back down.

### Building Your Baseline
- Record for 2+ weeks to establish your personal baseline
- Morning readings are most consistent for baseline calculation
- The app learns your normal patterns over time

---

## Troubleshooting

### Connection Issues
- **H10 won't connect**: Moisten electrodes, check battery, move phone closer. H10 requires skin contact to power on.
- **Verity Sense won't connect**: Make sure it's powered on (press button)
- **Disconnects during recording**: Check strap/band fit, ensure electrodes are moist (H10)
- **No devices found**: H10 must be worn; Verity Sense must be turned on
- **Removing a device**: Long press or swipe left on a known device to remove it
- **Heart rate on Connect**: Emuqu shows your heart rate as soon as the strap sends it, while the rest of the strap's setup is still finishing. A strap Emuqu has not connected before is found by its name.
- **Using the strap with another app**: When Emuqu goes to the background with no session running, it keeps a strap that is sending heart rate for up to two and a half minutes, so a quick trip to Settings or another app needs no reconnect. A strap that is still connecting or sends nothing is let go straight away. After that it lets go of the strap, so Polar Flow or another app can connect to it, and connects again when you come back. During a session Emuqu keeps the strap.
- **"Another app on this iPhone is using your strap"**: Another app on your phone, such as a heart-rate or workout app, was already connected to the strap when Emuqu connected. iOS shares the strap between apps, and an app that keeps it busy can make the strap's setup take minutes. Close other heart-rate apps, or turn off their access in Settings → Privacy & Security → Bluetooth. iOS does not tell Emuqu which app it is.
- **"The strap's Bluetooth pairing was lost"**: The phone and the strap no longer share a working pairing, and Emuqu stops reconnecting. In iOS Settings → Bluetooth, forget the Polar strap, then connect it again from Emuqu.
- **"The strap didn't accept the connection"**: The strap turned down pairing a few times in a row, so Emuqu stopped trying. The phone's pairing is not affected: keep the strap on and close to the phone, then tap Connect again. There is no need to forget it in iOS Settings.

### Poor Signal Quality
- High artifact percentage indicates poor signal
- Solutions: Adjust strap position, add moisture, check strap condition

### Missing Overnight Data
- Ensure app stayed open overnight (check battery settings)
- If app was killed, use "Recover RR from Strap" option in Settings → iCloud & Data
- Check "Recover Lost Sessions" for backup recovery

### Sessions Missing from History
- Check "Recover Lost Sessions" in Settings → iCloud & Data
- Check "Trash" for accidentally deleted sessions
- Sessions in trash are kept for 90 days

### HealthKit Data Not Showing
- Grant HealthKit permissions when prompted
- Check Settings → Privacy & Security → Health → Emuqu
- Sleep stages from HealthKit require Apple Watch or compatible sleep tracker. Without a Watch, the app estimates sleep stages from chest strap HRV data during overnight recordings.

---

## Privacy & Data

Emuqu has no server and no account. Nothing is ever sent to the developer. The full detail is in the app's Privacy Policy (Settings → About → Privacy Policy).

- **On the device.** Your data lives in the app's private container until you delete it or delete the app. Raw RR backups sit in the app's App Group container, which iOS removes with the app. A raw backup older than 90 days is removed once the saved session it belongs to holds all of its beats; one the Trash still lists stays until the Trash removes it. Your recordings, raw backups, workout routes, settings, saved routes, email contacts, trails and Flo's chat and memory are encrypted by the app with a key kept in this device's keychain, on top of iOS's own file protection.
- **What deleting the app leaves.** iOS keeps an app's keychain items after the app is deleted. Emuqu's are your API keys, the keys that encrypt your recordings and your iCloud copies, and a record of your free trial and of any beta access. Use **Delete All My Data** before deleting the app to remove the API keys. The other items hold no health data; the trial record stays so that reinstalling continues the same trial.
- **iCloud sync** is off until you turn it on (on its page during setup, or in Settings → iCloud & Data). Once on, recordings, their analysis and your settings go to your own iCloud CloudKit private database, encrypted on the device before upload. Sync stays with the iCloud account it was turned on for: signed into another account, it turns itself off and uploads nothing there until you turn it on again. Nothing read from Apple Health or your iPhone's motion sensor is uploaded — sleep, vitals, VO2max, Apple Watch heart rate, profile values filled from Health, your iPhone's steps, cadence, step-counted distance and barometer readings, and the zones, max heart rate and calories worked out from a Health-filled birthday or weight stay on the device, and each of your devices reads Health itself.
- **Cloud AI** (Anthropic, OpenAI, Google, xAI, DeepSeek), only with your own key and after you accept that provider's data-sharing notice. Anthropic, OpenAI and xAI say they do not train their models on what you send through their APIs unless you have opted in with them. Google does not use what you send with a paid Gemini key to improve its products; with a free key it may, including health data, and people may review it. DeepSeek says it may use what you send to train its models, with an opt-out by email to privacy@deepseek.com. Because DeepSeek and a free Gemini key may train on what they receive, and Emuqu can't tell a paid Gemini key from a free one, neither is sent anything Emuqu reads from Apple Health or your iPhone's pedometer: no sleep, vitals, steps, distance, pace or METs your iPhone's pedometer measured (during a workout or after it), no second-by-second barometer readings, VO2 max, Apple Watch heart rate or route (or a route saved before Emuqu kept where it came from, which may be one), or Apple Health workouts, no age, sex or weight filled from Apple Health, and no reply, memory fact or note another assistant wrote from them. They do get the elevation gain and loss, grade and climbs worked out from the barometer, which measure the terrain, not you. Ask them about those and Flo says it can't see them; Apple Intelligence, Claude, ChatGPT and Grok can. A provider receives your chat, the tool results the model asks for, your saved memory facts in every conversation (for DeepSeek and Gemini, only those you typed yourself or kept from a reply written without Apple Health data), and, on every cloud tool round, a live-state block: the latest recovery score and tier, RMSSD, SDNN, mean HR, overnight HR, sleep duration and efficiency (not for DeepSeek or Gemini), the previous day's score, RMSSD and mean HR, and your location during a live workout. A provider without tool support gets a compact summary of the whole context instead. Routing can send turns to a consented cloud even while Apple Intelligence is selected (see *Adaptive Routing*).
- **Other services:**
  - **Tavily** — web search queries, if you add a Tavily key. Tavily's terms let it keep them, use them to improve its service and train AI models, and pass them to other search providers such as Google. Emuqu refuses any query with a number in digits, or with a number, an age or a sex written in words in English or another language Emuqu is translated into, so no figure from your data, your age or your sex goes to Tavily or Anthropic's search in those languages. Every AI provider searches through Tavily when you've added a Tavily key; without one, if you've set up Claude, each query goes to Anthropic with your Claude key instead, on its own, and Anthropic runs the search.
  - **MET Norway** — weather during outdoor workouts, with your location rounded to about 1 km (weather data: MET Norway, CC BY 4.0). Heat tracking uses the weather saved with each workout; while it is on, that weather is looked up during outdoor workouts even with the assistant off.
  - **OpenTopoData** — route elevation, when you tap to look it up for a workout, including one whose route came from Apple Health (an imported workout, or the Apple Watch route a crashed workout was rebuilt from): up to 100 of the route's points, rounded to about 11 m. OpenTopoData publishes no privacy policy.
  - **Overpass (OpenStreetMap)** — trail discovery (the centre of the search, rounded to about 100 m), and nearby roads during outdoor workouts or for each turn of a saved route Flo loads (the centre of a 250 m square). overpass.private.coffee publishes a privacy policy; overpass-api.de, the fallback, publishes none.
  - **Diagnostic log** — only if you share it. Health values and GPS coordinates are removed from it, but it can contain parts of what you said to Flo by voice and nearby street names.
  - **Apple** — the geocoder for addresses, Apple Maps search for places and cross streets, walking directions and the route map in a workout's PDF report, server speech recognition when your device can't recognise your language on-device, and the App Store for the purchase.
  - **Hugging Face** — the one-time WhisperKit model download, a fixed and checked version, if you choose WhisperKit.
- HealthKit data access requires explicit permission.
- Export options are available for backup and data portability.

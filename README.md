# Emuqu

Emuqu is an iOS app that measures recovery from raw heart-beat intervals. It
records every beat from a Polar chest strap or armband through the night and
during training, scores the night against your own baseline, and explains the
score in plain language. It reports only what it measured.

![Swift](https://img.shields.io/badge/Swift-6%20language%20mode-orange)
![iOS](https://img.shields.io/badge/iOS-17%2B-blue)
![Locales](https://img.shields.io/badge/locales-17-informational)
![License](https://img.shields.io/badge/license-PolyForm--Strict--1.0.0-lightgrey)

A monthly subscription with the first month free, or a one-time purchase.

<p align="center">
  <img src="docs/screenshots/dashboard.png" width="180" alt="Dashboard with recovery ring" />
  <img src="docs/screenshots/recovery-score.png" width="180" alt="Recovery score with explanations" />
  <img src="docs/screenshots/score-breakdown.png" width="180" alt="Score breakdown and key findings" />
  <img src="docs/screenshots/morning-insight.png" width="180" alt="Morning insight with overnight HRV chart" />
</p>
<p align="center">
  <img src="docs/screenshots/sleep.png" width="180" alt="Sleep page with hypnogram" />
  <img src="docs/screenshots/live-workout.png" width="180" alt="Live workout with DFA alpha-1" />
  <img src="docs/screenshots/workout-summary.png" width="180" alt="Workout summary" />
  <img src="docs/screenshots/trends.png" width="180" alt="30-day recovery trend" />
</p>

## What is in this repository

The parts of the iPhone app that can be read: its screens, the Bluetooth and
sensor code, recording, storage, import and export, the Apple Watch app, the
manual and the white papers.

With an Android app on the way, the calculations are moving into one private
library that both apps share. So heart rate variability, sleep, the recovery
score, training load and VO2max are not here, and neither are the assistant,
the help articles and the tests. The code here refers to them, so **it does not build on its
own**. It is here to be read.

The full app is tested privately: more than 5,300 unit tests, over 100 UI tests
and more than 40 automated checks. Nothing is merged until the required
checks pass.

The history here starts on 31 December 2026, when the code was divided this
way.

What the app measures, why, and how it was tested is in the
[white papers](docs/whitepapers/), and every rule it uses is listed with its
evidence in [`Tools/science_register/register.json`](Tools/science_register/register.json).
The [user's manual](docs/USERS_MANUAL.md) covers the app from end to end.

## How it was made

Designed and built by [Chris Sharp](https://chrissharp.dev), alone, by
directing AI. He decides what to build, what is true and how each claim is
proven; AI models write the code, separate models audit it blind, and the
tests and gates decide what lands. The method:
[How I Build Production Software by Directing AI](https://chrissharp80.substack.com/p/how-i-build-production-software-by)
and [white paper 05](docs/whitepapers/05-blind-audit-convergence-method.md).

## What it does

Three things, in one binary.

1. **Overnight recovery.** A Polar H10 or Verity Sense records raw RR or PPI
   intervals all night. The app finds a quiet, stable window in the sleep,
   scores it against up to your last 60 recorded nights, and freezes the result.
   This is the core of the app and the part with the most protection around
   it.
2. **Workouts and sensors.** Ten sports across Polar straps, Apple Watch, Stryd
   foot pods, FTMS trainers and the Concept2 PM5, with GPS routes, splits,
   power, live DFA alpha-1, trail navigation, an offline compass arrow
   pointing straight back to where you started (a bearing, not a retrace of
   your path), and PDF reports. Training load from workouts feeds the readiness gauge.
3. **An assistant that only knows your data.** Apple Intelligence on the
   device, or your own API key for Claude, ChatGPT, Gemini, Grok or DeepSeek.
   It answers from a typed catalogue of facts built from your measurements.
   It answers general physiology questions, but will not diagnose you
   personally, prescribe or dose medication, or discuss your own heart rhythm,
   and it hands emergencies, injuries and self-harm to a fixed safety reply
   instead of guessing.

It is not a training-plan generator, not an injury predictor and not a medical
device. The acute:chronic load ratio is shown as context and kept out of the
recovery score on purpose.

The complete feature list is in [`docs/FEATURES.md`](docs/FEATURES.md).

## How a night becomes a score

```mermaid
flowchart LR
    strap[Polar H10 / Verity Sense<br/>raw RR / PPI over BLE] --> collector[RRCollector<br/>background capture<br/>incremental backup]
    watch[Apple Watch / HealthKit<br/>sleep stages, vitals] --> pipeline
    collector --> artifacts[Artifact detection<br/>ectopic + dropout handling]
    artifacts --> window[WindowSelector<br/>quiet, stable window<br/>inside your sleep]
    window --> pipeline[HRVAnalysisPipeline<br/>RMSSD, SDNN, LF/HF, DFA α1, SI]
    pipeline --> score[RecoveryScoreCalculator<br/>HRV, sleep and vitals<br/>versioned, frozen once accepted]
    score --> views[Dashboard, score detail,<br/>morning narrative, PDF]
    score --> facts[Typed fact catalogue]
    facts --> flo[Flo — assistant<br/>on-device or BYOK cloud]
    collector --> archive[(SessionArchive<br/>encrypted, optional CloudKit sync)]
```

The window-selection heuristics are the app's own. The artifact handling, the
baseline model (ln RMSSD against a personal SD band) and the DFA alpha-1
thresholds follow the literature cited in the help centre. The science
register and Settings → About → "How Emuqu scores recovery" say which is which.

## Requirements

### Hardware

- **Polar H10** chest strap or **Polar Verity Sense** optical armband. The app
  reads raw RR or PPI intervals from Polar devices over Bluetooth and has no
  HRV function without one.
- **Apple Watch**, recommended. Sleep stages and duration come from HealthKit
  when a Watch is present. On a night Apple Health has no sleep for, the app
  estimates it from the strap's RR data, then from the Watch's background heart
  rate. Without a Watch, sleep stages are estimated from the strap's own RR
  data.

### Software

- **iOS 17.0** or later for the app, every sensor integration, the scoring,
  the bring-your-own-key AI providers, and the narrative text in all 17
  languages (built from translated sentences, not translated on the fly).
- **iOS 26.0** or later for the Apple Intelligence provider, which is free and
  on-device. On iOS 17 to 25 the assistant works with your own API key.
- **HealthKit** access for sleep, workouts and vitals.

## Layout

```
Emuqu/Sources/
├── Views/        # SwiftUI screens
├── Collection/   # Polar straps and bands, HealthKit, recording
├── Storage/      # Session archive, raw backup, iCloud sync, encryption
├── Models/       # Data types
├── Import/       # Recordings from files and other apps
├── Export/       # PDF reports
└── Utilities/    # Extensions, logging
EmuquWatch Watch App/  # The Apple Watch app
docs/                  # Manual, features, white papers
```

## License

Copyright © 2024-2026 Chris Sharp.

Source-available under the [PolyForm Strict License 1.0.0](LICENSE). You may
read the source and study it for any noncommercial purpose. You may not change
it, redistribute it, or use it commercially. This is one person's app,
published so the work can be seen. It is not a community project and does not
take contributions or pull requests. For any other use, contact the copyright
holder.

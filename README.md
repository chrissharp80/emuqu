# Emuqu

Emuqu is an iOS app that measures recovery from raw heart-beat intervals. It
records every beat from a Polar chest strap or armband through the night and
during training, scores the night against your own baseline, and explains the
score in plain language. It reports only what it measured.

[![Gates](https://github.com/chrissharp80/emuqu/actions/workflows/gates.yml/badge.svg)](https://github.com/chrissharp80/emuqu/actions/workflows/gates.yml)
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

## How it was made

Designed and built by [Chris Sharp](https://chrissharp.dev), alone, by
directing AI. He decides what to build, what is true and how each claim is
proven; AI models write the code, separate models audit it blind, and the
tests and gates decide what lands. The method:
[How I Build Production Software by Directing AI](https://chrissharp80.substack.com/p/how-i-build-production-software-by)
and [white paper 05](docs/whitepapers/05-blind-audit-convergence-method.md).

What that produced:

- **A shipped app.** On the App Store after a beta of 41 TestFlight builds,
  67 external testers and 7,800+ tester sessions, on devices from the
  iPhone 12 to the iPhone 17 Pro Max.
- **Signal processing checked against references.** Time-domain HRV is
  checked against PhysioNet recordings; DFA alpha-1 follows Peng 1995 and
  interpolates removed beats. Overnight it never fits across a recording
  break; during a workout, beats lost in a short Bluetooth dropout are put
  back as interpolated beats, and a window that lost too many is rejected.
- **Scores that cannot change silently.** Every number in the scoring code is
  hashed against the version string, so CI fails when one moves without a
  new version. A stored night is scored again only when its own data
  changes, such as an edited window or beats recovered later, and the new
  score carries the version that made it.
- **Gates that prove they work.** More than 250 planted violations, at least
  one for every gate but the coverage floors, each of which must turn CI red. Thread Sanitizer
  proves itself on a deliberate race, and a mutation harness breaks the
  score arithmetic, encryption, the medical-claim guard and the data purge
  to prove the tests catch it.
- **Swift 6 with complete strict concurrency**, warnings as errors, and no
  `try!`, `as!` or force-unwrap in the app.
- **Health data kept out of iCloud and logs.** What a session uploads is
  decided in one place, `CloudSessionPayload` in `Emuqu/Sources/Storage`,
  which leaves out every reading taken from Apple Health, and a unit test
  classifies every stored session field for upload. CI also scans the source:
  for CloudKit fields written from a value with a health name, for
  medical-claim phrases in the copy of all 17 languages, and for any log
  call that puts a person's name, email, credential, coordinate or location,
  raw beat series, text the user typed or said, a street, place or route
  name, or an Apple Health source's name into its message, whether
  interpolated, joined with `+`, passed as an argument, or built first in a
  local variable or `String(format:)`. Those scans match text, so they catch
  only the shapes they list.
- **An assistant held to the user's data.** It answers from a typed catalogue
  of measured facts and asks before it changes a session, a workout's
  alerts or the directions to an address, or ends or discards a trail.
  Starting a trail, pausing, resuming and unmuting a workout, and
  directions to a fixed place such as home or the start happen without a
  question.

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

## The hard parts

- **The signal.** A night is more than 20,000 beats with ectopics, strap
  dropouts and position changes in it. Artifact detection, window selection
  and the DFA alpha-1 fit all have to be right before a score means anything.
  The time-domain arithmetic is checked against PhysioNet reference
  recordings ([`docs/hrv-reference-data.md`](docs/hrv-reference-data.md));
  artifact handling, window selection and the DFA fit are covered by unit
  tests on synthetic and recorded series.
- **Honesty about the number.** No wearable's composite recovery score has
  been validated against outcomes, and the app says so. Scoring is versioned
  ([`ScoringVersion.swift`](Emuqu/Sources/Analysis/ScoringVersion.swift)), the
  version is stored with every score and shown on the score-detail screen,
  and every heuristic
  is listed with its evidence status in
  [`Tools/science_register/register.json`](Tools/science_register/register.json).
- **Copy that matches code.** A metric's meaning is written in the score view,
  the help centre, the assistant's fact catalogue and the PDF report. A copy
  linter and a perimeter check keep prohibited medical vocabulary out of all
  of them. The English patterns cover the Swift sources and the string
  catalogue; the regulated-claim concepts (named conditions, diagnosis,
  injury prediction, overtraining, treatment, regulatory clearance and
  similar) are also checked in all 17 catalogue languages. The linter reads
  the Swift sources and string catalogues, not these docs.
- **Running all night on a phone.** Background Bluetooth capture with
  incremental backup, recovery from the strap's own memory after a crash, and
  CloudKit sync between devices.

## How it is built

The repository is set up so that a regression cannot land quietly.

- **More than forty scripted gates** run in `make ci`: copy perimeter, science
  register, scoring governance (the constants hash is tied to the version
  string), localization coverage, orphans and resolution, SBOM drift,
  declaration length and type size limits, `try?` on write paths, singleton
  and legacy-observable counts, and more. Every budget ratchets in one
  direction ([ADR 004](docs/adr/004-ratcheted-budgets.md)).
- **The gates are tested.** One script plants a violation for each gate and
  proves it goes red. Another proves each is wired into CI and that no pull
  request can skip it.
- **Tests.** Over 5,300 unit tests and over 100 UI tests, including snapshot tests for
  the score views, characterization tests for the collector's observable
  surface, and negative tests for the gates. Coverage floors are measured and
  ratcheted, and are never restated in prose, so they cannot drift.
- **Strict build.** Warnings are errors in every Debug and Release build of
  the app and the watch app. The project builds in Swift 6
  language mode with complete strict concurrency. There is no `try!`, `as!`,
  `fatalError`, force-unwrap, `TODO` or `FIXME` in the app's code,
  and SwiftLint fails CI on the first `fatalError` or force-unwrap;
  four `preconditionFailure` calls guard hard-coded literals.
- **Ship hygiene.** Privacy manifest, purpose strings for every entitlement,
  API keys in the Keychain and never in iCloud, GitHub Actions pinned to
  commit SHAs, an SBOM for the eleven Swift packages, and a costed CI
  posture ([`docs/CI_POSTURE.md`](docs/CI_POSTURE.md)).
- **Checked documentation.** File counts in the maintainers guide, relative
  links and cited file paths are verified by gates. Line numbers are not, so
  the docs cite symbols where they can.

## How a night becomes a score

```mermaid
flowchart LR
    strap[Polar H10 / Verity Sense<br/>raw RR / PPI over BLE] --> collector[RRCollector<br/>background capture<br/>incremental backup]
    watch[Apple Watch / HealthKit<br/>sleep stages, vitals] --> pipeline
    collector --> artifacts[Artifact detection<br/>ectopic + dropout handling]
    artifacts --> window[WindowSelector<br/>quiet, stable window<br/>30–70% of sleep]
    window --> pipeline[HRVAnalysisPipeline<br/>RMSSD, SDNN, LF/HF, DFA α1, SI]
    pipeline --> score[RecoveryScoreCalculator<br/>HRV 60% · Sleep 25% · Vitals 15%,<br/>HRV 70% · Sleep 30% without vitals<br/>versioned, frozen once accepted]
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

## Technical notes

- **SwiftUI and Swift Concurrency** throughout. The collector is split into
  narrow observable signals so views re-render only for the state they use.
- **Polar BLE SDK** for raw RR and PPI, direct Bluetooth for Stryd, FTMS
  trainers and the Concept2 PM5, and optional heart-rate and power
  broadcasting to trainer apps.
- **HealthKit** for sleep stages, respiratory rate, SpO₂, wrist temperature
  and workouts, with bounded queries and guards against eager prompts.
- **On-device frameworks**: Foundation Models for the assistant, Speech for
  dictation.
- **Streaming HTTP and SSE** clients for the five cloud providers, with prompt
  caching and a deterministic intent shortcut in front of the model.
- **Storage**: an encrypted session archive, streamed raw-RR backup, opt-in
  CloudKit sync compressed and encrypted by the app before upload with the
  Apple Health data left out, and the Keychain for keys.
- **StoreKit 2** with a trial anchor that survives reinstalls.

## Layout

```
Emuqu/
├── Sources/
│   ├── Views/           # SwiftUI screens
│   │   ├── MorningResults/  # Morning report cards
│   │   ├── Onboarding/  # First-launch wizard
│   │   ├── Record/      # Recording session UI
│   │   ├── Results/     # Result display
│   │   └── Utilities/   # PDF preview, share sheet, file preview
│   ├── ViewModels/      # Screen state
│   ├── Models/          # Data types
│   ├── Collection/      # Polar BLE, HealthKit, RR collection
│   ├── Analysis/        # HRV pipeline, window selection, DFA, sleep boundaries
│   │   └── CauseDetection/  # Probable-cause analysis
│   ├── Assistant/       # Chat, providers, context, memory, voice
│   │   ├── Context/         # AssistantContext and ContextBuilder
│   │   ├── Facts/           # Typed fact catalogue, resolvers, tool router
│   │   ├── Providers/       # Apple, Anthropic, OpenAI, Gemini, Grok, DeepSeek
│   │   ├── Keys/            # Keychain wrapper for API keys
│   │   ├── Chat/            # Conversation store, user facts, dictation, citations
│   │   ├── ViewModel/       # AssistantViewModel
│   │   └── Views/           # Chat tab, bubbles, model picker, settings
│   ├── Services/        # Analysis, morning processing, reanalysis, recovery
│   ├── Protocols/       # Abstractions for injection and testing
│   ├── Storage/         # Session archive, raw backup, iCloud sync, encryption
│   ├── Import/          # RR import: CSV, JSON, Kubios, EliteHRV, Emuqu export
│   ├── Export/          # PDF reports
│   └── Utilities/       # Constants, extensions, logging, statistics
├── Assets.xcassets/     # Icons, colours, images
└── Localizable.xcstrings  # Strings, 17 languages
```

## Working on it

### Local checks

```bash
make lint
make test-coverage
make debt-budget
```

`make ci` runs every gate. `make setup-hooks` installs the repository's
pre-commit hook from `.githooks/`: SwiftLint errors block a commit, and
SwiftFormat only reports on the staged files. Most of the tree does not yet
conform to `.swiftformat`, so `make format` is a deliberate decision, not a
routine step.

### CI

Emuqu is developed by one person, pushing to `main`. Six workflows live in
`.github/workflows/`:

- **`gates.yml`** runs on every pull request and push to `main`, on a Linux
  runner: every gate in `make ci` that needs only bash and python, including
  the check that every gate is wired into CI. The planted-violation run needs
  SwiftLint, so it runs in `ci.yml`.
- **`ci.yml`** runs on every pull request and push to `main` at scope `unit`,
  on demand at any scope, and is called by `testflight.yml` at scope `full`
  before a release. It runs lint and budgets, the test suite with coverage, the
  strict-concurrency check and Thread Sanitizer, which runs the suite serially
  after a deliberately racing canary test proves that a race fails the run. Coverage is enforced against
  ratcheted floors read from `.ci/` at run time: overall, logic and views, and one per
  critical area (each source folder but `Protocols/` and `Views/`, the archive, the assistant's confirmation
  step and the log scrubber).
- **`mutations.yml`** runs the mutation harness on demand and before every
  TestFlight upload: each mutation changes one high-stakes behaviour (the
  score arithmetic, encryption, the medical-claim guard, the data purge) and
  the test suite must fail on it.
- **`performance.yml`** runs the analysis performance tests on demand.
- **`security.yml`** runs on every pull request, every push to `main` and
  weekly. It submits the SBOM to GitHub's dependency graph, so the Swift
  packages get Dependabot alerts, and on a pull request runs a dependency
  review of what it changes.
- **`testflight.yml`** builds and uploads to TestFlight, gated on `ci.yml` and `mutations.yml`.

The macOS build, the unit suite with its coverage floors and Thread Sanitizer
run on every pull request on GitHub's standard macOS runner, which costs a
public repository no Actions minutes. The UI target runs every night on `main`,
on demand, and before a release. The same scripts and budgets run locally with `make ci`.
[`docs/CI_POSTURE.md`](docs/CI_POSTURE.md) has the details, and
`./scripts/evidence_report.sh` prints what is enforced right now.

Third-party Actions are pinned to commit SHAs. Dependabot raises security
alerts; version bumps are pulled in by hand. [`.github/SECURITY.md`](.github/SECURITY.md) has the full posture.

## Documentation

Everything is under [`docs/`](docs/). Start with the maintainers guide.

| File | What is in it |
|---|---|
| [`docs/MAINTAINERS.md`](docs/MAINTAINERS.md) | The map: architecture, file structure, design principles, end-to-end flows |
| [`docs/FEATURES.md`](docs/FEATURES.md) | The complete feature list |
| [`docs/USERS_MANUAL.md`](docs/USERS_MANUAL.md) | End-user guide to every tab, screen and feature |
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | Algorithms, design decisions, subsystem detail |
| [`docs/TRAINING_LOAD.md`](docs/TRAINING_LOAD.md) | ATL, CTL and TSB from per-workout load to trajectory verdicts |
| [`docs/VOICE_AND_TOOL_USE.md`](docs/VOICE_AND_TOOL_USE.md) | The assistant's fact catalogue, tool use and voice mode |
| [`docs/LOCALIZATION.md`](docs/LOCALIZATION.md) | Source-of-truth rules and how a translation is added |
| [`docs/REFACTOR_SPEC.md`](docs/REFACTOR_SPEC.md) | The refactor spec and its non-negotiable principles |
| [`docs/REVIEW.md`](docs/REVIEW.md) | App Review notes and the pre-release flow-walk |
| [`docs/runbooks/`](docs/runbooks/) | Playbooks for a rejection, a hotfix, an incident or a deletion request |
| [`docs/adr/`](docs/adr/) | Architecture decision records |
| [`docs/CI_POSTURE.md`](docs/CI_POSTURE.md) | What CI runs on each pull request, what runs only before a release, and why |

Root-level docs: [`README.md`](README.md), [`CONTRIBUTING.md`](CONTRIBUTING.md),
[`CODE_OF_CONDUCT.md`](CODE_OF_CONDUCT.md) and [`.github/SECURITY.md`](.github/SECURITY.md).

## Privacy

Health data is processed on the device. Emuqu runs no server, has no accounts,
and sends nothing to its author unless you choose to email support, report an
AI reply or share a diagnostic log.

Some features send data to a third party, each under that provider's privacy
policy. iCloud sync is off until you turn it on, on its own onboarding screen
or in Settings. Weather for outdoor workouts, and the nearby roads the assistant answers from,
are looked up automatically while the assistant is on. Everything else is off
until you turn it on, and the hosted AI providers ask for consent first.

| Feature | What leaves the device | Where it goes |
|---|---|---|
| iCloud sync, once turned on | Session backups, raw RR data and settings, encrypted by the app before upload. Nothing read from Apple Health is uploaded, since Apple's App Review Guideline 5.1.3 keeps health information out of iCloud: each device reads Health itself | Your own private CloudKit container, for the iCloud account sync was turned on with; signed into another account, sync turns itself off |
| AI assistant, hosted | With every message: the conversation, with a summary of its older turns; the current time, your time zone, region and units, and the features you've turned off; the facts saved to the assistant's memory; your training load (ATL, CTL, TSB and their ratio) and today's recovery score; your latest reading's recovery score and tier, RMSSD, SDNN, average heart rate, overnight lowest and average heart rate, sleep time and efficiency and the score's note, with Emuqu's analysis of it (likely causes, findings, suggestions and trend); the reading before it, with its score, RMSSD and average heart rate; and any number the app corrected in an earlier reply. During a workout it also carries the sport, when you started, whether the strap is connected, and where you are: street, cross street, town, region, country, heading, speed, altitude, GPS accuracy and how old the fix is. On top of that, the data the model asks the app for. A model that can't use tools gets a summary of all your recent data instead. During a workout with a structured interval plan, the coach's AI-worded interval calls go to the selected model without you asking, with your heart rate and zone, α1, pace, distance, cadence, power, GPS coordinates and street, the weather, and today's recovery and training load; after a workout, its spoken heart rate recovery line sends those recovery numbers | The provider you choose, with your own API key, after its consent screen. DeepSeek and Gemini get none of what Emuqu reads from Apple Health or the iPhone's pedometer: no sleep, vitals, steps, distance or pace from the iPhone's pedometer, VO2 max, Apple Watch heart rate or route, or Apple Health workouts, no age, sex or weight filled from Apple Health (nor a max heart rate or zones worked out from that age), and no reply, memory fact or note written from them; they get the heart rate and HRV your strap measures and the scores and load Emuqu computes. DeepSeek processes and stores data in the People's Republic of China. |
| AI assistant, Apple Intelligence | In Quick, nothing, apart from a map lookup it makes. A question that needs a web search, with web search turned on, moves whole to the first hosted provider you've consented to that can search, with the same data a hosted turn carries. If you've consented to Grok or DeepSeek, Auto sends the questions that need more reasoning, and Deep sends every question, to that provider, with the same data a hosted turn carries. In every mode, voice turns and web searches go to the first hosted provider you've consented to, if you have one | On-device; a web search goes to the service below, a map lookup to Apple Maps, a turn sent to a hosted provider to that provider |
| Voice conversation, when the device or language can't transcribe on the device | Your speech | Apple's speech recognition service |
| Web search | Your search query, never with a number in digits, nor a number, age or sex written in English or another language Emuqu is translated into | Tavily with your Tavily key, from every AI provider; with no Tavily key and Claude set up, Anthropic with your Claude key, which gets the query alone |
| Weather for outdoor workouts | Coordinates rounded to about 1 km | MET Norway (CC BY 4.0) |
| Nearby roads and trails | Approximate coordinates | Overpass (OpenStreetMap) |
| Street names and addresses | Coordinates | Apple's geocoder and Apple Maps |
| Place search, walking directions and a workout report's route map | The area they cover | Apple Maps |
| Elevation | Route coordinates rounded to about 11 m | OpenTopoData |
| WhisperKit voice input, once chosen | Nothing about you; a fixed version of the speech model is downloaded once and each file is checked against a hash built into the app | Hugging Face (huggingface.co) |

The in-app privacy policy lists the same set in detail. HealthKit access
requires explicit permission and follows Apple's health data guidelines.

The assistant defaults to Apple Intelligence, which runs on the device. With
your own API key for Claude, ChatGPT, Gemini, Grok or DeepSeek, the chat and
your structured recovery context go to that vendor when you use it, after a
consent screen that lists exactly what it will receive. Select a hosted model
and every turn goes to it. Quick, Auto and Deep only apply while Apple
Intelligence is selected; Auto and Deep can send a turn to a consented Grok or
DeepSeek, as the table says. DeepSeek and Gemini (whose free tier trains on
what it receives, and the app cannot tell a paid key from a free one) are never
sent anything Emuqu reads from Apple Health or the iPhone's pedometer: Apple's
App Review Guidelines (5.1.2 and 5.1.3) don't allow it. Questions and replies
are screened on the device for medical red flags, and any reply can be
reported from its long-press menu.
API keys live in the iOS Keychain and are never synced to iCloud.

## License

Copyright © 2024-2026 Chris Sharp.

Source-available under the [PolyForm Strict License 1.0.0](LICENSE). You may
read the source, study it, and build and run it for yourself for any
noncommercial purpose. You may not change it, redistribute it, or use it
commercially. This is one person's app, published so the work can be seen. It
is not a community project and does not take contributions or pull requests.
For any other use, contact the copyright holder.

Additional permission from the copyright holder: to build and run the app on
your own devices, you may change the signing team, bundle identifiers, app
group and iCloud container identifiers in the project settings. Nothing else.

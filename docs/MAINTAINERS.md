# Emuqu — Maintainer's Guide

> **This is the map.** Start here if you are taking over, auditing, or first
> exploring the codebase. It explains what Emuqu is, how the code is organized,
> the design rules everything follows, where every subsystem lives, and how the
> major flows move data end-to-end. It links out to the deep-dive docs rather
> than duplicating them — those are the source of truth for their subjects; this
> file is the source of truth for *how the pieces fit together and where to find
> them*.
>
> **Golden rule for this document:** it is a **map, not a mirror.** It records
> structure, responsibilities, and pointers — not algorithm internals or full
> API signatures (those live in [`ARCHITECTURE.md`](ARCHITECTURE.md) and in
> the code). When the code and this map disagree,
> **the code wins** — fix the map. See [§13 Keeping this document
> current](#13-keeping-this-document-current).

---

## 0. How to use this document

**If you are a human onboarding**, read §1 → §2 → §3 → §4 in order, then jump to
whichever subsystem you'll be touching (§5, §7, §8). Keep §5 (file map) and §12
(glossary) open in another tab.

**If you are an AI assistant answering a question about this repo**, use the
routing table below to jump straight to the relevant section, then follow its
file and symbol citations into the code. Every claim here is anchored to a file
so you can verify before answering.

### Quick routing — "I want to…"

| I want to… | Go to | Primary code |
|---|---|---|
| Understand what the app is and its external dependencies | [§1](#1-what-emuqu-is) | — |
| See the layered architecture / big picture | [§2](#2-architecture-at-a-glance) | — |
| Learn the coding rules & conventions before editing | [§3](#3-code-design-philosophy) | [`REFACTOR_SPEC.md`](REFACTOR_SPEC.md) |
| Find where a file or feature lives | [§5](#5-directory--file-map) | `Emuqu/Sources/` |
| Understand the core data types (the nouns) | [§6](#6-the-core-data-model) | `Emuqu/Sources/Models/` |
| Trace a flow end-to-end (the verbs) | [§7](#7-end-to-end-flows) | see each flow |
| Work on recording / HRV analysis / scoring | [§8.1](#81-recording--analysis) | [`ARCHITECTURE.md`](ARCHITECTURE.md) |
| Work on the AI assistant ("Flo") | [§8.4](#84-the-ai-assistant-flo) | [`FLO_ARCHITECTURE.md`](FLO_ARCHITECTURE.md) |
| Work on training-load math | [§8.2](#82-workout--training-load) | [`TRAINING_LOAD.md`](TRAINING_LOAD.md) |
| Understand storage / iCloud sync | [§8.5](#85-storage-sync--export) | [`ARCHITECTURE.md`](ARCHITECTURE.md#storage--sync) |
| Add a translation / localize a string | [§9.2](#92-localization) | [`LOCALIZATION.md`](LOCALIZATION.md) |
| Build, test, or ship | [§10](#10-build-test-ci--tooling) | `Makefile`, `.github/` |
| Handle an incident / App Store rejection / data-deletion request | [§11](#11-operations--runbooks) | [`runbooks/`](runbooks/) |
| Find the right doc for a topic | [§4](#4-documentation-map) | `docs/` |
| Look up a domain term (RMSSD, α1, TRIMP, ATL/CTL/TSB…) | [§12](#12-glossary) | — |
| Update this document correctly | [§13](#13-keeping-this-document-current) | — |

### Table of contents

1. [What Emuqu is](#1-what-emuqu-is)
2. [Architecture at a glance](#2-architecture-at-a-glance)
3. [Code-design philosophy](#3-code-design-philosophy)
4. [Documentation map](#4-documentation-map)
5. [Directory & file map](#5-directory--file-map)
6. [The core data model](#6-the-core-data-model)
7. [End-to-end flows](#7-end-to-end-flows)
8. [Subsystem reference](#8-subsystem-reference)
9. [Cross-cutting concerns](#9-cross-cutting-concerns)
10. [Build, test, CI & tooling](#10-build-test-ci--tooling)
11. [Operations & runbooks](#11-operations--runbooks)
12. [Glossary](#12-glossary)
13. [Keeping this document current](#13-keeping-this-document-current)

---

## 1. What Emuqu is

Emuqu is an **HRV (heart-rate-variability) recovery app for iOS and
watchOS**, with a live workout recorder and an integrated, provider-agnostic
AI assistant ("Flo"). It reads raw RR/PPI intervals from Polar Bluetooth
sensors, computes HRV metrics (the time-domain arithmetic is checked against
PhysioNet ECG-derived reference recordings; the composite recovery score is
not validated against outcomes, and the app says so), blends them with sleep
and vitals data from HealthKit into a daily recovery score, and lets the user
interrogate all of it in natural language.

- **@main entry:** `enum EmuquMain` (`Emuqu/EmuquApp.swift`) runs the pre-launch hooks, then hands off to `struct EmuquApp`
- **Marketing version 1.0 / build 3**, `PRODUCT_BUNDLE_IDENTIFIER com.chrissharp.flowrecovery` (`Emuqu.xcodeproj/project.pbxproj`)
- **Deployment targets:** iOS **17.0** minimum; watchOS **11.6**. Feature floors: narrative translation needs iOS 18.0, Apple Intelligence needs iOS 26.0 (hosted AI providers work on 17.0+).
- **App Group:** `group.com.chrissharp.flowrecovery` (shared container for the archive, backups, breadcrumbs, feedback).
- **UI:** SwiftUI throughout, MVVM-ish, Swift Concurrency (async/await + actors).

### System context (what talks to what)

```
                    ┌──────────────────────── iPhone (Emuqu app) ─────────────────────────┐
   Polar H10 /      │                                                                      │
   Verity Sense ───BLE──▶ Collection ──▶ Analysis ──▶ Storage ◀──CloudKit──▶ iCloud (user's │
   (RR / PPI)       │   (RRCollector,      (HRV,        (Archive,   private DB)             │
                    │    PolarManager)      scoring)     JSON+SHA)                          │
   Stryd / FTMS /   │        │                              │                              │
   Concept2 PM5 ───BLE──▶ WorkoutRecorder                   │                              │
   (power/cadence)  │        │                              ▼                              │
                    │        │                        Views (SwiftUI) ◀── ViewModels       │
   Apple Watch ──WatchConnectivity──▶ WatchConnectivityBridge   │                          │
   (mirror + HR)    │                              │            ▼                          │
                    │  HealthKit ◀── sleep/vitals/workouts ─▶ Assistant ("Flo") ──HTTPS──▶ Anthropic /
                    │  (read + write-back)                     tool-use over               OpenAI / Gemini /
                    │                                          Fact Catalog                Grok / DeepSeek
                    │  CoreLocation / MapKit / MET Norway / OSM (workout road + weather)   (BYO key)
                    │  Apple Intelligence (on-device LLM, iOS 26+) ◀── default provider    │
                    └──────────────────────────────────────────────────────────────────────┘
```

External systems, and where each is owned in code:

| External system | Purpose | Owned by |
|---|---|---|
| Polar H10 / Verity Sense (BLE) | Raw RR/PPI capture | `Emuqu/Sources/Collection/PolarManager.swift` |
| Stryd, FTMS trainers, Concept2 PM5 (BLE) | Workout power/cadence/rowing | `Emuqu/Sources/Collection/FootPodManager.swift`, `Concept2Manager.swift` |
| Apple HealthKit | Sleep, vitals, workouts, HR (read + write-back) | `Emuqu/Sources/Collection/HealthKitManager.swift` and the query types it composes |
| Apple CloudKit (private DB) | Cross-device session backup | `Emuqu/Sources/Storage/CloudKitSyncManager.swift` |
| Apple Watch | Live workout mirror + optional strap | `Emuqu/Sources/Services/WatchConnectivityBridge.swift`, `EmuquWatch Watch App/` |
| Apple Intelligence (Foundation Models) | Default on-device LLM | `Emuqu/Sources/Assistant/Providers/AppleFoundationProvider.swift` |
| Anthropic / OpenAI / Gemini / Grok / DeepSeek | BYO-key cloud LLMs | `Assistant/Providers/*Provider.swift` |
| StoreKit 2 | Monthly subscription (first month free) or lifetime one-time purchase; a 30-day $0 trial an earlier build started runs to its end; paywall on | `Emuqu/Sources/Services/StoreKitManager.swift`, `Emuqu/Sources/Services/EntitlementAnchor.swift` |
| MET Norway / OpenStreetMap / Apple Geocoder | Workout weather, trails, road names | `Emuqu/Sources/Services/WeatherService.swift`, `TrailDiscoveryService.swift`, `RoadGeocodingService.swift` |
| Tavily, or Anthropic with the Claude key (optional) | Opt-in web search for the AI, every cloud model; Tavily when its key is saved, else Anthropic's search with the Claude key once Claude is set up; queries screened for figures and sex | `Emuqu/Sources/Services/WebSearchService.swift`, `Emuqu/Sources/Services/ClaudeWebSearchRelay.swift`, `Emuqu/Sources/Services/WebSearchQueryScreen.swift`, `Emuqu/Sources/Services/SpelledNumberWords.swift` |

For the full user-facing feature list see [`FEATURES.md`](FEATURES.md) and
[`USERS_MANUAL.md`](USERS_MANUAL.md).

---

## 2. Architecture at a glance

Emuqu is a **single iOS app target** (`Emuqu`) plus a **watchOS companion**
(`EmuquWatch Watch App`), two test targets (`EmuquTests`, `EmuquUITests`), and a set of
docs/scripts. There is no backend server and nothing goes to the developer. The
only network destinations are: the cloud AI providers the user consented to
(own key); Tavily (opt-in web search, own key, for every cloud model), or
Anthropic's search with the Claude key when no Tavily key is saved;
MET Norway (workout weather with location
rounded to ~1 km); Overpass/OpenStreetMap (trails and nearby
roads); Apple's geocoder and Apple Maps (`MKLocalSearch`, `MKDirections`, and
the workout PDF's `MKMapSnapshotter`); OpenTopoData (route
elevation, after the workout); Hugging Face (one-time WhisperKit model
download); Apple CloudKit (iCloud sync, off until the user turns it on,
encrypted on device before upload, Apple Health data left out); Apple's server speech recognizer when on-device recognition
isn't supported; and StoreKit/the App Store.

### The layered module structure

All app source lives under `Emuqu/Sources/`, organized **by domain layer**. Data
flows roughly top-to-bottom on capture and bottom-to-top on display:

```
  Views/  ViewModels/            ← SwiftUI screens + per-screen state (the shell)
      ▲            │
      │            ▼
  Assistant/                     ← "Flo": chat + voice + tool-use over a Fact Catalog
      ▲            │
      │            ▼
  Services/                      ← cross-cutting app services (IAP, morning processing,
      ▲            │                location, notifications, translation, Watch bridge)
      │            ▼
  Analysis/  Export/  Import/     ← pure-ish physiology math, report generation, data I/O
      ▲            │
      │            ▼
  Collection/                    ← sensor capture + recording state machine (RRCollector,
      ▲            │                PolarManager, WorkoutRecorder, HealthKitManager)
      │            ▼
  Storage/                       ← on-disk JSON archive, encryption, CloudKit sync
      ▲            │
      │            ▼
  Models/  Protocols/  Utilities/ ← domain types, DI seams, Constants/Theme/Extensions
```

- **`Collection/` is the biggest and most stateful layer** — it owns the live
  hardware and the recording lifecycle. Its heart is `RRCollector`, decomposed
  into ~21 `RRCollector+*` extension files and five `@MainActor`
  `@Observable` **sub-objects** (see §9.1).
- **`Analysis/` is the physiology brain** — signal processing (artifact
  detection, time/frequency/DFA), window selection, the recovery-score
  calculator, sleep staging, baselines/trends, and workout analytics.
- **`Assistant/` is a near-self-contained module** — its only app-specific
  seam is the Fact Catalog resolvers. It
  has its own spec: [`FLO_ARCHITECTURE.md`](FLO_ARCHITECTURE.md).
- **`Views/` is the largest file count** (~205 files) but the thinnest logic —
  screens observe view models / collector sub-objects and render.

### The C4 "container" view

| Container | What it is | Key entry file |
|---|---|---|
| **Emuqu (iOS app)** | The whole product | `Emuqu/EmuquApp.swift` → `Emuqu/Sources/Views/MainTabView.swift` |
| **EmuquWatch (watchOS)** | Live-workout mirror + wrist controls + optional direct strap | `EmuquWatch Watch App/WatchApp.swift` |
| **EmuquTests** | Unit tests (278 files) | `EmuquTests/` + `Emuqu.xctestplan` |
| **EmuquUITests** | XCUITest UI tests (18 files) | `EmuquUITests/` |

### The five tabs (navigation spine)

The UI is a 5-tab bar defined by `MainTabView.Tab`
(`Emuqu/Sources/Views/MainTabView.swift`). Two tabs can be hidden (Fitness
via Settings → Training; Flo via its master toggle), collapsing to as few as 3.

| Tab (`Tab` case) | Label | Root view | Purpose |
|---|---|---|---|
| `.dashboard` | Dashboard | `DashboardV2View` | Recovery score ring, recent sessions, "Ask Flo" + report toolbar. |
| `.record` | Record | `RecordView` | Start/monitor an HRV reading (overnight or quick); data recovery. |
| `.fitness` | Fitness | `FitnessTabView` | Live workout recording + post-workout summary/PDF. |
| `.coach` | **Flo** | `CoachHomeV2View` | Conversational AI assistant. |
| `.more` | More | `MoreMenuView` | Trends, Settings, Help, About (History nests here / under Dashboard). |

> Retired enum cases (`.assistant`, `.history`, `.trends`, `.settings`) survive
> only for deep-link/back-compat routing (`MainTabView.Tab`).

---

## 3. Code-design philosophy

The single source of truth for how code should be written here is
[`REFACTOR_SPEC.md`](REFACTOR_SPEC.md) — a **standing
specification**, not a feature list. It applies to every sweep through the code.
This section is the short version; read the spec before any non-trivial change.

### The four pillars

1. **Refactor = behavior preserved, structure upgraded.** If behavior changes,
   it is a *feature change* and must be a separate, explicit step.
2. **Functional core, imperative shell.** Pure logic inside; side effects
   (BLE, disk, network, HealthKit, UI, time, randomness) pushed to the edges.
3. **Make illegal states unrepresentable.** Encode invariants in types and
   validation, not tribal knowledge.
4. **Small, explicit, boring.** Boring code ships, debugs, and refactors well.

### Non-negotiables (enforced culturally + by CI budgets)

- **Pure functions first**, **immutable/one-directional data flow**, **single
  responsibility**, **small functions** (5–15 lines target, 20 a yellow flag),
  **meaningful names** (`calculateOvernightHrvBaseline`, not `processData`).
- **Composition over inheritance**; protocols only where they *reduce* coupling.
- **Explicit error handling** — no swallowed errors, no empty catches; the
  `.ci/try_optional_budget.txt` guard caps silent `try?` usage.
- **Zero tolerance for magic** — no hidden global mutable state, no
  stringly-typed APIs, **no magic numbers in logic**. All thresholds live
  centralized and named in `Emuqu/Sources/Utilities/Constants.swift` (+`RecoveryScoreConstants.swift`).
- **Explicit dependency wiring** — the only place allowed to create real
  dependencies is the wiring/boundary shell. `RRCollector.makeDefault()` is the
  production composition root (there is no DI framework); the `Protocols/` seams
  exist for test doubles.

### Conventions you will see everywhere (so you can pattern-match)

| Convention | What it looks like | Why |
|---|---|---|
| **Extension file-splitting** | `Foo.swift` + `Foo+Bar.swift`, `Foo+Baz.swift` | Keep each file readable in one sitting; one concern per file. A file is named for the type it extends (`scripts/check_file_names.sh`). Splitting a file does not split a type: a part takes only what it uses (`scripts/check_coupling_budget.sh`). |
| **Centralized constants** | `Constants.swift` namespaced enums (`RecoveryScoreConstants`, `ScoringWeights`, `FeatureFlags`, …) | No magic numbers in logic; scoring thresholds auditable in one place. |
| **Centralized theme** | `Utilities`/`Views` `AppTheme` / `Theme.swift` | Colors, typography, accent themes in one surface. |
| **Per-screen archive subscription** | each screen owns its own `recentSessionsAsync(...)` refresh `Task` | Load limits are per-screen, not tab-routing-dependent (see [`ARCHITECTURE.md` → UI Session Load Contract](ARCHITECTURE.md#ui-session-load-contract)). |
| **Sub-object observation** | views observe `collector.deviceStatus`, not `collector` | The parent `RRCollector` publishes nothing after decomposition; observing it silently breaks re-render (§9.1). |
| **Kill switches, not deletions** | `FeatureFlags` per-provider/per-feature switches | Disable a risky path in a release without ripping code out (§9.5). |
| **Fail loud, degrade explicitly** | `nil` with a `missingReason`, `Status` enums (e.g. LiveDFA warmup/stalled/ok) | No silent fallbacks that hide broken data. The AI's tool envelope carries `missingReason` so absence is structural. |
| **Sorted-keys JSON on cache paths** | `JSONEncoder.outputFormatting = [.sortedKeys]` for LLM tool schemas | One byte of key-order drift misses the provider prompt cache (P0 rule). |

### What NOT to do

No sweeping rewrites, no "while I'm here" changes, no new abstraction that
doesn't delete more complexity than it adds, no new global/hidden state, no new
magic numbers. Hold every change to the [Refactor Completion Checklist](REFACTOR_SPEC.md#refactor-completion-checklist-hard-gate).
CI measures only part of it: `scripts/check_refactor_spec_conformance.sh` checks
function, operator, property, observer, init and deinit length, nesting depth,
commented-out code and empty catches (on the watch target too), and other gates own `try?`, `.shared` and log redaction. Magic numbers
are not checked by any gate (`.swiftlint.yml` does not enable `no_magic_numbers`),
nor are the judgement items, so review is what holds them.

---

## 4. Documentation map

Everything under `docs/` plus the root docs. **This guide (`MAINTAINERS.md`) is
the index; the others are the depth.**

| Doc | Scope — read it when you need… | Size |
|---|---|---|
| [`MAINTAINERS.md`](MAINTAINERS.md) *(this file)* | Orientation: structure, file map, flows, cross-references | — |
| [`../README.md`](../README.md) | Overview, requirements, navigation, tech highlights | — |
| [`FEATURES.md`](FEATURES.md) | The full feature list | — |
| [`USERS_MANUAL.md`](USERS_MANUAL.md) | End-user behavior of every tab, screen, and feature | ~1800 ln |
| [`ARCHITECTURE.md`](ARCHITECTURE.md) | **Algorithms & design decisions** — recording strategy, HRV math, window selection, recovery-score tiers, sleep pipeline, storage, location subsystems, workout math | ~1510 ln |
| [`FLO_ARCHITECTURE.md`](FLO_ARCHITECTURE.md) | **The AI module spec** — turn lifecycle, provider matrix, Fact/tool system, routing, voice, safety gates | ~440 ln |
| [`VOICE_AND_TOOL_USE.md`](VOICE_AND_TOOL_USE.md) | AI fact catalog contents, tool-use path, voice-mode design, known failure modes | ~950 ln |
| [`hrv-reference-data.md`](hrv-reference-data.md) | What the HRV-metric reference data validates, and what it cannot | — |
| [`TRAINING_LOAD.md`](TRAINING_LOAD.md) | End-to-end ATL/CTL/TSB derivation: per-workout load → EWMA → verdicts | ~260 ln |
| [`LOCALIZATION.md`](LOCALIZATION.md) | Source-of-truth rules, how to add a translation, what not to localize | ~190 ln |
| [`REFACTOR_SPEC.md`](REFACTOR_SPEC.md) | **The coding standard** — principles, non-negotiables, completion checklist | ~430 ln |
| [`CI_POSTURE.md`](CI_POSTURE.md) | What CI runs, where, and what it costs | — |
| [`REVIEW.md`](REVIEW.md) | Review checklist for a change | — |
| [`adr/`](adr/) | Architecture decision records | — |
| [`runbooks/`](runbooks/) | Operational playbooks — incident, hotfix, App Store rejection, data deletion | — |

### Topic ownership — one source of truth per topic

To keep the docs non-redundant, **each topic is *stated* in exactly one doc;
every other doc *links* to it rather than restating it.** Redundancy is how docs
drift (the AI tool-call budget was once documented as `4` in ARCHITECTURE while
the code and VOICE said `8`). When you're about to write a fact that lives in
another doc's territory, link instead. The only allowed overlap is a short
orientation *summary* that points onward — never a second copy of the details.

| Topic | Single source of truth | Everyone else |
|---|---|---|
| What the app does (features) | `FEATURES.md` | link, don't restate |
| How to use each screen | `USERS_MANUAL.md` | link |
| Physiology & algorithm design (HRV, scoring, sleep, windows) | `ARCHITECTURE.md` | link |
| Training-load derivation (TRIMP → ATL/CTL/TSB) | `TRAINING_LOAD.md` | link |
| **AI module internals** (routing, tool-use, providers, voice, prompt cache) | `FLO_ARCHITECTURE.md` (+ `VOICE_AND_TOOL_USE.md` for fact-catalog contents & voice field-notes) | link — `ARCHITECTURE.md` keeps **only** the fitness-integration seam |
| Coding standard | `REFACTOR_SPEC.md` | link |
| Localization workflow | `LOCALIZATION.md` | link |
| Ops playbooks | `runbooks/` | — |
| Where things live / how it all fits (this map) | `MAINTAINERS.md` | — |

**Precedence:** when two docs disagree, prefer the one that *owns* the topic
above. When any doc disagrees with the code, **the code wins** — fix the doc.

---

## 5. Directory & file map

The exhaustive "where does X live" reference. Counts are approximate and will
drift — treat them as scale indicators, not invariants. Directories are under
`Emuqu/Sources/` unless noted.

### 5.0 Top-level repository

| Path | Purpose |
|---|---|
| `Emuqu/` | Main iOS app target (source, `Assets.xcassets`, `Info.plist`, entitlements, `Localizable.xcstrings`). |
| `Emuqu/EmuquApp.swift` | `@main` (`EmuquMain`) and `EmuquApp` — launch, singleton wiring, deferred boot, launch-modal gating. |
| `Emuqu/Sources/` | All app Swift source, by layer (below). |
| `EmuquTests/` | Unit tests (278 files). |
| `EmuquUITests/` | XCUITest UI tests (18 files). |
| `EmuquWatch Watch App/` | watchOS companion (§8.6). |
| `Emuqu.xcodeproj/` | Xcode project (last upgraded with Xcode 27.2; CI selects Xcode 27.2). |
| `Emuqu.xctestplan` | Test plan used by CI + `make test`. |
| `docs/` | All documentation (§4). |
| `scripts/` | CI/dev shell + python (coverage floor, lint budgets, sim destination, hook install). |
| `Tools/copy_linter/` | `lint.py` + `prohibited_terms.json` — "copy perimeter" that fails on a user-facing string matching a prohibited medical-claim pattern. |
| `.ci/` | Plain-text numeric budgets (swiftlint warnings, large-file count, coverage floor, `try?` budget, shared-usage budget). |
| `.github/` | `workflows/` (`ci.yml`, `gates.yml`, `security.yml`, `performance.yml`, `testflight.yml`), CODEOWNERS, dependabot, `SECURITY.md`. |
| `.githooks/pre-commit` | SwiftFormat + SwiftLint before commit (install via `make setup-hooks`). |
| `Makefile` | Dev/CI entry points (§10). |
| `README.md`, `LICENSE` | Overview; PolyForm Strict 1.0.0 source-available, no-derivatives license. |
| `.swiftlint.yml` / `.swiftformat` | Lint & format config. |
| `.env.example` | Local overrides for the coverage script (SCHEME/PROJECT/MIN_COVERAGE). |

### 5.1 `Analysis/` — physiology math + scoring (~83 files)

The signal-processing and scoring engine. Mostly pure transforms.

- `HRVAnalysisPipeline.swift` — top-level orchestrator: raw RR → `AnalysisResult`.
- `RecoveryScoreCalculator.swift` (+`+Composite`, `+Tiers`, `+Training`, `+InputTypes`; readiness in `ReadinessScoring`, vitals in `VitalsScoring`, tier composition in `ScoreDetailBuilder`) — composite 0-100 recovery score (HRV 60 / Sleep 25 / Vitals 15).
- Signal metrics: `TimeDomainAnalysis`, `FrequencyDomainAnalysis`, `NonlinearAnalysis`, `DFAAnalysis`, `LiveDFAAnalyzer` (rolling α1 during workouts).
- `WindowSelector.swift` (+`+Evaluation`, `+Filters`) — picks the best recovery window (score = RMSSD × stability), not raw peak RMSSD.
- Workout analytics: `WorkoutAnalyzer.swift`, `WorkoutAnalysisSnapshotBuilder.swift`, `WorkoutLiveTrends.swift`, `WorkoutAlpha1Reanalyzer`, `BarometricAltitudeProcessor`, `TopoElevationService`.
- Baselines/trends/load/sleep: `BaselineTracker`, `TrendAnalysis`, `TrainingLoadRegistry`, `HeatAcclimation`, `SleepScienceAnalyzer`, `SleepResolver`, `AnalysisSummaryGenerator` (narrative).
- Track I/O: `CSVExporter`, `GPXExporter`, `TCXExporter`, `GPXImporter`.
- `ArchiveAccessFailure` — whether a failed archive read or write may clear by itself (a locked device, a full disk, a locked keychain); the launch scans stay open for another try only on those.
- **`CauseDetection/` (7 files)** — rule engines explaining *why* a score is high/low: `CauseDetector` + Metric/Pattern/Positive/Severe/Sleep/Tag detectors.

### 5.2 `Collection/` — sensor capture + recording lifecycle (~160 files)

The largest, most stateful layer. Owns hardware and the recording state machine.

- **`RRCollector.swift`** — the composition of the HRV recording. It owns the
  observable state objects (§9.1) and builds each coordinator once over only
  the parts it uses: `MorningSessionPipeline` (process, analyse, accept),
  `DeviceRecordingSession` (capture to the strap's memory),
  `OvernightStreamingCoordinator` (bluetooth-central overnight capture and the
  gather that ends it), `SessionRecoveryCoordinator` (rescuing a recording that
  did not end cleanly), `QuickReadingSession`, `CollectorSessionControl`
  (pause, resume, finish, discard) and `CollectorBindings` (strap, Health and
  iCloud state republished for the views). They call in one direction: session
  control calls overnight streaming and the morning pipeline; overnight
  streaming, recovery and device recording call the morning pipeline; the
  morning pipeline calls none of them. None holds the collector. Each file is
  named for the type it extends (`MorningSessionPipeline+Processing.swift`).
- `PolarManager.swift` (+`+Streaming`, `+Recording`, `+Observers`) — Polar BLE. `PolarSDKFactory` builds the SDK handle with its Core Bluetooth restore identifier; `StrapRestoration` decides, at launch, whether a background relaunch for the strap continues an overnight recording iOS ended (`NightContinuation` does it, through the paused-night rebuild and resume).
- `HealthKitManager.swift` composes Apple Health by job: `HealthKitAccess` (the store, settings and bounded queries), `HealthObservation` (observer queries and data versions), `HealthKitAuthorization`, `HealthKitBackfill`, and the query types `HeartRateHealthQueries`, `SleepHealthQueries`, `VitalsHealthQueries`, `TrainingHealthQueries`, `ProfileHealthQueries` and `HealthWriteAndObserve` (exports, sleep trends and the observers, which write and observe, a different job with different failure modes). `HealthKitService` is the `HealthKitServiceProtocol` the analysis services take.
- Apple Health write-back: `HealthExportIdentity` stamps every sample and workout the app exports with the session's sync identifier and a rising sync version, so a re-export replaces the earlier copy rather than adding one; `HealthKitWorkoutExport` (the workout, with its samples and route) and `HealthWriteAndObserve.swift` (`HealthSampleReplacer`, `removeExports` for a session deleted forever, and `HealthSampleWatch`, the anchored observer that hands the app other sources' new samples). A workout saved while the phone was locked, when its earlier exports could not be read, is noted in `PendingWorkoutReplacements` and its earlier copies are deleted on the next return to the app.
- `WorkoutRecorder.swift` (+`+Lifecycle`, `+Ticker`, `+Start`, `+Stop`, `+Metrics`) — live workout; with `WorkoutLocationManager`, `WorkoutMotion`, `WorkoutPedometer`, `WorkoutHR`. `WorkoutAIContextBuilder` owns everything the assistant is told about a workout in progress (context snapshot, route topology, climbs ahead, live weather, interval progress, threshold breaches, split paces, grade) — the recorder's largest piece that is not the recording pipeline.
- Extra devices: `Concept2Manager` (PM5 rower), `FootPodManager` (Stryd RSC + FTMS bike), `ZwiftPeripheralBroadcaster`; `BLEReconnectBackoff` (the waits between their mid-workout reconnects). `StrapSensorActions` (`PolarManager.sensorActions`) holds what the strap screens ask of the link — find, pair, forget, drop, stop a transfer — so no view orders link calls itself.
- Recording support: `BackgroundAudioManager` (per-cue audio session for spoken workout cues), `BreathingAudioManager`, `IntervalController`, `SleepMergingPipeline` (`SleepData` itself is in `Models/`), `TrainingLoad`/`TrainingMetrics`, `RecoveryVitals`, `SessionState`, `RecordingPhase`.
- **Pure logic kept out of the big three.** Each of these is a namespace or
  value type with its own test suite, so it can be reached and tested without
  going through a 3,000–5,000-line class:

  | Type | What it owns | Why it is separate |
  |---|---|---|
  | `METLookup` | Ainsworth / Concept2 MET tables by sport and pace | Feeds active energy written to Apple Health; the tables had no test |
  | `WorkoutTickState` | `TrackBackupWatermark`, `AutoPauseDetector` | Compare-then-assign across three cursors, and two counters plus their thresholds, that only ever moved together |
  | `WorkoutStartCue` | Haptic + chime + spoken start confirmation, and the compact-voice cache the spoken cues share | Self-contained mechanism; the speech is `StartCueSpeaker`'s (an actor on its own serial queue, so the voice lookup and `speak` block neither the main actor nor a Swift concurrency thread) and the haptic `HapticCuePlayer`'s |
  | `SleepRefreshPolicy` | May sleep be refreshed; is it an improvement; what to update | Scoring-window and onset logic that needs direct tests |
  | `HRSleepEstimator` | Sleep boundaries inferred from heart rate alone | One onset clamp shared by every HR-based detector |

### 5.3 `Assistant/` — the "Flo" AI subsystem (~118 files)

Near-self-contained; see [`FLO_ARCHITECTURE.md`](FLO_ARCHITECTURE.md). Layout:

- **root:** `VoiceConversationController.swift` (+`+Audio`) — app-wide voice chat; `VoiceEchoHeuristics` — the tokeniser barge-in counts new words with, the token-overlap rules that drop the app's own speech heard back while echo cancellation is not running (`VoiceConversationController.echoCancelled`), and `mustReachGuard`, which sends a message that gets the crisis, symptom or injury reply to the guard when it interrupts a spoken reply, so it is answered; `SpeechPlaybackSink` / `SpeechPlaybackLedger` — every spoken line played through the voice engine (so voice processing can cancel it), with a playback generation that `cancel()` moves on; `WorkoutVoiceCoach`, `WorkoutTriggerEngine`, `WorkoutMileMarkerEngine`, `TurnAlertEngine`, `TurnMarkerEngine` — mid-workout spoken coaching; `CoachCueSpeech` — the coach lines the voice controller speaks, each claiming the workout-cue audio session before it is spoken, and the scripted line an AI-worded interjection falls back to; `MedicalQueryGuard`, `CoachVoiceGuard`, `MetricsVerifier` — safety guards; `TTSTextNormalizer`, `SpokenTextChunker`, `PhoneticOverrides` — speech prep; `CoachPrompt` — an AI-worded coach line's prompt, worded per provider; `WorkoutAIContext+Sharing` — the live fact sheet without the Apple Watch heart rate and the pedometer's cadence, distance and paces for a provider not given Apple Health; `ReplyNumberGrounding` (+`Sources`) — the check that every number a reply states is in the turn's data, by kind (`GroundingKind`, `GroundingSources`).
- **`Providers/`:** `AIProvider.swift` (protocol + ToolSpec + stream event) + `AppleFoundationProvider` (on-device) and its `AppleFoundationToolAdapter`/`AppleToolSchema` (each tool's parameters as a guided-generation schema)/`AppleToolDispatcher`, `AppleFactExtraction` (memory suggestions by guided generation), `AnthropicProvider`, `OpenAIProvider`, `GeminiProvider`, `GrokProvider`, `DeepSeekProvider`, `OpenAICompatibleStreamer`, `ProviderStream`, `ProviderRegistry`.
- **`Facts/`:** `AppFactResolver.swift` (the factory) and one `*Facts.swift` file per group of namespaces (`SleepFacts`, `WorkoutFacts`, `LiveNavigationFacts`, …), which read services only through `FactServices`, built for one provider's `HealthDataSharing`; `FactArchive` (the archive as that provider may see it; `HealthKitSourceLedger`, one per archive), `FactTrainingMetrics`, `AppleHealthWithheld` (the `notSharedWithProvider` answer and the registry's key gate); `AssistantTimeout` (every wait's length, named); `FactCatalog`, `FactKey`, `FactValue`, `CompactToolRouter`, `SmartProviderRouter`, `TierProviderMapper`, `CapabilityClassifier`, `SentenceEmbedder`, `DeterministicIntent`, `AppleContextCompactor`, `LLMCacheTelemetry`.
- **`Chat/`:** `ConversationStore`, `AssistantInbox`, `SpeechInputManager`, `WhisperKitSTTBridge`/`STTProvider`, `UserFactsStore`, `AssistantEmailBridge`, `AssistantCitationResolver`, `PrefabQuestions`, `AnalysisSummaryCache`, `AssistantContextSource`, `ConversationSummary` (a rolling summary with its mark; `ConversationSummaries`, one per sharing).
- **`Context/`:** `AssistantContext` (+`Changes`: today against the session before and the baseline, computed by the app), `ContextBuilder`, `AppKnowledgeBase`, `ScoreWeightsText` (the score's weights as the prompts and reference write them, from `ScoringWeights`), `LiveWorkoutBroker`, `LiveWorkoutFeed` (the live workout as one provider may see it), `HealthDataSharing` (what a provider may be given, from `ProviderID.dataUse`).
- **`ViewModel/`:** `AssistantViewModel.swift` and its `+*` extensions (`+Sending`, `+HistoryWindow`, `+Memory`, …); `AssistantTurnRouter*.swift` and `AssistantToolRunner*.swift`, the turn's routing and tool loop; `TurnFactRegistries` — the registry each round's provider resolves its tool calls through.
- **`Views/`:** `AssistantChatView`, `ChatBubble`, `ModelPicker`, `ProviderConsentSheet`, `AIAssistantSettingsPage`, `DisclaimerSheet`, `CitationQuickView`, `TypingIndicator`, `PrefabQuestionChips`.
- **`Keys/`:** `APIKeyStore.swift` — Keychain-backed provider key store.

### 5.4 `Services/` — cross-cutting app services (~55 files)

- Launch: `EmuquAppDelegate` + `LaunchRegistration` — what the system can wake the app for, registered before any scene (§7.1).
- IAP + platform: `StoreKitManager` (monthly subscription and lifetime one-time purchase) + `EntitlementAnchor` (durable trial/beta anchor), `WatchConnectivityBridge` (Watch↔phone; `+Transport` holds the queued-transfer and send-timeout rules), `WatchWorkoutControl` (answers every Watch request: start, stop, pause, resume, acknowledge, voice chat), `WatchWorkoutLaunch` (opens the Watch app for a workout the iPhone starts), `DataPurgeService` ("Delete all my data"; `+Defaults` holds the preferences sweep) + `PurgeGate` (the process-wide lock it holds: archive writes are refused and uploads skipped while it runs).
- Recovery/morning pipeline: `ReanalysisService` (its write-back is `RescoreWrite`: a rescore lands only while the stored copy's inputs still match the copy it read), `MorningProcessingService`, `MorningNotificationScheduler`, `SessionRecoveryService`, `SessionAcceptanceService`, `WorkoutRecoveryService`, `PowerStatePolicy`.
- Location/road/nav stack: `AmbientLocationService`, `RoadGeocodingService`, `RoadGraphService`, `RoadAwarenessEngine`, `DirectionsService`, `ActiveRouteSession`, `LocationFinder`, `TrailDiscoveryService`, `SurroundingsPOIService`, `JourneyIntelligenceService`, `BreadcrumbRecorder`/`BreadcrumbStore`, `AudioSessionCoordinator`.
- Screen: `ScreenWakeController` — the one owner of the idle timer and of a brightness override. Each flow that keeps the screen on (a strap download, Get Me Back) takes a hold and gives it back; auto-lock comes back only when the last hold is released.
- Data/localization: `LanguageManager` (localization singleton), `NarrativeLanguage` (bundle and locale for runtime-assembled text), `WeatherService`, `WebSearchService`.

### 5.5 `Storage/` — persistence, encryption, sync (~49 files)

- `SessionArchive.swift` (+`+StoreAPI`, `+Write`, `+Retrieve`, `+FoldedRecordings`, `+OrphanFiles`, `+Repair` and the rest of its `+` files; `ArchiveIndexState` holds the index; merge logic in `SessionMerger`, migrations in `ArchiveMigrations`) — the on-disk session archive (JSON in the App Group, SHA-256 integrity, in-memory index).
- iCloud: `CloudKitSyncManager`, `CloudKitLiveBackupManager`, `CloudKitSyncState`, `Reconciliation`; `CloudSessionPayload` (`CloudSessionPayload.swift`) — the upload shape, with Apple Health data, the motion sensor's readings, and the zone times, max heart rate and energy that rest on a Health-filled profile left out; `HealthDataShaping` (`HealthDataShaping.swift`) — the same readings left out, plus the saved routes made from an Apple Watch route, and the zone times, max heart rate and energy worked out again without a Health-filled profile, for a provider that may train on what it receives; `CloudAccountIdentity` + `CloudAccountGuard` (`CloudAccountIdentity.swift`) — the Apple ID sync was turned on for, checked before anything is read from or written to iCloud; `CloudAccountChangeHandler` — what `.CKAccountChanged` does to sync.
- Support: `EncryptionManager`, `DataCompression` (ZLIB), `RawRRBackup`, `WorkoutTrackBackup`, caches (`SleepDataCache`, `UIStateCache`, `RespiratoryBaselineCache`, `WristTemperatureBaselineCache`), `SessionStorageDiagnostic`.

### 5.5a `Export/` and `Import/` — reports, export files, data import

- `Export/`: the PDF reports — `PDFReportGenerator` (+extensions) with `OvernightReportRenderer`, `DeepDiveReportRenderer` and `ReportSectionRenderer`; `HolisticDailyReport`; `WorkoutPDFReport` / `WorkoutPDFRenderer`. The three reports (`ReportKind`) are made only from the Reports screen (`ReportsListView`, `ReportDetailView`): `ReportBuilder` renders a `ReportJob` through `ReportRenderer`, `ReportEmail` addresses it and builds the `mailto:` fallback, `ReportText` reads its text back from the PDF. Other screens open the Reports screen on a report with a `ReportRequest` (`ReportsSheet`). `ExportFile.swift` writes the CSV, GPX and TCX exports, the PDFs `PDFReportGenerator` writes, and the log and crash-report exports into one temporary `Exports` folder with complete file protection, and empties that folder at launch (`EmuquApp.init`, `removeLeftovers`); the workout PDF and the daily report get the same protection where they are written (`ExportFile.protect`). A Reports-screen PDF is written there too (`ExportFile.reportURL`), kept after its sheet closes and set to `completeUntilFirstUserAuthentication` (`protectReport`) so a send in progress survives a lock; the launch sweep removes it.
- `Import/`: `RRDataImporter` (+`+CSV`, `+EliteHRV`, `+FlowHRV`, `+JSON`) for RR files from other apps; `HealthWorkoutImporter` (+`+Queries`, `+Rebuild`) and `ImportedWorkoutBuilder` for workouts read from Apple Health.

### 5.6 `Models/` — domain types & settings (~32 files)

`HRVSession` (the central record), `SettingsManager`/`UserSettings` (persisted
settings singleton — drives launch gating), `HRVAnalysisResult` / `RRPoint` / `RRSeries`, `WorkoutMetadata` /
`WorkoutAnalysisSnapshot` / `WorkoutThreshold`, `Route` / `SavedRoute`,
`IntervalPlan`, `ScoreVerdict`, `MorningFeelingTag`, `DashboardSessionPolicy`,
`UnitsPreference`, `EmailContact`. (See §6.)

### 5.6b `Emuqu/Sources/Models/SleepSchedule.swift`

Kept separate from `UserSettings.swift` to hold that file under the
1,500-line budget. Owns every derived sleep time — overnight window, morning
cutoff, daytime-HR window, nap window — all as pure functions of a reference
date. Covered by `AcquisitionPureLogicTests`, which pins the direction of the
**daytime-HR window**: it must run forward from wake to bedtime for every
ordinary schedule (including the 22:00 default), or the `HKQuery` predicate
matches nothing and daytime resting HR never resolves.

### 5.7 `Protocols/` — DI seams (1 file)

`HealthKitServiceProtocol` — the only load-bearing one. Injected into six
production types (`SleepBoundaryResolver`, `HRVAnalysisPipeline`,
`ReanalysisService`, `SessionRecoveryService`, `MorningProcessingService`,
`SessionAcceptanceService`) and substituted by `MockHealthKitService` in tests.

There are no other protocols here. A protocol with a single conformer and no
production call site that uses it as a type is the "interfaces with one
implementation" the refactor spec's completion checklist forbids. To delete a
Swift file with explicit pbxproj build membership, use
`scripts/remove_swift_file.py`.

### 5.8 `Utilities/` (~23 files)

`Constants.swift` (+`+RecoveryScore`) — **all magic numbers**; `Extensions`,
`Statistics`, `Errors`, `DebugLog`, `CrashLogManager`,
`SystemDiagnosticsManager`, keyboard helpers (`GlobalKeyboardDismissal`,
`KeyboardPerfSignpost`), `PendingScoreChange`.

### 5.9 `Views/` (~205 files) + `ViewModels/` (2 files)

> **Known deviation, not the intended layering.** Two hundred-odd view files against 2 view
> models means most screens hold their logic inline. No view
> reaches a singleton directly: services come in through
> `@Environment(\.dependencies)` (see §9.4), which is the seam a test or a
> preview substitutes. The logic-in-views shape remains; treat it as the thing
> not to copy: when
> you touch a view for another reason, lift its computation into a testable
> free function rather than adding to the inline pile.

SwiftUI screens (thin logic). Roots: `MainTabView` (nav), `DashboardV2View`,
`RecordView`, `FitnessTabView`, `CoachHomeV2View`, `MoreMenuView`. Detail views
(`HRVDetailV2View`, `SleepDetailV2View`, `VitalsDetailV2View`,
`TrainingDetailView`, `TrendsV2View`, `RecoveryScoreDetailView`,
`FitnessPostSummaryView`), gating UI (`PaywallView`, `HealthDisclaimerView`,
`ScoreArchitectureChangeSheet`), `SettingsView` + ~15 `*SettingsPage.swift`,
the workout flow (`WorkoutPreflightView`,
`FitnessRecordingView`, …), `Theme.swift`, `HelpCenterV2View`, `HistoryView`,
`DiscoverTrailsView`, `GetMeBackView`, `ImportDataView`. Subdirs:
`Onboarding/`, `MorningResults/`, `Record/`, `Results/`,
`Utilities/` (e.g. `ShareSheet`, `PDFPreviewView`). The two view models (`HistoryViewModel`,
`MorningResultsViewModel`) live in `ViewModels/`; other screens use inline
`@State` objects or the collector sub-objects.

---

## 6. The core data model

The nouns. These are the types that get created during recording, persisted to
the archive, synced to iCloud when sync is on, and surfaced to the UI and the AI. The types
themselves hold the full field lists; this is the orientation.

| Type | File | What it is |
|---|---|---|
| **`HRVSession`** | `Emuqu/Sources/Models/HRVSession.swift` (`HRVSession`) | **The central record.** One recording (overnight or quick) or workout. Holds `analysisResult`, `sleepSnapshot`, `vitalsSnapshot`, `rrSeries`, tags, notes, `recoveryScore` (0–10 stored), `sessionType`, `linkedSessionIds`. |
| **`SessionArchiveEntry`** | `Emuqu/Sources/Models/SessionArchiveEntry.swift` (`SessionArchiveEntry`) | Lightweight **in-memory index** row — metadata only (no `rrSeries`) so trends/lists/AI can scan the whole archive cheaply. Carries score, means, tags, sleep-stage minutes, `sleepEnd`, `fileHash`, `filePath`. |
| **`HRVAnalysisResult`** | `Emuqu/Sources/Models/HRVAnalysisResult.swift` | The computed HRV payload (time/frequency/nonlinear metrics, window info, artifact %). The doc's "AnalysisResult". |
| **`ANSMetrics`** | `Emuqu/Sources/Models/ANSMetrics.swift` (`ANSMetrics`) | Autonomic metrics incl. the HRV-only `readinessScore` (1-10). |
| **`RRPoint` / RR models** | `Emuqu/Sources/Models/RRPoint.swift`, `RRSeries.swift` | Raw RR-interval primitives (`t_ms`, `rr`, wall-clock). |
| **`SleepData`** | `Emuqu/Sources/Models/SleepData.swift` (`SleepData`) | Sleep snapshot — stages, boundaries, efficiency, latency. |
| **`RecoveryVitals`** | `Emuqu/Sources/Models/RecoveryVitals.swift` | Vitals snapshot — resting HR, respiratory rate, wrist temp, SpO2. |
| **`UserSettings`** / **`SettingsManager`** | `Emuqu/Sources/Models/UserSettings+Model.swift` (stored properties) and its `UserSettings+*.swift` parts, `Emuqu/Sources/Models/SettingsManager.swift` | User profile + prefs (value type); `SettingsManager.shared` is the live `@Observable` store. Drives launch gating. |
| **`WorkoutMetadata` / `Sport`** | `Emuqu/Sources/Models/WorkoutMetadata.swift` (+`+TrainingLoad`, `+PauseClock`), `Emuqu/Sources/Models/Sport.swift` | Workout type + samples (HR, power, cadence, GPS, elevation). |
| **`WorkoutAnalysisSnapshot`** | `Emuqu/Sources/Models/WorkoutAnalysisSnapshot.swift` | Persisted workout analysis (built by `Emuqu/Sources/Analysis/WorkoutAnalysisSnapshotBuilder.swift`). |
| **`WorkoutThreshold`** | `Emuqu/Sources/Models/WorkoutThreshold.swift` | User-declared physiological constraint for the live coach (HR/power/pace/α1/cadence + debounce/cooldown). |
| **`IntervalPlan` / `IntervalStep`** | `Emuqu/Sources/Models/IntervalPlan.swift` | Structured interval workout. |
| **`Route` / `SavedRoute`** | `Emuqu/Sources/Models/Route.swift`, `SavedRoute.swift` | GPS route + user-named saved route (with climb queue). |
| **`ScoreVerdict`, `MorningFeelingTag`, `UnitsPreference`, `DashboardSessionPolicy`, `EmailContact`** | `Models/` | Recovery verdict enum; subjective feeling tag; unit prefs; cold-start dashboard seeding; report email recipients. |

**Persistence shape:** an `HRVSession` is JSON-encoded to one file per session in
the App Group container, with a SHA-256 hash for integrity, and, when iCloud
sync is on, mirrored as a compressed, encrypted `CKAsset` in the user's private
CloudKit database without its Apple Health data (`CloudSessionPayload`). The heavy
`rrSeries` (≈0.7–1.5 MB overnight) is skippable on decode via
`retrieveLightweight()` for list/trend loads.

---

## 7. End-to-end flows

The verbs. Each flow lists the sequence with file + symbol anchors.

### 7.1 App launch & navigation

1. `EmuquApp` (`Emuqu/EmuquApp.swift`, started by `@main enum EmuquMain`) holds the shared
   observable graph as `@State` objects and injects it via `.environment`: `collector`
   (`RRCollector.makeDefault()`) + its five sub-objects, `syncManager`,
   `settingsManager`, `storeKitManager`, `languageManager`, `voiceChat`,
   `watchBridge`, `emailBridge`. Every one but `collector` is taken from the
   composition root, `AppDependencies.current`; each is built through
   `launchStep`, which logs and signposts its construction.
2. **Before any scene**, `application(_:didFinishLaunchingWithOptions:)`
   (`EmuquAppDelegate`, `@UIApplicationDelegateAdaptor` on `EmuquApp`) runs
   `LaunchRegistration` over the live container: the Watch handlers
   (`WatchWorkoutControl`) then the WCSession activation, the StoreKit
   transaction listener, the Health observers, and the strap restoration
   (`StrapRestoration`). These are what the system can wake the app for, and a
   background launch may never show the root view; each step is cheap,
   idempotent and logged (`[App][bg-launch] <step> registered in N ms`).
3. **Singleton inits stay lightweight**; heavy hardware/network setup is deferred
   to `boot()` methods fired after first paint via `runDeferredBoot()`
   (`Emuqu/Sources/Services/AppLaunchTasks.swift`). Only the cheap registrations
   above run before it. There is no launch-hang timeout:
   `MainTabView` renders from the first frame.
4. `MainTabView` always renders; **launch gating** is a `LaunchModal` enum
   (`EmuquApp.swift`) presented over it via `.fullScreenCover(item:)`. Order
   in `loadDataAndContinue()` (`Emuqu/Sources/Services/AppLaunchTasks.swift`): disclaimer not accepted →
   `HealthDisclaimerView`; onboarding not done → `OnboardingView`; no
   entitlement and no active trial → `PaywallView`; in-trial → `TrialReminderView`;
   score-architecture change unacknowledged → `ScoreArchitectureChangeSheet`;
   else check for an interrupted session (which first waits for a night the
   strap restoration is continuing).
5. Each tab is its own `NavigationStack`; tapping a tab resets its path
   (`MainTabView.resetPath(from:to:)`).

### 7.2 Overnight recording → recovery score → dashboard

The spine of the product.

1. **Start** — `RRCollector.startOvernightStreaming(sessionType:useDeviceInternalBackup:)`
   (`Emuqu/Sources/Collection/OvernightStreamingCoordinator.swift`). Begins BLE streaming;
   on an **H10** it also arms device-internal recording as a backup (Verity Sense
   never uses internal recording). A streaming timer does time-based incremental
   raw-RR backup (~60 s) and force-backs-up on reconnect.
2. **Reconnect resilience** — the SDK reconnects a dropped strap itself;
   `StrapLinkCoordinator` (`Emuqu/Sources/Collection/StrapLinkCoordinator.swift`)
   re-asserts the connect and gives the session `PolarReconnectPolicy.windowSeconds`
   (20 min) before `reconnectExhausted`. See
   [`ARCHITECTURE.md` → Strap Link and Reconnection](ARCHITECTURE.md#strap-link-and-reconnection).
3. **Stop** — the Record tab's stop action calls `RRCollector.stopOvernightStreaming()`,
   which forwards to `OvernightStreamingCoordinator.stopOvernightStreaming()`
   (`OvernightStreamingCoordinator+NightStop.swift`): ends device-recording arming, stops
   the streaming infrastructure, backs up the streamed beats, then downloads the H10
   internal recording (reconnecting a dropped strap within a bounded window, polling
   HealthKit sleep in parallel), merges and scores the night; a too-short stream takes
   `fallbackToDeviceFetch`. The download is skipped when the night never armed the
   strap and the strap reports no recording (`nightFetchAllowed`). (`gatherOvernightData()` in `OvernightStreamingCoordinator+Gather.swift`
   is the pause and recovery gather, not the morning stop.)
4. **Pick the best source** — `DataSourceSelector.selectBestSource(...)`
   (`Emuqu/Sources/Collection/DataSourceSelector.swift`): internal → composite (if internal
   has more than 5% fewer beats, or the stream runs more than 60 s before or after the
   span the strap recorded) → streaming → raw backup. The composite takes the
   streamed beats that fall in the internal series' gaps (2 s past the expected
   interval) or before and after the span the strap recorded.
5. **Analyze** — `HRVAnalysisPipeline` (`Emuqu/Sources/Analysis/HRVAnalysisPipeline.swift`).
   `analyzeWithAutoWindow` runs `WindowSelector.findBestWindow` over the
   30–70 % band of *actual sleep*, then `analyzeWithWindow`: artifact flags →
   time domain → nonlinear/DFA → frequency domain → ANS metrics.
6. **Score** — `RRCollector.computeRecoveryScore(...)`
   (`MorningSessionPipeline+Analysis.swift`) → `RecoveryScoreCalculator.calculateWithBreakdown`
   computes the composite **0–100** (HRV 60 / Sleep 25 / Vitals 15, with tier
   fallback and comeback-mode reweighting), then stores it **0–10** via
   `RecoveryScoreCalculator.toTenScale`. All thresholds live in `RecoveryScoreConstants.swift`.
7. **Archive + notify** — the session is pre-archived for crash safety
   (`archive.archive(finalSession)`), `archiveSignal.notifyChanged()` bumps
   `archiveVersion`, and CloudKit upload fires. Vitals Apple writes after the
   night was accepted are filled into its stored snapshot, never rescored, by
   `VitalsBackfillCoordinator` (`Emuqu/Sources/Collection/VitalsBackfillCoordinator.swift`):
   on each Health vitals delivery and each foreground for the last week's
   nights, and once after acceptance ([ADR 009](adr/009-accepted-sessions-are-frozen.md)).
8. **Display** — `MainTabView.startDashboardLoad()` re-fetches via
   `recentSessionsAsync(limit: dashboardSessionLoadLimit)` (35) and
   `DashboardV2View` renders the score ring, cards,
   and insights.

> **Pause/Resume (split sleep)** and **same-night separate sessions** merge
> segments before window selection so the score reflects the whole night — see
> [`ARCHITECTURE.md` → Pause & Resume](ARCHITECTURE.md).
>
> A strap recording rescued under an id of its own (the H10's copy of a night
> the app crashed in, downloaded when Resume arms the strap again) joins the
> finished night it began during once that night's review ends, and at
> launch (`SessionRecoveryCoordinator.mergeStrandedFullerBackups`,
> `SessionRecoveryService.mergeRescuedRecording`); see
> [ADR 009](adr/009-accepted-sessions-are-frozen.md).

### 7.3 Workout recording → summary

1. **Start** — the preflight screen builds what a start of the picked sport
   would otherwise build on the tap (`WorkoutRecorder.prepareStart`: the GPS
   stack for a GPS sport, the Zwift peripheral manager when broadcasting).
   `WorkoutRecorder` (`Emuqu/Sources/Collection/WorkoutRecorder.swift`, MainActor
   orchestrator) auto-reconnects the last strap + Stryd/FTMS/PM5 in parallel,
   starts GPS (`WorkoutLocationManager`) and the barometric altitude buffer for a
   GPS sport inline (an indoor workout never builds that stack:
   `startedLocation`), opens the Watch app (`WatchWorkoutLaunch`), and drives a
   per-tick ticker. The one start-latency number is tap → recording screen
   (`WorkoutStartLatencyTracker`).
2. **Live** — `LiveDFAAnalyzer` computes rolling α1 every 20 s (Kubios-style
   artifact filter first); `LiveWorkoutBroker` publishes a thread-safe snapshot
   to the AI/voice coach; `WorkoutTriggerEngine` + `WorkoutVoiceCoach` speak
   observations over long cooldowns; declared `WorkoutThreshold`s duck audio only
   on breach. An alert also plays a haptic on the phone and, over
   `WatchConnectivityBridge.sendCoachAlertHaptic`, on the Watch
   (`WorkoutVoiceCoach.dispatch(event:)`); each spoken line claims the cue audio
   session through `CoachCueSpeech`.
3. **Stop** — `stop()` ends an open pause at the stop time and starts the
   120 s HRR capture (`HRRCaptureService`) at once; `stopStreaming()` is
   deferred until after it. The strap's own recording is downloaded before
   the save only when the stream missed beats it holds
   (`WorkoutRecorder.strapRecordingAtStop`); otherwise the workout is saved
   from the stream and the recording is stopped after the summary shows
   (`StrapRecordingCoordinator.stopRecordingAfterSave`, which holds the strap
   so a new arming waits). `finalizeSession()` runs `WorkoutAnalyzer`
   (Banister TRIMP, hrTSS, power-TSS, splits, decoupling), the barometric
   elevation post-processor, and archives the workout (also auto-archiving its
   GPS track as a breadcrumb trail). Once archived, the workout is written to Apple
   Health when the app may write workouts (`HealthKitWorkoutExport.export`), replacing any earlier export of the same
   session, with active energy net of resting metabolism.
4. **Summary/PDF** — `FitnessPostSummaryView*` renders the
   α1 "epic report"; `WorkoutPDFReport.generate` (`Emuqu/Sources/Export/WorkoutPDFReport.swift`)
   produces the 6–7 page clinical PDF. Training-load math and citations:
   [`TRAINING_LOAD.md`](TRAINING_LOAD.md), [`ARCHITECTURE.md` → Fitness Tab](ARCHITECTURE.md#fitness-tab--workout-subsystem).

### 7.4 An AI turn (Flo)

Full version: [`FLO_ARCHITECTURE.md` §3](FLO_ARCHITECTURE.md).

1. **Input** — chip/type/dictate → `AssistantViewModel.send(text:fromVoice:)`.
   On first send of a session, Apple Foundation model is prewarmed. A
   health-symptom question is answered locally by `MedicalQueryGuard` and never
   sent; otherwise the selected provider must be able to take the turn
   (`ProviderRegistry.canSend`: available and switched on in Settings → Flo).
2. **Deterministic shortcut** — for a voice turn while no reply is streaming,
   `DeterministicIntent.tryMatch` catches the 14 highest-frequency factual
   queries with a fact-catalog read + template, **zero tokens**, before the
   consent check and any LLM call. During a workout 7 live patterns
   (`DeterministicIntent+Live.swift`) are tried first, answered from the live
   snapshot.
3. **Route** — `dispatch()` calls `resolveProviderForThisTurn()`
   (`AssistantTurnRouter+ProviderResolution.swift`, pure core in `TurnRouter`). The
   `RoutingMode` acts only while Apple Intelligence is the selected model; with
   any other model selected, every turn goes to that model. With Apple selected:
   Manual keeps every turn on Apple; a voice turn goes to the first consented
   cloud provider in registry order (Apple if none); otherwise Quick → Apple,
   Auto → `CapabilityClassifier` (4 axes read from phrase patterns) →
   `SmartProviderRouter` tier (session-sticky), Deep → the same consented
   mid-tier cloud as Auto. `TierProviderMapper` maps the mid tier to consented
   Grok, then DeepSeek, else Apple. If the tier lands on Apple and the message
   asks for a web search, the one tool Apple can't run, the turn goes to the
   first consented cloud. A
   50-turn/day cap on cloud Deep turns downgrades to Auto.
4. **Tool-use loop** — `runToolUseLoop` (`AssistantToolRunner.swift`):
   the provider streams; `.textDelta` appends, `.toolUse` accumulates; each tool
   call is resolved **locally** by `CompactToolRouter.resolveTool` over the Fact
   Catalog (no network); results go back as a continuation. Hard cap
   **`maxToolCallsPerTurn = 8`** (`AssistantToolRunner.swift`), then one closing pass.
   Once a tool that changes data has run, a failed round is shown rather than
   handed to another model (`PickedModelFailure`). Tools that delete, or that
   write a value the user did not state in their latest message (a memory fact,
   a contact, an address, a route name), change nothing until the user's next
   message confirms (`DestructiveActionContext`, `AssistantActionConfirmations`).
   Replies pass `CoachVoiceGuard.scrub`, which leaves the app's own safety
   replies byte-identical. A streamed sentence that states a number, and
   everything after it, is held off the chat, the saved conversation and
   voice until the turn's grounding check (`ReplyNumberGrounding`) passes
   (`StreamTextBuffer.heldText`).
5. **Apple path** — Apple's `LanguageModelSession(tools:)` is wired through
   `AppleFoundationToolAdapter` → `AppleToolDispatcher`; transcript is
   verbatim-compacted at 70 % of the model's window (`AppleContextCompactor`: the size the model reports, 4 K on iOS 26); a
   `SessionCache` reuses the warm session only when the exchange before the new
   question is the one it answered (`AppleExchange`), rotating after 20 turns or when
   its running token estimate says the next turn would not fit; replies are
   capped at 512 tokens.
6. **Side-effects** — on completion, optional auto-fact-extraction offers new
   facts as `UserFactsStore.suggestions`, which are stored only when the user
   taps Keep in Settings → Flo (only with consent and a provider that can take
   a turn);
   older turns are summarised one batch per send into the conversation summary,
   kept sealed beside the history (`ConversationStore.saveSummary`); cache-hit
   telemetry is recorded.

### 7.5 Storage & iCloud sync

1. **Write** — `SessionArchive.archive(_:)` (`Emuqu/Sources/Storage/SessionArchive+Write.swift`) encodes the
   session to JSON in the App Group container, stores its SHA-256, updates the
   locked in-memory index, and persists the index.
2. **Sync up** — only when iCloud sync is on (off by default).
   `CloudKitSyncManager.uploadSession()`
   (`Emuqu/Sources/Storage/CloudKitSyncManager+DirectUpload.swift`) strips everything read
   from Apple Health (`CloudSessionPayload.uploadable`: sleep and vitals
   snapshots, sleep window, VO2max, Watch/HealthKit HRR samples, workout heart
   rate filled from Health), then ZLIB-compresses and encrypts the JSON into a
   `CKAsset` and writes it to the **private** database. Each device reads
   Health itself; a pull keeps this device's own copies of the stripped fields.
   Sample nights are never uploaded (`CloudUploadExclusion.sampleData`).
3. **Sync down** — `performFullSync()` on launch/foreground; deletes
   propagate via a soft-delete flag (`isDeleted`), and `deletedSessionIds`
   prevents re-creation of locally deleted sessions.
4. **Which iCloud account** — sync belongs to the Apple ID it was turned on for
   (`CloudAccountIdentity`, recorded in this device's `UserDefaults`). Nothing
   is read from or written to iCloud, and no cloud key is created, until this
   launch has confirmed the signed-in account is that one; an install from
   before the account was recorded adopts the signed-in account on its first
   check (`CloudAccountIdentity.verdict`). If the account changed during that
   launch while earlier sync bookkeeping remains, the check first looks up a
   few of the sessions this device uploaded in the signed-in account: one found
   adopts it, none found makes it a different account, and an iCloud error
   decides nothing. A different account, or a zone found deleted (Delete All My Data on
   another device, or the iCloud settings), turns sync off with a notice under
   the switch (`CloudAccountGuard.stopSync`): the sync bookkeeping is reset,
   local data is kept, and no zone is recreated until the user turns sync on
   again.
5. **Delete All My Data** — `PurgeGate` closes for the purge: archive writes
   are refused, uploads and full syncs are skipped, and the purge waits for
   writes already under way. iCloud sync is turned off before the remote
   delete, which deletes zones only in the account this device last synced
   with (`CloudAccountIdentity.mayDeleteRemoteData`). That account survives
   the local wipe, so a rerun after a failed remote delete is held to it.
6. **Deferred migrations** — `runDeferredMigrations()`
   (`Emuqu/Sources/Storage/ArchiveMigrations*.swift`) runs the idempotent one-time
   migrations on a background thread at launch.

---

## 8. Subsystem reference

A compact index of each subsystem, its owner files, and the authoritative deep
doc. Use this to decide *where to read next*.

### 8.1 Recording & analysis

- **Owns:** sensor capture, the recording state machine, HRV signal processing,
  window selection, recovery scoring, sleep staging, baselines/trends.
- **Code:** `Collection/` (RRCollector, PolarManager, HealthKitManager),
  `Analysis/` (HRVAnalysisPipeline, RecoveryScoreCalculator, WindowSelection,
  DFA/time/frequency, SleepScienceAnalyzer, BaselineTracker).
- **Deep doc:** [`ARCHITECTURE.md`](ARCHITECTURE.md) (Recording, Analysis, Window
  Selection, Recovery Score, Sleep, Baseline sections).
- **Key contracts:** window selection operates on 30–70 % of *actual sleep*, not
  recording duration; scores freeze at morning measurement; all magic numbers in
  `RecoveryScoreConstants.swift`.

### 8.2 Workout & training load

- **Owns:** live workout recording, GPS/barometric elevation, live α1, power/pace
  math, training load (ATL/CTL/TSB), route awareness, the voice coach.
- **Code:** `Collection/WorkoutRecorder*`, `Analysis/WorkoutAnalyzer`,
  `LiveDFAAnalyzer`, `BarometricAltitudeProcessor`, `TrainingLoadRegistry`;
  `Services/` road/nav/weather stack; `Assistant/WorkoutVoiceCoach` +
  `WorkoutTriggerEngine`.
- **Deep doc:** [`TRAINING_LOAD.md`](TRAINING_LOAD.md) (load derivation);
  [`ARCHITECTURE.md` → Fitness Tab](ARCHITECTURE.md#fitness-tab--workout-subsystem).
- **Key contracts:** Banister TRIMP is sex-dependent (never defaults female users
  to male coefficients); power-TSS only when both a power source and FTP exist
  (no fabricated denominators); elevation is barometric, never GPS-smoothed.

### 8.3 Sleep

- **Owns:** sleep-boundary resolution, HRV-based stage classification,
  sleep science scoring.
- **Code:** `Analysis/SleepScienceAnalyzer`, `SleepResolver`; `Models/SleepData`,
  `Collection/SleepMergingPipeline`; `Collection/SleepHealthQueries+HeartRateEstimate` (`estimateSleepFromHealthKitHR`) and `Collection/HRSleepEstimator` (`estimateSleepFromHR`).
- **Deep doc:** [`ARCHITECTURE.md` → Sleep Pipeline](ARCHITECTURE.md#sleep-pipeline).

### 8.4 The AI assistant (Flo)

- **Owns:** chat + continuous voice, provider routing, tool-use over the Fact
  Catalog, on-device Apple Intelligence, safety/medical guards, memory.
- **Code:** `Assistant/` (all subdirs). Provider-agnostic; the only app-specific
  seam is the fact namespaces in `Facts/*Facts.swift`.
- **Naming:** the **chat tab is "Flo"** (`Tab.coach`); the **mid-workout voice is
  "Coach"** (`WorkoutVoiceCoach`); the **auto-email is "Flo Report"** — three
  subsystems, one model picker, distinct bubble badges (`AssistantSubsystem`,
  `Emuqu/Sources/Assistant/Providers/AIProvider.swift`).
- **Deep docs:** [`FLO_ARCHITECTURE.md`](FLO_ARCHITECTURE.md) (module spec),
  [`VOICE_AND_TOOL_USE.md`](VOICE_AND_TOOL_USE.md) (fact catalog + voice),
  [`ARCHITECTURE.md` → AI Assistant](ARCHITECTURE.md#ai-assistant).
- **Key contracts:** system prompt is byte-stable for prompt caching (volatile
  live-state moved to the last-user-tail); tool schemas serialized sorted-keys;
  cap of 8 tool calls/turn; API keys in Keychain, never iCloud-synced; a turn
  goes only to a provider that is available and switched on
  (`ProviderRegistry.canSend`); the reply scrub never rewrites the app's own
  safety replies (`CoachVoiceGuard.scrub`).

### 8.5 Storage, sync & export

- **Owns:** the JSON archive, encryption, integrity, CloudKit sync, PDF/CSV/GPX/
  TCX export, external-format import.
- **Code:** `Storage/` (Archive, CloudKitSyncManager, CloudAccountIdentity,
  EncryptionManager, DataCompression, RawRRBackup), `Services/PurgeGate`,
  `Export/` (incl. `ExportFile`), `Import/`, `Analysis/{CSV,GPX,TCX}Exporter`.
- **Deep doc:** [`ARCHITECTURE.md` → Storage & Sync](ARCHITECTURE.md#storage--sync).
- **Key contracts:** per-screen archive subscriptions (load limits are per-screen,
  §3); the [accepted-session contract](adr/009-accepted-sessions-are-frozen.md)
  governs when archived sessions may be rewritten (user overwrite vs. additive
  merge only); sync acts only for the recorded iCloud account and turns itself
  off rather than recreate a deleted zone (§7.5); no archive write lands while
  Delete All My Data runs (`PurgeGate`); the exports `ExportFile` writes go,
  with complete file protection, to the temporary `Exports` folder (§5.5a).

### 8.6 The Apple Watch app

- **Owns:** live-workout mirror + wrist controls; optional direct strap.
- **Code:** `EmuquWatch Watch App/` — `WatchApp.swift` (entry),
  `WatchLiveView.swift` (UI), `WatchWorkoutManager.swift`
  (`HKWorkoutSession`), `WatchSessionManager.swift` (`WCSession` bridge),
  `WatchStrapConnector.swift` (its own CoreBluetooth central). Phone side:
  `Emuqu/Sources/Services/WatchConnectivityBridge.swift`.
- **Design:** the **iPhone owns the Polar strap and canonical record**; the Watch
  mirrors live HR/stats over `WatchConnectivity` and offers start/stop/pause.
  A relaunched Watch app takes back its running workout session
  (`WatchAppDelegate.handleActiveWorkoutRecovery` →
  `WatchWorkoutManager.recoverActiveSession`): the recovery begins first, then
  the delegate wires the workout manager to the session manager itself, and a
  start, stop or not-recording report from the iPhone while the hand-back is
  pending is applied once it finishes. Coach alerts arrive as a `coachAlert` message and play a
  haptic only while fresh (`WatchSessionManager`,
  `WatchMessageDecoding.playsCoachAlert`); the Watch's End/Pause/Resume sends
  are in `WatchSessionManager+Controls.swift`. On the phone
  (`WatchConnectivityBridge+Transport.swift`), a queued coach alert is replaced
  by a newer one rather than queued behind it (`transferLatestUserInfo`), and
  `WatchSendTimeoutBreaker` skips live `sendMessage` for 30 s after three
  timeouts, leaving the application-context copy to carry the snapshot.
- **Deep doc:** [`ARCHITECTURE.md` → Apple Watch app](ARCHITECTURE.md#apple-watch-app).

### 8.7 Navigation & location (workout-time)

- **Owns:** road context, breadcrumbs, turn-by-turn, ambient location cache,
  audio-session arbitration.
- **Code:** `Services/` — `WorkoutLocationManager`, `BreadcrumbRecorder`/`Store`,
  `AmbientLocationService`, `RoadGeocodingService`, `ActiveRouteSession`,
  `AudioSessionCoordinator`.
- **Deep doc:** [`ARCHITECTURE.md` → Navigation & Location Subsystems](ARCHITECTURE.md#navigation--location-subsystems).

---

## 9. Cross-cutting concerns

### 9.1 Concurrency & the `RRCollector` sub-object model

Swift Concurrency throughout: `@MainActor` on UI-touching types, `async/await`,
actors for off-main work, cooperative `Task` cancellation.

`RRCollector` is decomposed from a "god object" into five `@MainActor`
sub-objects — `ArchiveSignal`, `DeviceStatus`, `SessionState`,
`StreamingLifecycle`, `MorningCoordination`. All live state lives on these; the
parent `RRCollector` is a dependency-wiring shell that publishes nothing.
**How to observe it:** inject and observe the relevant sub-object directly
(`@Environment(DeviceStatus.self)`), or read it through the collector
(`collector.streamingLifecycle.isOvernightStreaming`); either establishes
observation on the sub-object that owns the value.

**Observation framework, everywhere.** Every observable
type is `@Observable`; the `legacy_observable_object_budget` ratchet (§10) sits
at zero and new `ObservableObject` conformers fail CI. Code that reacts to a
property change (the collector's device-status proxies, the HealthKit
version counters, the voice controller's streaming observers, the workout
recorder's strap and heart-rate subscriptions, the history filter debounce —
are `ObservationLoop.observe` calls (`Emuqu/Sources/Utilities/ObservationLoop.swift`): a
self-re-arming `withObservationTracking` loop that delivers on the main actor
after the mutation and stops when its owner is released or its handle is
cancelled. `initial: true` reproduces a `@Published` publisher's replay, one
hop later. Plumbing stored on observable classes — timers, tasks, notification
tokens, BLE characteristics, audio engines — is `@ObservationIgnored`. See
[`ARCHITECTURE.md` → RRCollector decomposition](ARCHITECTURE.md#rrcollector-decomposition-sub-objects--swiftui-observation).

### 9.2 Localization

- **Static strings:** `Emuqu/Localizable.xcstrings` (Xcode String Catalog),
  English source, **17 locales** (`ar, da, de, en, es, fi, fr, is, it, ja, ko,
  nb, nl, pt-BR, ru, sv, zh-Hans`). Every UI string goes through
  `String(localized:bundle:)` / `Text(_, bundle:)`.
- **Live switching:** `Emuqu/Sources/Services/LanguageManager.swift` — swaps `locale` + `.lproj`
  bundle at runtime, resets formatters, posts `languageDidChangeNotification`,
  bumps an observable `revision`. Exposes `nonisolated` accessors so the ~3.6 k
  call sites in non-MainActor contexts compile without hops.
- **Runtime-assembled narrative:** analysis summaries, score explanations and
  readiness copy are built from catalogue sentences (one per case) through
  `Emuqu/Sources/Services/NarrativeLanguage.swift`; nothing is machine-translated
  at runtime.
- **How to add a string / translation:** [`LOCALIZATION.md`](LOCALIZATION.md).

### 9.3 Theming & accessibility

`Emuqu/Sources/Views/Theme.swift` — a single `enum AppTheme` namespace of static color/gradient/
typography accessors resolving against the user's accent theme + light/dim/dark
mode. Status colors use a **Wong-2011 deuteranopia-safe palette**. VoiceOver
labels are pervasive; there is a `LocalizationSmokeUITests` and
`AccessibilityUITests` gate.

### 9.4 Dependency injection & testing seams

No DI framework. **Production composition root:** `AppDependencies`, with
`RRCollector.makeDefault()` wiring the collector's own graph on top of it.
**Test seam:** one live protocol in `Protocols/` — `HealthKitServiceProtocol`,
mocked by `MockHealthKitService`. There are no other protocol seams (see
§5.7): a protocol with a single conformer and no production call site that uses
it as a type is the "interfaces with one implementation" the refactor spec
forbids.
Elsewhere: concrete types reached through **`AppDependencies`**
(`Emuqu/Sources/Utilities/AppDependencies.swift` and its service-group files, `UtilityServices.swift`, `AnalysisServices.swift`, `AssistantServices.swift`, `CollectionServices.swift`, `LocationServices.swift`, `ProviderServices.swift`, `AppServices.swift`, `StorageServices.swift`), the composition root. It is the one place that names the singletons (`Type.shared` is
read there and nowhere else — `scripts/check_no_shared_outside_root.sh`), grouped
by layer (`app`, `analysis`, `assistant`, `collection`, `location`,
`providers`, `services`, `storage`). Every accessor resolves lazily, so no
service is built until asked for and no initialiser can recurse into the
container. Views read `@Environment(\.dependencies)`; static helpers read
`AppDependencies.current`; the launch work, `DataPurgeService`, reanalysis,
the assistant's fact namespaces, the chat view model, the context builder, the AI providers, the voice conversation, the workout recorder and the recording collector's parts are handed exactly
the services they use (`launchServices`, `purgeStores`,
`makeSessionReanalysis`, `FactServices`, `WorkoutServices`, `ChatServices`, `ContextServices`, `VoiceServices`, `AIProviderServices`, `CollectorServices`) and read no
container. `current` has no setter: a test makes a fresh container, sets the
substitute on its `overrides`, puts it in force with
`AppDependencies.install(_:)`, and ends the returned scope in teardown
(`scripts/check_explicit_dependencies.sh` keeps `install` out of app code).

### 9.5 Feature flags & kill switches

`SleepAndDisplayConstants.swift` (`FeatureFlags`) holds **intentional kill
switches** — per-provider AI switches (disable OpenAI/Anthropic/Gemini/Grok/
DeepSeek without deleting the key, e.g. on a leak or outage) and per-feature
switches (e.g. the Beat Consistency card). These are **not** dead code. They
live in the device's app-group defaults and there is no remote config: the
provider switches are toggles in Settings → Flo, and the others change for
everyone only by shipping a build with a different default. Distinguish them from
genuinely dead code, which is deleted rather than switched off.

### 9.5a Paywall, trial, and beta grandfathering

Switched on: `StoreKitManager.paywallEnabled = true`. Every new install is
offered the **monthly subscription** (`com.chrissharp.flowrecovery.monthly`,
first month free through its introductory offer) beside the **lifetime
unlock** (`com.chrissharp.flowrecovery.lifetime`, a one-time purchase). Both
must exist in App Store Connect and be attached to the version before it is
submitted, and an auto-renewable subscription also needs a link to the Terms
of Use (EULA) in the App Store description or as a custom EULA. The earlier
**30-day free trial** (`com.chrissharp.flowrecovery.trial30day`, a $0
non-consumable) is no longer sold; trials already started run to their end.

These routes sit in front of the gate — lifetime unlock, monthly
subscription, grandfathered beta tester (on an install verified as
production), developer install, an earlier trial still running (`hasAccess`
in `AppLaunchTasks.swift`). A TestFlight build has no
bypass of its own: it meets the customer's paywall. See
[`ARCHITECTURE.md` → In-App Purchase](ARCHITECTURE.md#in-app-purchase) for
the table and the `EntitlementAnchor` tier design.

Two things to know before you touch this:

- **The anchor grants only on a production install.** The durable "was ever
  a beta tester" fact lives in `EntitlementAnchor`, and
  `isGrandfatheredBetaTester` honours it only once Apple has verified the
  install's `AppTransaction` as production; a sandbox install (TestFlight,
  App Review) meets the customer's paywall whatever the anchor holds. Do not
  grant from a cached build-type flag: it can survive a TestFlight → App
  Store upgrade, and would then grant permanent free access with no proof
  behind it.
- **The anchor's grant is written by the one-time history check, and by one
  deliberate migration.** (The anchor also keeps the App Store trial start,
  which runs the trial clock and grants nothing more.) A sandbox receipt anchors nothing.
  `migrateLegacyTestFlightFlag` promotes the legacy
  `storekit.lastKnownTestFlight` UserDefaults flag into a permanent grant.
  That flag was itself only ever written from a genuine sandbox-receipt
  check, so the evidence is real, one generation removed — and this migration
  is precisely what grandfathers the EXISTING tester cohort, who would
  otherwise meet a paywall on the first launch of the paid build. Note the
  tension with the rule above: the same flag that must not grant entitlement
  when read as a live build type is, read deliberately and once, the
  migration.
- **`isDeveloperInstall` must never write the anchor.** A developer install
  is not a beta tester; stamping a permanent entitlement from it would follow
  that Apple ID onto the App Store build forever. And it grants only on
  positive evidence (DEBUG, or an `AppTransaction` verified as Xcode): a missing receipt file is not one, because an App Store install
  can lack it too.

**Paywall UI coverage.** XCUITest runs a DEBUG build, DEBUG satisfies
`isDeveloperInstall`, and that grants the entitlement before the launch gate
is consulted. The `testPaywall*` tests in `EmuquUITests/EmuquUITests.swift`
launch with `-UITests-ForcePaywall` (`UITestLaunchArguments.forcesPaywall`),
which removes every bypass but the Skip (Debug) grant, so the paywall
presents. The trial clock and anchor are covered by `EntitlementAnchorTests`, and the paywall's offer, subscription cache, renewal hold and free-month rules by `PaywallGatePolicyTests`. The entitlement sweep itself runs against StoreKit and is not unit-tested: `StoreKitTest` does not build here (see `ChartScreenSnapshotTests.testPaywallRenders`), and the test action carries no StoreKit configuration, so the paywall in tests renders its "Purchases aren't available" state.

### 9.6 Background execution

Overnight recordings and indoor workouts stay alive on `bluetooth-central`
wakeups from incoming BLE data — no silent audio, no background location.
Background location serves *only* workout GPS, a user-visible feature, per App
Store rule 2.5.4; spoken cues activate a mixable audio session only while they
speak (`BackgroundAudioManager`, claimed per line by `CoachCueSpeech`), a voice
chat the user starts holds it until the chat ends, the breathing guide holds it
while it runs, and the app neither activates audio nor speaks at launch. Apple
Health wakes the app in the background only for new sleep samples (background
delivery is on for sleep and off for the vitals types); `HealthSampleWatch`
reads what was added since an anchor kept across launches, so samples that
arrived while the app was not running are read on the next launch, and tells
HealthKit the delivery is done only once it has been applied. The observers,
the Watch handlers, the StoreKit listener and the strap restoration are
registered before any scene (§7.1). iOS can relaunch the app for the strap; a
night it ended then continues on its own (`StrapRestoration`). The Watch
app takes back a workout session still running after it was relaunched
(`WatchAppDelegate`). See
[`ARCHITECTURE.md` → Background Execution](ARCHITECTURE.md#background-execution).

### 9.7 Privacy & security

All health data is processed **on-device**; iCloud sync (off until the user
turns it on) uses the user's **private** CloudKit database, encrypted on device
before upload, and uploads nothing read from Apple Health. It acts only for the
iCloud account it was turned on for (§7.5), so a device signed into another
Apple ID uploads nothing to it. Nothing
goes to the developer. AI: Apple Intelligence is fully on-device. A cloud
provider (Anthropic, OpenAI, Google, xAI, DeepSeek — the user's own key, after a
consent sheet) receives:

- the chat, with the summary of its older turns, and the tool results the
  model asks for;
- in the system prompt: the current time and time zone, units and region, the
  features switched off, the user-facts block (auto-remember suggestions are
  not in it until the user keeps them), the training-load block (ATL, CTL,
  TSB, ACWR and today's recovery score; the score alone while training load
  is paused), during a workout its sport, start time and strap state
  (`activeWorkoutMarker`), and the corrections `MetricsVerifier` made to
  earlier replies;
- a live-state block attached automatically on every cloud tool round
  (`AssistantContext.renderLiveStateForCloud`): the latest session's recovery
  score and tier, RMSSD, SDNN, mean HR, overnight HR nadir and mean, sleep
  duration and efficiency, and score note; Emuqu's analysis of it (title, up
  to three probable causes, findings, steps and trend); a note when recent
  recordings could not be read; the previous session's recovery, RMSSD and
  mean HR; and, during a live workout, the user's location (street, cross
  street, locality, subdivision, area, country, heading, speed, altitude, GPS
  accuracy and the fix's age);
- for a provider without tool support, a compact render of the whole context
  instead;
- without the user asking, the coach's AI-worded lines
  (`VoiceConversationController.startAIInterjectionStream`, after
  `InterjectionGate`) to the selected provider: interval calls during a
  workout carry `WorkoutAIContext.asFactSheet()` (heart rate and zone, α1,
  pace, distance, cadence, power, GPS coordinates and address, weather, today's
  readiness and training load), and the heart-rate recovery line after a
  workout carries its HRR numbers.

DeepSeek and Gemini (`ProviderDataUse.mayTrainModels`: DeepSeek's policy
trains on input, and the app cannot tell a paid Gemini key from a free one)
get none of that read from Apple Health or the iPhone's motion sensor: every
input is shaped for the provider's `HealthDataSharing` where it is read
(`FactArchive`, `FactServices`, `LiveWorkoutFeed`,
`AssistantContextSource.currentContext(sharing:)`), so their live state,
tool results, summary, corrections and coach lines carry no sleep, vitals,
Apple Watch heart rate, HealthKit VO2max, Apple Health workouts, steps,
cadence or profile value filled from Apple Health, no distance or pace
the iPhone pedometer measured, saved (`WorkoutDistanceSource`,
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
readiness), the line `CloudSessionPayload` draws for iCloud.

Every other network destination is listed in §2.

Assistant tools that delete data, or that would save a value the user did not
state themselves, wait for the user's own confirmation (§7.4), and facts
auto-remember finds are kept only when the user taps Keep. Free text a tool
stores is cleaned of control characters and line breaks first
(`FactTextArgument`). The heart-rate
and power broadcaster advertises only once the disclosure has been accepted on
that device (`BroadcasterDisclosure`, kept out of the iCloud settings backup).

**On the device.** Log lines are scrubbed by `DebugLogger.scrubPHI`, which
redacts every named value whose key is not on a short allow-list of counts and
identifiers, so a new key is covered without anyone naming it. The scrubber
cannot recognise free text or place names, so those are kept out of log calls:
`make log-redaction-guard` fails on a query, transcript or prompt (lowercased
or trimmed too), a street, city or saved-route name, a coordinate or
location, or the name of the user's device, Apple Health source, Bluetooth
sensor or contact, under the names it lists, interpolated into one directly or through
a local, or joined on with `+`, and the call logs a length, a count or whether
a name was found instead. The CSV, GPX,
TCX, report-PDF, log and crash exports are written through `ExportFile` (§5.5a)
with complete file protection. The conversation summary is sealed beside the
history, as the conversation is.

> **Keychain exception.** The blanket "never iCloud-synced" below
> holds for API keys but not for the whole keychain:
> `EntitlementAnchor` stores one deliberately **synchronizable** item
> (`kSecAttrSynchronizable: true`, `kSecAttrAccessibleAfterFirstUnlock`) so a
> beta tester's grandfathered status follows their Apple ID to a new device.
> It contains no health data and no secrets — a bool and two dates.

**API keys live in the iOS Keychain**
(`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), never in UserDefaults/JSON,
never iCloud-synced. Dictation (`SpeechInputManager`) is on-device only. Voice
chat recognition is on-device when the device supports it; otherwise it uses
Apple's server recognizer (`VoiceAudioPipeline+Engine.swift`). Supply-chain: GitHub Actions pinned to
SHAs; Dependabot is configured monthly with `open-pull-requests-limit: 0`,
so it opens no PRs and upgrades are made by hand. Full posture: [`.github/SECURITY.md`](../.github/SECURITY.md).
A copy-perimeter linter (`Tools/copy_linter/`) fails on user-facing copy that
matches one of its prohibited medical-claim patterns.

---

## 10. Build, test, CI & tooling

### Local quality loop

```bash
make format        # SwiftFormat (4-space, strip headers)
make lint          # SwiftLint
make test          # xcodebuild test (sim auto-selected)
make test-coverage # enforces the coverage floors in .ci/min_coverage*.txt
make debt-budget   # enforce the tech-debt budgets in .ci/*.txt
make ci            # the full lint + budgets + coverage suite (what CI runs)
make setup-hooks   # install .githooks/pre-commit (SwiftFormat + SwiftLint)

make ci-local      # every gate the WORKFLOW runs, ~2 min, no simulator
make ci-local-unit # the above plus the Release build, unit suite and Thread Sanitizer
```

**Run `make ci-local` before every push.** `scripts/simulate_ci.sh` parses
`.github/workflows/ci.yml` and executes its `run:` blocks in order, so it keeps
no list of its own and cannot drift from the workflow — a step added to CI is
picked up automatically, and a step it cannot run locally is a hard error rather
than a silent skip. Run it *after committing*: the budget-ratchet gate compares
`HEAD` to `HEAD~1`, so an uncommitted budget change is invisible to it exactly
as it would be on the runner.

```bash
# The two that check the checks — run these after touching a gate or a test.
./scripts/verify_gates_fail.sh   # plants a violation per gate, requires each to go red
./scripts/verify_tests_fail.sh   # mutates production behaviour, requires tests to catch it
./scripts/evidence_report.sh     # the live enforced state; never restate its numbers in a doc

# Individually, if you want to know which gate is unhappy:
make budget-monotonicity      # .ci/*.txt may only ratchet DOWN
make localization-bundle-guard # every localized lookup names appBundle
make localization-resolution-guard # every localized literal resolves to a key
make uitest-reset-guard       # every UI suite launches -UITests-FreshInstall
make skip-budget              # XCTSkip count (a skip asserts nothing)
make fixed-font-budget        # raw .font(.system(size:)) ignores Dynamic Type
```

### When a gate stops you

Every gate prints what it found, where, and what to do. None of them are advice.
The three legitimate responses, in order of preference:

**1. Fix the thing.** Usually right. The gate is describing a real defect.

**2. Waive it, with a reason.** Some gates accept an inline marker when the code
is safe by construction. The reason is mandatory — a bare marker is itself a
gate failure, because the next reader has to be able to check the claim.

```swift
// empty-range-ok: `breakpoints` is a literal table declared just above
// with a fixed set of entries; it cannot be empty.
for i in 1 ..< breakpoints.count { ... }
```

Existing markers: `empty-range-ok:`, `swallow-ok:` (empty catch),
`// spec:long-function` / `// spec:deep-nesting` (refactor spec).

**3. Raise a budget, with a commit trailer.** The `.ci/*.txt` ceilings may only
go **down** without justification. `check_budget_monotonicity.sh` compares your
`HEAD` against `HEAD~1` and fails a raise unless the commit says why. A
trailer with no reason after the file name acknowledges nothing, and every
acknowledged raise is listed with its reason on the CI run's summary page:

```
budget-raise-ok: .ci/shared_usage_budget.txt the FR-format decoder needs
EncryptionManager.shared to open payloads written by the previous build, and
there is no way to reach that key without the singleton.
```

What is **not** a legitimate response: deleting the check, widening its scope
until it passes, or writing the current measurement into the budget file as a
matter of habit. That last one is the common failure — it silently converts a
ceiling into a high-water mark. `check_budget_monotonicity.sh` exists because it
happened here, twice.

### The two gates that check the other gates

These are the ones worth understanding before changing anything, because they
are what makes the rest trustworthy.

`verify_gates_fail.sh` takes each gate, plants a violation it is supposed to
catch, and requires it to go red. A gate that stays green with a planted
violation is reported as **"not protecting anything"** — the loudest failure in
the repo, because a check that passes while measuring nothing is worse than no
check: it is documented as protection.

`verify_tests_fail.sh` does the same to the test suite. It mutates production
behaviour — inverts a recovery label, drops an encryption flag, reverts a
formula — and requires a named suite to fail. A mutation that **survives** means
the tests execute that code without asserting anything about it.

Both treat a **skip** as a failure. A skipped check was not verified, and a run
where everything skipped would otherwise report success.

`GATE_SHARDS=3 ./scripts/verify_gates_fail.sh` runs the cases in three linked
worktrees of `HEAD` at once, each taking every third case, and fails if any of
them fails. CI runs it that way so the step fits in its job's time limit. It
verifies committed files only, so it refuses a tree with changes.

**After adding a gate, add its planted violation to `verify_gates_fail.sh`.**
**After fixing a bug, add a mutation to `verify_tests_fail.sh` that re-breaks
it.** A fix without a mutation is a fix that can silently regress.

Two traps worth knowing, both found the hard way:

- **Equivalent mutants.** If a mutation changes nothing observable — deleting a
  guard that a later check already subsumes — it can never be caught and will
  sit there as a permanent survivor. Delete it and note why, or the signal rots.
- **Run them alone.** Both scripts rebuild per case. Another `xcodebuild`
  against the same derived data produces transient build failures that read as
  "the suite was already red".

### Decomposing a long view (the remaining `spec_long_properties` budget)

`.ci/spec_long_properties_budget.txt` counts computed properties and inits
over the spec's declaration-length limit, and
`.ci/spec_deep_nesting_properties_budget.txt` counts declarations nested past
depth 2. Both are ratchets: CI fails if the count rises, and the number in the
file is lowered every time a file is finished. Read the current values from the
files, not from this page.

The `init(from decoder:)` Codable decoders in `HRVSession` and
`WorkoutMetadata` are over the limit and stay that way. Each carries a
`// spec:long-function` waiver, so it counts against
`.ci/spec_justified_long_budget.txt` instead. They are tables, one line per
stored property, and Swift will not let them be split: a struct initializer
cannot call a mutating helper, or read `self`, until every stored property is
assigned, and the alternative (a static builder returning a fully-formed value)
just moves a ~50-argument call into a `func`. Do not "fix" them by adding
default values to the stored properties so `self.init()` can run first — that
invents state the decoder is supposed to be reading.

The sibling counters for FUNCTIONS — `spec_long_functions` and
`spec_deep_nesting` — have their own budgets. Lifting a long computed property
into a `private func` moves the violation from one bucket to the other, so a
func you extract has to land at or under 20 lines and depth 2 in the same pass.

Worked examples, in the order they are worth reading — each of these files is at
zero on both counters:

| File | Shape it demonstrates |
| --- | --- |
| `BiometricsSettingsPage` | a `Form` of `Section`s, one property per section |
| `RecordView` + `RecordView+Acceptance.swift`, `+LiveRecording`, `+QuickResults` | the same, with each section in a sibling file named for what it shows once the type body passed 500 lines |
| `WorkoutPreflightView` | disclosure groups, and a chip row split down to `sportChip(_:)` |
| `TrainingDetailView` | `withPageChrome(_:)` for a long modifier chain, and a struct init pair replacing two closure-typed locals |
| `FitnessPostSummaryView+Feeling` | a 101-line tile builder turned into `append…(&tiles)` steps |
| `FitnessRecordingView+Physiology`, `+StopButton` | `GeometryReader` layers, and a hold-to-confirm button split into track / fill / label |
| `HistoryView` | a `List` of grouped sections, plus swipe/context actions lifted into `withEntryActions(_:entry:)` |
| `GetMeBackView` | `withAlerts(_:)` / `withLifecycle(_:)` peeling three alerts and three lifecycle hooks off one body |
| `LoadTrajectoryView` | `some ChartContent` helpers — the mark builders are not `some View` |
| `LiveNavigationFacts` | non-view code: a 58-line array element split into an entry, a hoisted `static let` description and three resolver steps |
| `AnalysisSummaryGenerator+Interpretation` | a 98-line `switch` over score categories, one string-builder per case behind an `Inputs` struct |
| `MorningResultsViewModel` | statistics: averages, baselines and the 7-day trend each computed by their own function |
| `WorkoutDetailFacts` | the fact catalogue: one property per entry, `description:` hoisted to a `static let`, the resolve closure lifted to a method |
| `LiveCoachingFacts` | a 173-line `location.situation` resolver split into fix / address / POI / journey record builders |
| `AnalysisSummaryGenerator+ActionableSteps` | pure logic: a 236-line `[String]` builder turned into `append…(&steps, gates:)` steps over one `PushGates` value |
| `TroubleshootingPage+DiagnosticActions` | a `Group` of `Section`s where every `Button { } label: { }` became `Button { action() } label: { … }` |
| `MorningResultsView` | the widest one: `withSheets` / `withDialogs` / `withLifecycle` peel 3 sheets, 3 dialogs and 4 lifecycle hooks off a 325-line body |

**The metric only moves when every piece lands at or under 20.** Splitting one
610-line declaration into thirteen 40-line ones turns one violation into
thirteen. A partial pass makes the number worse even though the code is better,
so finish a file or revert it.

Recipe:

1. Lift each top-level child of the `Form` / `List` / `VStack` into its own
   property, named from its `// MARK:` comment or its `header:` literal.
2. Split any `Section { } header: { } footer: { }` still over 20 into
   `xFields` / `xFooter`.
3. Lift the input row (`HStack { Text; TextField }`) out of `xFields`.
4. For nesting, lift the innermost container — `Toggle { VStack { … } }`
   becomes `Toggle { xLabel }`.
5. If the type body then passes 500 lines, move the sections to sibling
   files named for what each shows (see `RecordView+Acceptance.swift`).

Traps:

- **A block that reads a closure parameter or an outer `let` cannot become a
  parameterless property.** `cannot find 'x' in scope`. Make it a function
  taking the value.
- **`private` does not reach across files.** Moving sections to sibling files
  means widening the members they use — *and the nested types*, because a
  `private struct` also forces every property using it to stay private.
- **Two `@ViewBuilder` on one declaration is a compile error** that only surfaces
  at build time. The SwiftLint rule `stacked_result_builder` catches it, so
  run `make lint` before `xcodebuild` — it turns a forty-minute discovery into a
  two-second one.
- **Use `scripts/add_swift_file.py`** to register a new file. Registering by hand
  can put a file in the wrong group and produce a "build input file cannot
  be found" for a path that plainly exists.
- **Check the path is new before writing it.** Writing a "new" file over one
  that already exists destroys working code, and the only symptom may be a
  `cannot find '…' in scope` from an unrelated file.
- **Verify by counting lines against a backup, not by reading the diff.** A
  script can silently drop a whole block, such as a `.sheet(item:)`, and
  nothing fails. The file just gets shorter.
- **A modifier chain belongs with the view it hangs off.** Lifting only the
  balanced `HStack { … }` block leaves `.frame(…)`/`.background(…)` dangling at
  the call site: still correct, unreadable, and it defeats the point.
- **`if let x = …` binds `x` exactly as a leading `let` does.** A block lifted
  out of that branch compiles to `cannot find 'x' in scope`; the fix is the same
  as for closure parameters — pass it in.
- **Comments count toward the 20 lines.** A paragraph explaining the first
  child can push a declaration over. Move it to a `///` doc
  comment on the member it describes; that is where a reader looks for it
  anyway.
- **MapKit content is not a `View`.** `MapPolyline`/`Marker` conform to
  `MapContent`, so a lifted `-> some View` helper fails with "requires that
  'some View' conform to 'MapContent'". Give it `-> some MapContent` or leave it
  inline. The same applies to `Chart` marks (`some ChartContent`), toolbar
  items (`some ToolbarContent`, plus `@ToolbarContentBuilder`) and gestures
  (`some Gesture`).
- **A trailing-closure continuation belongs to the call above it.** `} label: {`,
  `} message: {`, `} header: {` are not new statements. Lifting a `Button { … }`
  without its `label:` leaves the label stranded and the file stops parsing —
  which SwiftFormat reports as "Unexpected token }" a long way from the cause.
- **Never rewrite identifiers with a bare regex.** Renaming `stress` to
  `v.stress` across a file also turns the sentence "Combined with high stress
  markers" into "…high v.stress markers", corrupting user-visible copy
  silently. Pass values as parameters (or re-bind them at the top of the new
  function) so the body needs no rewriting at all.
- **Check the rebuilt member BOTH ways, not just for loss.** A one-sided
  "nothing went missing" check passes when a bad slice pastes the same block
  twice, so the member comes back longer than it went in and still looks clean. Compare the line multiset before and after in
  both directions and declare every intentional structural change.
- **Take line numbers from a printed listing, never from arithmetic.** A
  hand-computed `i + 27` goes wrong, and each mistake costs a build. Print the member with absolute indices first, then slice with
  those numbers.
- **Re-indent with SwiftFormat's `indent` rule, per file.** The repo config
  disables `indent` to avoid tree-wide churn, so a lifted block keeps whatever
  indentation it had inside its old parent. Run
  `swiftformat <file> --rules indent --indent 4` on the file
  you just edited — it is whitespace-only and idempotent.
- **A run starting with `.` is a modifier chain, not a child.** Lifting one
  produces `private var x: some View { .alert(…) }`, which fails with
  "instance member 'alert' cannot be used on type 'View'".
- **A lifted block with more than one top-level statement needs
  `@ViewBuilder`** — including `let stats = …` followed by an `if`. Without it
  the compiler says "no return statements in its body from which to infer an
  underlying type". A body with an explicit `return` must NOT have it.
- **Rebuilding an `if / else if` chain is where blocks get dropped.** Replace
  each branch BODY in place, walking the branches back-to-front so the earlier
  indexes stay valid. Rewriting the whole chain in one splice can eat both branches.
- **A listing tool that prints 0-based half-open spans while your slicer is
  1-based inclusive breaks three files before you notice.** The symptom is
  always the same shape — a stray `}`, a duplicated line, a block indented one
  level too far — and it never looks like an off-by-one. Make the listing print
  the same convention the slicer consumes, once, and the whole class of bug goes
  away.
- **A capture guard belongs in the tool, not in your head.** Refuse to lift any
  block that references a name bound above it — closure parameters, `let`/`var`,
  `if let`, `for … in`, tuple patterns. Each one that slips through comes back as
  `cannot find 'x' in scope` at build time, minutes later.
- **Do not run a lifting tool to fixpoint over the tree.** Lift one named
  member at a time, against a file you have read.
- **`@ViewBuilder` is not free to re-add.** After a splice, check the attribute
  is attached to the member you meant — a blind insert lands it on whatever
  declaration now follows the comment block, and `[Double]` does not conform to
  `View`.
- **Reuse of a member name across two types in one file is fine; across one type
  it is `invalid redeclaration`.** Two members with the same name can look
  like they belong to different structs when they share one.
- **Grouping a long argument list two-per-line is a legitimate fix.** Several
  declarations sat at 21–24 lines purely because a call site put one argument on
  each line. Pairing the ones that belong together (`avgRMSSD:` with
  `baselineRMSSD:`) reads better and lands under the limit without inventing a
  helper nobody needed.

Counting the two budgets, for a file or for the tree:

```bash
bash scripts/check_refactor_spec_conformance.sh
```

### CI/CD (`.github/workflows/`)

- **`ci.yml`** — every pull request and push to `main` (scope `unit`),
  `workflow_dispatch` (with a `gates` / `unit` / `full` scope) and
  `workflow_call` from `testflight.yml` (scope `full`). Runs on `xcode-27` runners
  with Xcode 27.2 selected (`xcode-select -s /Applications/Xcode_27.2.app`). Jobs 3, 4 and 5 skip at the `gates` scope.
  - **Job 1 `lint-and-budgets`** — SwiftLint (0 errors, warnings under budget),
    tech-debt budgets, budget monotonicity, copy-perimeter, Info.plist drift,
    Sendable guard, SBOM drift, pinned package versions, log redaction,
    localization coverage, localization bundle reachability, localization
    resolution, UI-test fresh-install reset, skip budget, fixed-font budget,
    orphan-Swift guard.
  - **Job 2 `strict-concurrency`** — proves every build configuration is in
    Swift 6 language mode with `SWIFT_STRICT_CONCURRENCY = complete` and that
    warnings are errors in every Debug and Release build of the app and the
    watch app. The compiler is the gate; this job only makes sure
    nobody switches it off. Seconds on Ubuntu, no build.
  - **Job 3 `thread-sanitizer`** — the unit suite under TSan. The only thing
    that can show the `@unchecked Sendable` / `nonisolated(unsafe)` escapes
    (capped by `.ci/unchecked_sendable_budget.txt`, each in an allowlisted
    file, each naming the queue or lock that owns its state) are actually
    safe, as opposed to merely no more numerous than last week.
    `scripts/check_thread_sanitizer.sh` runs the tests serially
    (`-parallel-testing-enabled NO`, so race reports reach the log) and
    `TSAN_OPTIONS=halt_on_error=0` (so a report does not end the host), with a
    canary, `EmuquTests/ThreadSanitizerCanaryTests`, racing on purpose inside
    the same process. A sanitized host is sometimes blind for its whole life,
    so the run counts only if the canary's race is in its log; a blind run is
    retried once, and the gate fails if every run was blind or any report
    other than the canary's appears. Its last
    step writes the job's result to the run summary.
  - **Job 4 `release-build`** — `make release-build`: the Release
    configuration compiles with the optimizer, in parallel with the tests so a
    full-scope run fits its time limit. Its last step writes the job's result
    to the run summary.
  - **Job 5 `tests`** — `xcodebuild test` with coverage, against the floors in
    `.ci/min_coverage.txt`, `.ci/min_coverage_logic.txt` and the per-area
    `.ci/min_coverage_areas.txt` (scope `full`;
    `unit` runs the unit target against the Views floor only). Its last step
    writes the scope and the job's result to the run summary.
- **`gates.yml`** — on pushes to `main` and every pull request, ubuntu runner:
  the script gates from `make ci` that need only bash and python (no SwiftLint,
  no Xcode). About a minute. `main` requires
  this job ("Script gates (no Xcode)") and the five `ci.yml` jobs above to
  pass, on a branch that is up to date with `main`, before anything merges.
- **`security.yml`** — every pull request, every push to `main`, Mondays
  06:17 UTC, and on demand — submits `sbom.spdx.json` to the dependency graph
  (the only way the Swift packages get Dependabot alerts), and on a pull request a dependency review (ubuntu) of its
  base against its head. A manual review of two refs first requires every
  package pinned in `Package.resolved` in the dependency-graph SBOM.
- **`performance.yml`** — `workflow_dispatch` only — `AnalysisPerformanceTests`.
- **`testflight.yml`** — `workflow_dispatch` only — TestFlight build + upload.
  The deploy job runs in the `testflight` environment, which holds the signing
  secrets, accepts only `main` and waits for the owner's approval; the job's own
  `if:` also requires `refs/heads/main`. Secrets reach its scripts through
  `env:`, the signing keychain gets a random password, and a final `if: always()`
  step removes the keychain, certificate and API key.

### Dependency upgrade constraints

`polar-ble-sdk` is on **8.3.0**, and RxSwift is not in the graph.

**The constraint.** Polar 6.13.0 pins `RxSwift` with `.exact("6.5.0")`, and
RxSwift 6.5.0 ships no `PrivacyInfo.xcprivacy`. RxSwift is on Apple's list of
SDKs required to carry one, so an upload could draw **ITMS-91061**. The `.exact`
pin means RxSwift cannot be bumped on its own.

**Why 7.x is not the answer.** Polar 7.0.0–7.1.0 move to RxSwift 6.8.0, the
first release with the manifest — but 7.x sets `path: "Sources"` without
excluding `Sources/iOS/ios-communications/Tests/`, so the SDK's own test files
compile into the library target and the build fails on `Unable to resolve module
dependency: 'RxTest' / 'RxBlocking' / 'iOSCommunications'`. Verified by
resolving and building it: every error came from inside the SDK. That is a
packaging bug in Polar, not something callers configure around.

**Why 8.x.** From 8.2.0 the SDK narrows the target path and drops RxSwift
entirely, which removes the manifest problem at the root rather than
satisfying it. The acquisition layer uses the async API:

- Subscriptions are `Task`s, stopped with `cancel()`. Cancellation propagates
  into the `for try await` loop, so a loop body finishes its iteration rather
  than being cut mid-write.
- There are no `withCheckedThrowingContinuation` wrappers, so a stream that
  neither completes nor errors cannot leak a continuation and hang the caller.
- Stored exercises come from `listExercises`; `getOfflineRecordingStatus` and
  `requestRecordingStatus` return values directly.

**8.3.0 and the 8.x readiness contract.** 8.3.0 adds
`deviceDisconnected(_:info:)` with a disconnect reason and recovery action (the
app stops reconnecting on `removePairingAndPairAgain`, and connects again on
`retryPairing`, which Polar documents as not proving the phone's pairing is
gone) and retries service discovery. The
8.x readiness contract is the one to understand: `bleSdkFeatureReady` is only
delivered inside a ten-second window after discovery, although the
documentation says late features are reported too. Gating on that report would
leave a slow H10 connected with no heart rate, so the link treats an unreported
feature as worth trying and lets the SDK's per-call guard refuse it locally —
see [`ARCHITECTURE.md` → Strap Link and Reconnection](ARCHITECTURE.md#strap-link-and-reconnection).

**What is verified and what is not.** The stream-consumption logic — ordering,
cancellation, error propagation, not running the completion path after a cancel
— is covered by `EmuquTests/StreamForwardingTests.swift`, which drives
`StrapHeartRateFeed.drain` with a synthetic `AsyncThrowingStream` and needs no hardware. What
those tests do not and cannot establish is that Polar's SDK still talks to the
radio. Connect, stream, disconnect/reconnect and an overnight need a strap, the
same as any dependency upgrade.

### Tech-debt budgets (`.ci/*.txt`)

Numeric ceilings in `.ci/*.txt`, enforced by `scripts/enforce_tech_debt_budgets.sh`
(and friends): SwiftLint warnings, large-file count, coverage floor,
silent-`try?` count, `.shared` usage, and **legacy `ObservableObject` count**
(`legacy_observable_object_budget.txt` — ratchets new code onto `@Observable`).
`scripts/check_coupling_budget.sh` holds three more: hub back-references,
`AppDependencies.current` reads and pass-through forwarders
(`hub_back_reference_budget.txt`, `locator_read_budget.txt`,
`passthrough_forwarder_budget.txt`), which fall only when a part is given what
it uses rather than the whole hub.
The Watch target is counted the same ways against one combined ceiling,
`watch_tech_debt_budget.txt` (its `try?` on write paths is shown but not added
again, since the `try?` count already holds it). A debt ceiling must be a whole number: the gates
that read one refuse anything else, and `check_budget_monotonicity.sh` treats a
ceiling that stops being whole (`83` → `83.0`) as a raise.
Every budget is **monotonic** — it can only ever be lowered, so these axes can't
regress. `scripts/check_budget_monotonicity.sh` enforces it: it fails any diff
that raises a `.ci/*.txt` value without a `budget-raise-ok:` commit trailer, so
editing a budget to turn CI green is visible as a raise, not as paid debt.
In CI it always has a baseline: `gates.yml` compares with the pull request's
base or the tip before the push, `ci.yml` with the parent commit (`docs/CI_POSTURE.md`).

The counters strip comments before matching `.shared`, `try?` and
`ObservableObject`, so a comment that mentions one is not counted as a use.

They are the machine enforcement of the §3 philosophy: the way the codebase is
guaranteed to only get cleaner, never worse. When you remove `.shared` calls or
migrate a type to `@Observable`, lower the matching budget in the same change.

### Tests

- **`EmuquTests/`** (~278 files): deep unit coverage of analysis/scoring/sleep/
  AI-routing/collector-state/persistence/sync. Shared helpers in
  `EmuquTests/Helpers/` (`TestTiming`, `TestOwned`, `HostDefaults`, `TestDataGenerators`)
  + `Mocks/` (MockHealthKitService). Includes `WatchMessageDecodingTests`,
  which covers the phone → Watch `WCSession` contract via
  `WatchMessageDecoding` — the watch target's decode logic, extracted from
  `WatchSessionManager.apply(_:)` so it is reachable from the iOS test target.
- **`EmuquUITests/`** (~18 files): smoke/flow coverage (onboarding, each tab,
  data deletion, permission denial, accessibility, appearance,
  localization smoke) plus the surfaces that need a reading or a sensor to
  exist at all — morning results opened from History, data export/import,
  the sensor sheet.
- **`Emuqu.xctestplan`**: single config, coverage on, **random execution order**.

Notable AI-quality gates: `CapabilityClassifierTests` (routing precision),
`DeterministicIntentTests` (example utterances that must and must not match, run through `DeterministicIntent.matchedPattern`), `MedicalQueryGuardTests`,
`FactCatalogValidationTests`.

### How a change lands

Emuqu has one maintainer, so there is no second reviewer: the gates are the
reviewer. The Linux gates run on every push to `main` and on every pull
request; everything that needs Xcode runs on pull requests or on demand.

#### The one rule that matters

**Every gate is enforced, and no gate is waived.** If a check fails, the fix is
to change the code or to change the rule with a written reason. Adding a
`swiftlint:disable` with a better paragraph attached is not a fix, and a
justification that survives review becomes a documented rule change, not a
local escape.

There are currently zero `swiftlint:disable` directives in `Emuqu/Sources`.
Keep it that way.

#### Before you start

```bash
make setup-hooks
```

The hook runs SwiftLint and SwiftFormat on the staged files. A SwiftLint error blocks the commit;
SwiftFormat only reports whether the staged files drifted, because most of the
tree does not yet conform to `.swiftformat`. CI runs SwiftLint too, in
`ci.yml`'s macOS lint job on every push and pull request; the hook catches a
lint regression before it is even committed.

#### While you work

**Build after every edit, and run the unit target once per file.** Do not batch
verification across ten files and then try to bisect a failure.

```bash
xcodebuild -project Emuqu.xcodeproj -scheme Emuqu \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build

xcodebuild test -project Emuqu.xcodeproj -scheme Emuqu \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:EmuquTests
```

Warnings are errors (`SWIFT_TREAT_WARNINGS_AS_ERRORS = YES`). A build that
emits a warning does not compile.

#### Budgets ratchet down, never up

`.ci/*.txt` holds a ceiling for every category of accepted debt — singleton
reach-throughs, `try?` uses, legacy `ObservableObject` conformances, SwiftLint
warnings, `@unchecked Sendable` escapes, and more. When you reduce one,
**lower the budget file in the same change** so the gain is locked in.

Raising a ceiling, or lowering one of the `min_*` floors, needs a trailer line
in the message of a commit that lands with it:

```text
budget-raise-ok: .ci/<name>.txt <why the debt is worth taking and when it will be repaid>
```

The path must be written exactly as shown; the reason is for the reader.
`gates.yml` is the guard that enforces this: on a push to `main` it compares
every budget with the commit before the push, and on a pull request with the
target branch, and fails on any loosening without a matching trailer in that
range. Locally, `make budget-monotonicity` compares the working tree with the
merge base of `HEAD` and `origin/main`, so it sees a raise you already
committed on the branch as well as an uncommitted one, and reads trailers from
every commit the branch adds; it cannot see a trailer you have not committed
yet. Without an `origin/main` it compares with `HEAD` only and says so.
`BUDGET_BASE_REF=<ref>` picks another baseline. Treat an increase as a
decision, not a formality.

#### Adding a new Swift file

The Xcode project is checked in. A new file in `Emuqu`, `EmuquTests` or
`EmuquUITests` must be registered in `Emuqu.xcodeproj/project.pbxproj` at
**four** points: `PBXBuildFile`, `PBXFileReference`, the group's `children`
array, and the target's `Sources` build phase. `make orphan-swift-guard` fails
if a file on disk is not in the project, which is the usual way a missed
registration is caught.

`EmuquWatch Watch App` is the exception: it is a synchronised folder, so a file
there is in the watch target by being on disk. Do not register it by hand; a
second, explicit entry builds the file twice and fails with "Multiple commands
produce".

A path containing `+` **must be quoted** in the file reference —
`path = "Foo+Bar.swift";`. An unquoted one makes `xcodebuild` unable to read
the project at all, which reads as catastrophic corruption and is a
two-character fix.

#### Adding user-facing text

Every user-visible string is localized into 17 languages and CI enforces 100%
coverage. Use `String(localized:bundle:)` with `LanguageManager.appBundle` —
`make localization-bundle-guard` fails an unqualified lookup.

**Do not reformat an existing localized literal.** The string *is* the key.
Rewrapping one across lines can change what Xcode extracts, which orphans the
translations behind it. If a localized line is too long for the line-length
rule, leave it long; that is why those warnings are in the budget.

Health copy passes through `Tools/copy_linter/lint.py` (`make copy-perimeter`),
which fails on text that matches its regulated-claim patterns. Write what was observed, not what it
means clinically: "below your usual range", not "indicates a problem".

#### Before you open a pull request

```bash
make ci
```

Check the exit status, not the last line of output. **This is the enforcement.**
`gates.yml` runs the bash-and-python gates on every push, including the
tech-debt budgets and spec conformance. `ci.yml` runs SwiftLint, the macOS
build, the unit suite and Thread Sanitizer on every pull request; the UI target
runs only on demand and before a release (see
[`docs/CI_POSTURE.md`](CI_POSTURE.md)). So `make ci`, which includes the
UI target, is the gate rather than a convenience. `make ci` runs lint, budgets, spec conformance,
localization, copy perimeter, documentation links, the Release build
(`make release-build`), the unit suite under Thread Sanitizer
(`make thread-sanitizer`), and the full test suite with coverage. The test
suite is the slow part, because the UI target drives a real simulator.

Fill in [the pull-request template](../.github/PULL_REQUEST_TEMPLATE.md). It is
short and it is the only review record this project gets.

#### Style

The refactor specification in
[`docs/REFACTOR_SPEC.md`](REFACTOR_SPEC.md) is the
standard, and `make spec-conformance` enforces the measurable parts of it:
declarations stay at or under 20 lines, nesting stays at or under depth 2, no
commented-out code, no empty catch blocks.

The length and nesting rules allow a written waiver for a declaration that
cannot be split without harm. Waivers are counted against budgets in `.ci/`
(the `spec_justified_*` files), which ratchet down like every other budget, so
taking a new one is a budget raise and needs the trailer above.

Beyond what the gate measures:

- **Comments explain why, never what.** The code says what it does. A comment
  earns its place by recording a decision, an incident, or a constraint that
  the next reader would otherwise have to rediscover.
- **Name things for what they are.** `calculateOvernightHrvBaseline`, not
  `processData`.
- **Errors are typed and carry context.** No swallowed errors, no empty
  catches, no secrets in the message.
- **Prefer a pure function.** Side effects belong at the boundary; the middle
  of the codebase should be logic you can call from a test without a simulator.

#### Privacy changes

Any change that alters what leaves the device is a privacy change, not a
feature change. It needs the consent surface, `PrivacyInfo.xcprivacy`, the
privacy policy and the App Store Connect answers updated together.
[`.github/SECURITY.md`](../.github/SECURITY.md) describes how they line up;
keep all four in agreement.

---

## 11. Operations & runbooks

Operational playbooks live in [`docs/runbooks/`](runbooks/):

| Runbook | Use when |
|---|---|
| [`incident-response.md`](runbooks/incident-response.md) | A production incident (crash spike, data loss, sync failure). |
| [`hotfix.md`](runbooks/hotfix.md) | Shipping an urgent fix outside the normal cadence. |
| [`app-store-rejection.md`](runbooks/app-store-rejection.md) | App Review rejected a build. |
| [`data-deletion.md`](runbooks/data-deletion.md) | A user data-deletion request (GDPR/CCPA) — maps to `DataPurgeService`. |

---

## 12. Glossary

Domain terms you'll meet in the code and docs.

| Term | Meaning |
|---|---|
| **RR / PPI interval** | Time between heartbeats (ms). RR from ECG (H10), PPI from optical (Verity Sense). The raw signal everything derives from. |
| **RMSSD** | Root mean square of successive RR differences — the primary short-term HRV/parasympathetic metric. |
| **SDNN** | Standard deviation of NN intervals — overall variability. |
| **pNN50 / SDSD** | % of successive intervals differing >50 ms / SD of successive differences. |
| **LF / HF / LF:HF** | Low- / high-frequency spectral power and their ratio — autonomic balance. |
| **DFA α1** | Detrended Fluctuation Analysis short-term scaling exponent — fractal correlation of the RR series; used for recovery organization and as a workout aerobic-threshold proxy. |
| **Poincaré SD1 / SD2** | Nonlinear scatter-plot descriptors (short- / long-term variability). |
| **SWC** | Smallest Worthwhile Change — the ±0.5 SD deadband in the z-score scoring band (Plews/Buchheit). |
| **Recovery score** | Composite 0–100 (stored 0–10): HRV 60 % + Sleep 25 % + Vitals 15 %, with tier fallback and comeback-mode reweighting. |
| **Training readiness** | 0–10 gauge — the morning recovery score less the training done since the reading, decaying over 24 h and read against CTL. |
| **TRIMP** | Training Impulse — Banister sex-dependent exponential HR-reserve load per session. |
| **hrTSS / Power-TSS / NP / IF** | HR- and power-based training-stress scores; Normalised Power; Intensity Factor. |
| **ATL / CTL / TSB** | Acute / Chronic Training Load and training-load balance (form, CTL − ATL) — EWMA fitness-fatigue model. |
| **ACWR** | Acute:Chronic Workload Ratio — descriptive load-range context + a graded readiness modifier (never surfaced as an injury predictor). |
| **Window selection** | Choosing the best RR window in the 30–70 % band of actual sleep to compute the recovery metrics from. |
| **Comeback mode** | 21-day post-illness/injury reweighting of Tier 3 scores (HRV 80 / Sleep 20 / Vitals 0). |
| **Fact Catalog** | The set of ~200 typed data facts the AI can read via tool-use (`Assistant/Facts/`). |
| **Tier (Quick/Auto/Deep)** | The AI routing tiers, active only while Apple Intelligence is the selected model: Quick → Apple; Auto → classifier, mid tier to consented Grok then DeepSeek; Deep → the same consented mid-tier cloud (Apple if none). |
| **Flo / Coach / Flo Report** | Chat tab / mid-workout voice / auto-email — three AI subsystems, one model. |
| **Sync identifier / version (Apple Health)** | `HKMetadataKeySyncIdentifier` and `HKMetadataKeySyncVersion`, set on every sample and workout the app exports (`HealthExportIdentity.metadata`); a later save with the same identifier and a higher version replaces the earlier one. |
| **Recorded iCloud account** | The `userRecordID` of the Apple ID iCloud sync was turned on for (`CloudAccountIdentity`); sync reads and writes iCloud only while the signed-in account is confirmed to be it. |
| **Purge gate** | `PurgeGate`: the lock Delete All My Data holds, refusing archive writes and skipping uploads while it runs. |

---

## 13. Keeping this document current

This guide is a **map**. Its value is that it stays true. Rules for keeping it so:

1. **The code is the source of truth.** When this doc and the code disagree, the
   code wins — fix the doc. When a deep-dive doc (ARCHITECTURE/FLO)
   and the code disagree, fix that deep doc *and* any pointer here.
2. **Don't duplicate depth.** Keep algorithm internals, full API signatures, and
   exhaustive step lists in their home docs (§4). Here, record *structure,
   responsibilities, and pointers* only. If you're tempted to paste an algorithm,
   link to it instead.
3. **What to update when you change the code:**

   | If you… | Update in this doc |
   |---|---|
   | Add/rename/move a directory or a load-bearing file | §5 file map (and the §2 layer diagram if a layer changes) |
   | Add/rename a tab or root screen | §2 tab table, §5.9 |
   | Add a new external dependency/service | §1 system-context table, §5.4 |
   | Add/rename a core model type | §6 |
   | Change a major flow (recording/workout/AI/sync) | §7 (fix the anchors) |
   | Add a subsystem or move ownership | §8, §9 |
   | Add a doc under `docs/` | §4 |
   | Add a domain term | §12 |

4. **Anchors drift.** `file:line` citations go stale as files change — treat a
   wrong line number as a "refresh me" flag, not a lie. Symbol names are more
   durable than line numbers; prefer them when a line moves.
5. **Counts are indicative.** File counts (§5) drift constantly; don't treat them
   as invariants and don't chase them every commit — fix them when you're already
   editing the section.
6. **This doc is listed in the README doc index and the `refactor-spec` doc
   header** — keep those two links alive if you rename or move it.

> **For AI maintainers:** when you're asked to update the app and you touch any
> row in the table above, update the corresponding section here in the same
> change. Verify every citation you add by opening the file — never invent a line
> number.

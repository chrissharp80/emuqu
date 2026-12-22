# Voice Conversation & Tool Use

> **For the assistant ("Flo") architecture — provider matrix, fact catalog and routing layer — see [`FLO_ARCHITECTURE.md`](FLO_ARCHITECTURE.md).** This document is a complementary view focused on voice + tool-use behavior with field-test notes on what's known to misbehave.

This document covers how the AI assistant fetches your data, how voice
interrupts work, and — equally important — what's fragile, what's stubbed
out, and what's known to misbehave. It is deliberately not a sales sheet.

If you're reading this to decide whether voice mode is reliable: it is not
yet. The pieces are wired up and the architecture is sound, but expect
rough edges, especially around environmental noise, hallucinations, and
providers that haven't been field-tested for tool use.

The chat tab is named **Flo**. The audible mid-workout trigger voice is
called **Coach** (different `AssistantSubsystem`; you'll hear "Coach
here." as its first utterance instead of "Flo here."). The auto-generated
email goes out as a **Flo Report**. All three share the same model picker
and conversation history; what differs is the rendering channel and the
chat-bubble badge.

---

## Adaptive routing (Quick / Auto / Deep / Manual)

Per-turn provider selection is governed by a `RoutingMode` set in
**Settings → Flo → Routing**. The router lives at
[`SmartProviderRouter.swift`](../Emuqu/Sources/Assistant/Facts/SmartProviderRouter.swift);
the **capability classifier** at
[`CapabilityClassifier.swift`](../Emuqu/Sources/Assistant/Facts/CapabilityClassifier.swift);
the abstract-tier → concrete-(provider, model) mapping at
[`TierProviderMapper.swift`](../Emuqu/Sources/Assistant/Facts/TierProviderMapper.swift).

Routing acts only while **Apple Intelligence is the selected model**.
With any other model selected, every turn goes to that model and the
routing picker is disabled (`TurnRouter.preTierDecision`).

A provider switched off in Settings is never sent a turn: routing, the
composer, the send path and fact extraction all ask
`ProviderRegistry.canSend(to:)` (key present and provider enabled).
Switching off the selected provider moves the selection to a working
provider, or to Apple when none is left (`ProviderRegistry.keysChanged`).

With Apple selected the chat has **no text composer**: the input is the
suggestion chips (`PrefabQuestionChips`) and voice. So the "typed turn"
routing below applies to a question sent from a chip; free-typed text
exists only with a cloud model selected, where no routing runs.

| Mode | What it does (Apple selected) |
| --- | --- |
| **Quick** | Every chip turn stays on Apple Intelligence (on-device, free, fastest), except web searches, which go to a consented cloud provider that can search. Apple's safety filter may still refuse some health-adjacent prompts. |
| **Auto** | Session-sticky **capability classifier**. Apple when zero capability flags fire; otherwise the mid-tier cloud: xAI Grok, then DeepSeek, whichever the user has added a key for and accepted the consent sheet of. Apple when neither is consented. |
| **Deep** | Every chip turn takes the same consented mid-tier cloud as Auto; Apple only when none is consented. |
| **Manual** | Every turn → whatever you picked in the model picker (escape hatch). No routing logic runs. |

In Quick, Auto and Deep, voice turns and web searches go to the first
cloud provider in registry order whose consent sheet the user accepted,
if any; otherwise they stay on Apple. Apple runs the app's other tools
itself (email, contacts, directions, the route library), so those
requests stay on the device. A web search the classifier missed is
caught when Apple asks for `web_search` (web-search escalation, below).

### Capability-axis classifier

The router asks *"what does this question NEED?"* rather than how
complex it looks, because a simple-looking question can need something
the on-device model can't do ("what's the weather at the trailhead?" is
six words but needs a web search, which Apple's path refuses). It scores four
orthogonal binary axes, each read from phrase patterns
(`CapabilityMarkers`) in English and the languages the app ships:

1. **`needsTools`** — explicit action verbs (email, directions, save
   route, list contacts) OR data lookups beyond the static context
   block (per-workout deep-dives, full archive history, route library
   mutations).
2. **`needsWeb`** — facts outside the user's own data (weather, news,
   product recommendations, "is X commercially licensable?"), and
   explicit requests to search the web.
3. **`needsHistoricalDepth`** — comparisons against history older than
   the static 14-workout context block ("trend over 8 weeks",
   "month-over-month", "since I started").
4. **`needsSpeculation`** — speculative reasoning that on-device
   Apple's safety guardrail typically refuses but `MedicalQueryGuard`
   permits ("best guess on…", "predict next week", "what if I rest").

Truth table → tier:

Apple Intelligence calls every app tool but `web_search` itself, so
`needsTools` alone keeps a turn on the device. Only web, depth and
speculation move it off:

| Flags set | Tier | Provider (Apple selected) |
| --- | --- | --- |
| None of web / depth / speculation (tools or not) | `.quick` | Apple (on-device) |
| One of them, and no other flag | `.auto` | Consented Grok, then DeepSeek; else Apple |
| At least one of them, and two or more flags in all (tools counted) | `.deep` | Same as `.auto` (never a weaker model than a one-flag question) |

A statement that holds a marker word ("the weather was perfect for my
run yesterday", "this month I ran a lot") raises no flag, and neither
does a message `MedicalQueryGuard` refuses. An embedding gate (cosine to
per-axis prototype centroids) is available but off: calibrated on the
eval's tuning split (including 181 utterances by an independent
author), no gate above 0 graded better and an embedding-only flag graded
far worse; the simulator's word vectors are not the contextual embedder a
phone uses.
[`RouterEvalTests`](../EmuquTests/EvalUtterances.swift) grades the
classifier on a held-out split of 197 utterances by an author who saw
neither the classifier nor the other utterances. It measures 75% /
69% / 60% exact (voice-style / short / boundary), 77% / 77% / 69% on
the routing tier, against targets of 95% / 85% / 90%, with no medical
misroute; the floors are the measured scores. Most misses under-detect
the web, which the cascade catches at run time: Apple's call to
`web_search` hands the turn to a consented cloud provider that can
search. No test or eval phrase may copy a
prototype (`EvalPrototypeOverlapTests`).

### Voice-mode bypass

Voice does **not** route through `SmartProviderRouter`. The 22-turn
diagnostic session that prompted this rewrite showed every voice turn
landing on Apple even though Anthropic was configured: voice
utterances are reliably ≤ 12 words (Stanford 2024 multi-turn study),
the classifier votes Quick, session stickiness locks it.

Voice only reroutes while Apple is the selected model; any other pick
answers voice turns itself. With Apple selected (and any mode but
Manual), `TurnRouter.appleVoiceBypass` sends the voice turn to the
first available cloud provider, in registry order, whose consent sheet
the user accepted, on that provider's default model. Entering a key is
not consent. With no consented cloud, voice stays on Apple.
This mirrors ChatGPT Advanced Voice, Gemini Live,
Pi.ai, and Granola — production voice AIs all session-stick to a
single model for the duration of a voice session.

### Stickiness rules (typed turns, Auto mode)

1. **Upgrades always allowed.** Proposed tier > current → adopt
   immediately.
2. **Within settling window** (turns 1–3) → take the proposal as-is.
3. **Capability-clear escape.** Post-settle, if the classifier
   returns `Requirement.none` (zero flags) AND the proposal is
   `.quick`, downgrade is allowed. Without this, a single Tier-3
   question early in the conversation locks every subsequent simple
   lookup to the Deep tier.
4. **Otherwise sticky-up** — keep the higher tier.

### Web-search override

Apple Intelligence gets the tools that fit its budget through
`LanguageModelSession(tools:)` and runs all of them but `web_search`,
which `AppleToolDispatcher` refuses (the query would go to Tavily or
Anthropic, which only the cloud consent sheet discloses). `providerCanSearchWeb`
is false for Apple, so when `messageNeedsWebSearch(text)` detects a web
search and the turn resolved to Apple, it goes to the first consented
cloud provider in registry order instead. `messageNeedsWebSearch` reads
the same phrase patterns as the router's classifier (`CapabilityMarkers`,
English and the languages the app ships). A request for one of the app's
own actions stays with Apple even when a word in it reads as the web ("save
this route as Sunset Loop"), and "look up my HRV" is a lookup in the user's
own data, not a web search. No consented cloud → it stays
on Apple. Email, contacts, directions and route requests stay on Apple.

### Web-search escalation

The phrase patterns miss many questions that need the web ("is there a
half marathon in portland in march", "magnesium for sleep", "Wird es
morgen früh regnen?"), so they reach Apple. When Apple's model then calls
`web_search`, that call is the signal: `TurnRouter.webSearchEscalation`
picks the model the override above would, with the same limits (Apple
selected, any mode but Manual, the first available consented cloud),
plus two more: web search is on in Settings, and that cloud can search
(a search route exists: a Tavily key, or Claude set up with its notice accepted). `AppleToolDispatcher` ends
the Apple attempt only if none of Apple's reply has been shown
(`AppleReplyGate`) and no tool that changes the user's data ran this
turn; the chat then runs the turn on that cloud model, and the bubble
shows only its answer. In every other case Apple's model gets the
refusal note and answers without the web. A refusal from Apple's
guardrail is never sent to another model.

### Embedding fallback chain

For the optional gate, `SentenceEmbedder` uses
`NLContextualEmbedding(language: .english)` when assets are loaded, then
`NLEmbedding.wordEmbedding(for: .english)`. Asset download (~50 MB) runs
once on first launch via `Task.detached { try? await e.requestAssets() }`.
With the gate off, the markers decide alone.

### Adversarial-spend cap

A daily Tier-3 ceiling of 50 turns (`dailyTier3Cap`).
`recordTier3UsageAndCheck()` counts Deep turns that resolve to a cloud
model, per local date, in `UserDefaults`; once exceeded, the view-model
downgrades further Deep proposals to Auto for the rest of the day.

This changes the tier label, not the cost. Routing runs only with Apple
selected, and then `TierProviderMapper` maps `.deep` to the same
consented mid-tier cloud (Grok, then DeepSeek) and model as `.auto`, so a
downgraded turn goes to the same paid provider. The cap does not limit
spend.

### Deterministic intent shortcut

Before a voice turn goes to a model, `AssistantViewModel.send` checks
[`DeterministicIntent.tryMatch`](../Emuqu/Sources/Assistant/Facts/DeterministicIntent.swift)
(when no reply is streaming; typed turns skip it).
~30–50% of voice turns are repeats of a small set of factual lookups
("what's my recovery", "how did I sleep last night", "what's my RHR")
that don't need an LLM at all. The 14-pattern catalog maps each
trigger regex to a fact-catalog read + template render path that
costs zero tokens, runs in <50 ms, and stays on-device.

Patterns covered: `recovery_score_today`, `resting_hr_today`,
`hrv_rmssd_today`, `sleep_duration_last_night`, `last_workout_summary`,
`trained_recently`, `score_breakdown_today`, `sleep_stages_last_night`,
`body_weight`, `max_hr`, `lthr`, `sleep_latency`, `sleep_efficiency`,
`total_session_count`. Anything ambiguous, parameterised mid-sentence,
needing a tool call, or in the speculation/medical/web band falls
through to the LLM. Precision comes from keeping the patterns narrow
(first match wins; no confidence gate).
A spoken alert or list request (`SpokenRequest`) is read just before it, and
asks for the user's yes as a tool call would.
[`DeterministicIntentTests`](../EmuquTests/DeterministicIntentTests.swift)
checks it with example-based assertions, not a labeled-precision gate.

### Tier indicator on chat bubbles

Each assistant turn carries `routedTierRaw: Int?`; `ChatBubble`
renders a 6-pt dot below the model badge: green = Quick, blue = Auto,
purple = Deep. Manual-mode and voice-bypass turns leave the field nil
and render no dot.

### AFM prewarm

`AppleFoundationProvider.prewarm()` (idempotent, detached, `.utility`
priority) runs on a send, not in `AssistantViewModel.init`, when Apple
Intelligence is the selected model and the routing mode is not Deep
(`dispatchToProvider`; a selected cloud model answers itself). It warms
the model's shared assets (weights, tokenizer) with a throwaway session
while the fact registry and system prompt are built; the session the turn
uses is built with the real instructions and tools, whose prefix is still
processed on that first send. First-answer latency drops from ~1.5 s to
~300 ms on A17 / M-series.

### Voice preamble names the model

The earcon at voice-session start names the model handling the
turn: *"Flo here. Sonnet."* / *"Flo here. Apple."* /
*"Flo here. Haiku."* (the chat-tab voice conversation is the
`.voiceConversation` subsystem, whose `voiceAnnouncement` is "Flo
here."; only the mid-workout `.workoutVoiceCoach` subsystem says
"Coach here."). `VoiceConversationController.currentModelDisplayName()`
maps the active provider and
`AssistantViewModel.activeModelDisplayName` to a single-token label. Users were getting no
signal about whether Apple or Anthropic was talking back; the earcon
makes it audible.

### Cache health telemetry

`LLMCacheTelemetry.shared` records every provider's prompt-cache
hit/miss on the `.usage` stream event (Anthropic
`cache_read_input_tokens` / `cache_creation_input_tokens`, OpenAI
`prompt_tokens_details.cached_tokens`, DeepSeek
`prompt_cache_hit_tokens`, Gemini `cachedContentTokenCount`). A
**Settings → Troubleshooting → AI cache health** card surfaces
cumulative + last-10-turn hit ratios per provider, with a reset
button. Stays on-device.

---

## How the assistant fetches data

Every connected provider — including Apple — uses tool use. Apple
gets a compacted instruction prefix on top of the tool catalog
because of its tight 4K context window; the cloud providers send the
full instructions and lean on prompt caching.

### Tool-use path (all providers)

1. System prompt ships with the Fact Catalog exposed as a **tool schema**.
   Two layers (Anthropic's "progressive disclosure" / just-in-time pattern):
   the full catalog is over 200 `FactEntry` keys, but the
   model is handed a **compact meta-schema** (`CompactToolRouter` —
   `get_sleep`, `get_hrv`, `get_training_load`, … + `find_data` and
   `lookup_fact` for the long tail), NOT every key. The typed meta-tools cover
   the common asks. `find_data` searches every catalog entry by plain words
   and returns the `lookup_fact` key or the action tool that answers, so a
   fact the typed tools don't name is still found. `FloDiscoverabilityTests`
   fails if a catalog action can't be called or an entry can't be found. The prompt itself
   is small (~3 KB) and byte-identical every turn, so each provider's prompt
   cache hits on turn 2+.
2. When you ask a question, the model replies with one or more
   `tool_use` blocks. We resolve each locally by calling
   [`CompactToolRouter.resolveTool`](../Emuqu/Sources/Assistant/Facts/CompactToolRouter.swift),
   which maps the compact tool onto
   [`FactResolverRegistry`](../Emuqu/Sources/Assistant/Facts/FactResolverRegistry.swift),
   reads from `SessionArchive` + `SettingsManager` and returns a
   structured `FactValue`.
3. The result goes back in a continuation message. The model either asks
   for another tool (chained lookup) or composes a text answer.
4. Hard cap: **8 tool calls per turn** (`AssistantToolRunner.maxToolCallsPerTurn`).
   On the 9th the resolver returns a synthetic
   `{"status":"missing","reason":"tool budget exceeded"}`, and we give the
   model one more pass to compose a closing sentence before force-exiting
   the loop.

A tool-capable model gets history through tools, not as a dump of the whole
archive in the system prompt. That keeps each turn's prompt small and lets
Apple answer per-workout history queries within the 4K window.

### Apple Intelligence — tool wiring + verbatim compaction

Apple's tool-use lives behind a thin adapter:

- **[`AppleToolCatalog.wrap(_:handler:)`](../Emuqu/Sources/Assistant/Providers/AppleFoundationToolAdapter.swift)** —
  wraps each `ToolSpec` in a `Tool` whose `Arguments` is `GeneratedContent`
  and whose `parameters` is a `GenerationSchema` built from the spec's own
  parameters (`AppleToolSchema`: each by its name and type, the required
  ones present), so guided generation holds every call to the tool's
  parameters. `Output = String`. The adapter forwards the arguments'
  `jsonString`, a JSON object of those parameters, to the dispatcher. A
  spec whose parameters make no schema is left out of the session, logged.
  A call whose arguments are not a JSON object (from any provider) gets
  `invalidParameter` back (`CompactToolRouter.argumentRefusal`), never the
  tool's default answer.
- **[`AppleToolDispatcher.shared`](../Emuqu/Sources/Assistant/Providers/AppleToolDispatcher.swift)** —
  `@MainActor` singleton. Before each Apple-routed send,
  `AssistantViewModel.dispatch()` calls
  `AppleToolDispatcher.shared.setRegistry(factRegistry)` so the
  adapter handler can find the active `FactResolverRegistry`. The
  handler builds a `CompactToolRouter`, calls `resolveTool`, and
  returns `FactValue.toToolResultJSON()` — the same envelope cloud
  providers see (`{"value": …, "missingReason": …, "asOf": …,
  "confidence": …}`). Wire-shape parity across providers means the
  schema teaches absence semantics structurally instead of via a
  prompt rule.
- **[`AppleContextCompactor`](../Emuqu/Sources/Assistant/Facts/AppleContextCompactor.swift)** —
  Apple's `LanguageModelSession` enforces a combined ceiling (system +
  transcript + tools + response) the model reports
  (`SystemLanguageModel.contextSize`, read from iOS 26: 4,096 tokens there,
  8,192 measured on iOS 27; never planned below 4,096). Without
  compaction, a 20-turn voice conversation hits
  `.exceededContextWindowSize` around turn 12-15. The compactor
  drops oldest user/assistant pairs verbatim once the transcript
  reaches 70% of the budget, keeping the most recent user turn and
  walking newest→oldest. Verbatim deletion (per CogCanvas
  arxiv 2601.00821) preserves quoted preferences ("call me Sam", "I
  run 50 km/week") that LLM-summarisation would blur, and avoids
  recursively calling Apple to compress its own context.
- **Session cache** — `AppleFoundationProvider.SessionCache` reuses
  one `LanguageModelSession` across multiple sends as long as the
  instructions and tool-catalog hash haven't changed and the question and
  reply just before the new question are the exchange the session itself
  last answered (`AppleExchange`). A regenerated question, another
  provider's reply, or a reply the app rewrote afterwards (scrub, number
  check, cap) gets a fresh session built from the transcript as shown. Sessions
  rotate after 20 turns to bound KV-cache drift, and also whenever the
  session's running token estimate says a follow-up (prompt, one capped
  tool result, the 512-token reply reserve and a margin) would not fit
  the 4 K window. On a cache hit the provider sends only the latest user
  turn (the session remembers prior turns); on miss it sends the
  compacted transcript. Replies are capped at 512 tokens
  (`GenerationOptions.maximumResponseTokens`).

### What's in the catalog

Namespaces (21 top-level key prefixes, ~240 entries): `user`, `app`,
`session`, `sleep`, `hrv`, `vitals`, `recovery`, `baseline`, `walks`,
`training`, `heat`, `score`, `workout` (live + per-session +
power-derived), `routes` (`routes.library.*`), `tags`, `hrr`,
`assistant`, `web`, `location`, `directions`, `breadcrumb`. A handful of
entries in those namespaces are composites (aggregated multi-call
queries such as `recovery.today.full`). Each entry is declared as a `FactEntry`
in
[`AppFactResolver.swift`](../Emuqu/Sources/Assistant/Facts/AppFactResolver.swift).
Adding a new fact is one line in one file — the tool schema regenerates
deterministically at request time and the model discovers it next turn.

**Location namespace** (`location.*`) — works whether or not a workout
is active. Cache fast-path: when a workout is recording OR the app is
foregrounded, the resolved address is kept fresh in
`RoadGeocodingService.shared.current` (workout pipeline + ambient
location service both feed it). Tools return cached values instantly
when < 5 minutes old; on miss they fall back to a 5-second cold fetch:
- `location.current` — resolved street + locality + state + country +
  nearest cross street + intersection. Use for "where am I" / "what
  street am I on".
- `location.current_detailed` — adds heading (degrees + compass
  cardinal), speed (m/s + mph + km/h), altitude (m + ft), GPS
  horizontal accuracy.
- `location.set_address` — forward-geocodes a free-text address the
  user told you and overrides the ambient context with it. For when
  GPS is failing and the user provides a verbal location.

**Directions namespace** (`directions.*`) — turn-by-turn powered by
MapKit. Engages an `ActiveRouteSession` after the first calculate;
subsequent step queries are <10 ms with no network:
- `directions.routeTo` — engages a walking (or driving) route.
  Destinations: `origin` (breadcrumb origin), `home` (saved Settings
  address), `parking` / `park` / `help` (hospital) / `police` /
  `fire` (`MKLocalSearch` nearest), or typed `address`. It is not an
  emergency service: a hospital result carries `safety_first`, telling
  the model to give the local emergency number before any route detail.
- `directions.next_step` — live next-turn against the user's cached
  position. Returns upcoming instruction, distance to it, total
  remaining, an `arrived` flag (true within 25 m of destination).
- `directions.clear` — drops the active session. Use when the user
  says "never mind" or has acknowledged arrival.

**Breadcrumb namespace** (`breadcrumb.*`) — Get Me Back trail
introspection. Read-only; mutating the store belongs to the
GetMeBackView UI:
- `breadcrumb.active` — currently-engaged trail (origin coord, label,
  fix count, walked-out distance, crow-fly distance back to origin).
- `breadcrumb.recent` — newest 10 archived trails (includes auto-
  archived workout tracks, labelled "Run on Apr 29, 8:13 AM" etc.).
- `breadcrumb.count` — number of trails in the archive.

**Score-architecture facts** — let the AI answer
questions about the v3.oct2026 score change without inferring from
indirect signals. Live-evaluated, no caching:
- `score.algorithm.version` — `"v3.40.dec2026"`. Carries the description
  of what changed and the citation behind it (Impellizzeri 2020/2021)
  so the AI has full context when the user asks.
- `score.history.recomputed_under_v2` — Bool. False when an upgrading
  user chose "Maybe later" on the disclosure modal; the AI should warn
  that older session scores in the context may still be under v1.
- `user.settings.comeback_mode_active` — Bool. When true, the recovery
  score is using HRV 80% / Sleep 20% / Vitals 0% instead of the standard
  60/25/15 for 21 days.
- `user.settings.comeback_mode_day_in_window` — Int (0–20) or missing.
  Lets the AI phrase "you're 5 days into a 21-day comeback window"
  instead of just "comeback mode is on".

**Vitals fallback** — in addition to the overnight `vitals.latest`
record:
- `vitals.hr_now` — most recent HR sample from any source via
  HealthKit (Watch / strap / etc.), with a 10-minute staleness gate.
  Used when there's no live workout and the user asks "what's my HR
  right now". Returns notRecorded for samples older than 10 min so
  stale readings don't lie.

**Live workout namespace** (`workout.live.*`) — populated only while a
workout is recording, otherwise returns `.missing(.notRecorded)` with
detail "no workout active":

- `workout.live.active` — cheap boolean, model calls this first
- `workout.live.snapshot` — full per-tick LiveWorkoutSnapshot
- Per-metric atomic keys:
  `workout.live.{sport, elapsed_sec, hr, pace_sec_per_km, speed_m_per_s,
  distance_meters, alpha1, alpha1_band, alpha1_status, cadence_spm,
  elevation_gain_meters, power_watts, location, units_preference}`
- `workout.live.recognized_route` — name + direction (forward / reverse)
  when a saved route was matched mid-workout
- `workout.live.route_topology` — climbs queue (capped at 5, each with
  distance ahead + length + grade + gain), total ascent remaining,
  peak altitude, altitude above route minimum, steepest grade ahead,
  meters to peak. Drives the AI's "what's coming up?" answers.
- `workout.live.weather` — temperature, wind speed + direction,
  humidity, conditions string (MET Norway). 30-min
  cache TTL.

**Power-derived workout facts** (`workout.power.*.by_date($date)`) —
computed at session finalize when both a power source (Stryd / FTMS /
PM5 / CPS) and the matching FTP (`runningFTPWatts` / `cyclingFTPWatts`)
are present:

- `workout.power.avg.by_date($date)` — average power for the date
- `workout.power.normalized.by_date($date)` — Coggan NP
- `workout.power.peak.by_date($date)` — peak watts
- `workout.power.tss.by_date($date)` — Power-TSS, `(NP/FTP)² × hours × 100`
- `workout.power.intensity_factor.by_date($date)` — NP / FTP
- `workout.power.variability.by_date($date)` — NP / avg power

When the workout had no power source or FTP isn't set, the IF / TSS /
variability facts return `.missing(.notRecorded)` with a detail
string ("FTP not set for this workout's sport" / "no power data
captured").

**User profile additions**:

- `user.profile.running_ftp` / `user.profile.cycling_ftp` — the
  FTP anchors for power-TSS

**HRV window classification** (`hrv.window.*`):

- `hrv.window.classification` (organized recovery / fragmented / etc.)
- `hrv.window.is_organized_recovery`, `hrv.window.is_consolidated`

**App utilities** (`app.*`) — TZ-aware time, sensor state,
settings:

- `app.now.{iso, local_date, timezone, day_of_week}` — call before any
  relative-date math so TZ doesn't bite you
- `app.devices.polar.{connected, battery_percent,
  recording_hours_since_charge, spec_capacity_hours, device_type,
  firmware, known_count}` — Polar strap / Verity. The hours-since-charge
  + spec-capacity pair is the honest battery-time-left answer
- `app.devices.{foot_pod, pm5}.{connected, known_count}` — Stryd /
  FTMS bike trainer / Concept2 PM5
- `app.devices.zwift_broadcast.{advertising, subscriber_count}` — BLE
  peripheral state
- `app.settings.{sleep_integration_on, sleep_hrv_augmentation_on,
  penalize_missing_sleep_on, training_load_integration_on,
  zwift_broadcast_on, healthkit_export_on}` — toggle states
- `app.healthkit.available`

**Assistant memory** (`assistant.memory.*`) — the cross-session
"remember this" store, exposed back to the AI:

- `assistant.memory.count`
- `assistant.memory.list` — every saved fact with id + text +
  created_at, newest first
- `assistant.memory.auto_extract_enabled`

**Live workout — road context** (`workout.live.location.*`):

- `workout.live.location.road` — current street name from
  reverse-geocoded GPS ("Elm Street", "US-441")
- `workout.live.location.locality` — city / town
- `workout.live.location.administrative_area` — state / province
- `workout.live.location.country_code` — ISO ("US", "GB")
- `workout.live.location.compact_address` — one-line ready to read
  back to the user

Refreshed every ~15 m of movement OR every ~60 s via Apple's
CLGeocoder (free, on-device where possible). Returns missing for
indoor workouts, before first GPS lock, or when the geocoder doesn't
recognise the coordinate (water, wilderness).

**Per-climb road names**: `workout.live.route_topology` returns each
climb with a `road_name` field when the route was saved through the
SavedRouteStore enrichment pass. Lets the AI say "the climb on Hill
Rd in 0.4 miles" instead of "a climb at distance 412 m."

**Live workout — coaching state** (`workout.live.thresholds.*`,
`workout.live.interval.*`):

- `workout.live.thresholds.active` — what physiological constraints the
  user pre-declared for this workout
- `workout.live.thresholds.any_breaching` — cheap bool guard
- `workout.live.thresholds.breach_state` — per-threshold breach seconds
  vs debounce; for DeepSeek and Gemini a threshold on a reading the Apple
  Watch or the iPhone's pedometer supplied answers
  `notSharedWithProvider` (`thresholdBreachWithheld`)
- `workout.live.interval.active` — bool
- `workout.live.interval.current_step` — label + step number + elapsed
  + remaining
- `workout.live.interval.next_step` — label of the step after
- `workout.live.hrr_capture_status` — coarse state of the post-Stop HRR
  capture window

**Web search** (`web.*`) — opt-in window onto the open web via Tavily,
or, with no Tavily key and Claude set up, via Anthropic's search with
the user's Claude key (`ClaudeWebSearchRelay`: the screened query alone,
in a request of its own):

- `web.available` — bool; true iff the user enabled web search in
  Settings AND a search route exists (a Tavily key, or Claude set up
  with its notice accepted). AI calls this first to avoid wasted
  action calls.
- `web.search(query, intent?, max_results?)` `[ACTION]` — runs a search
  constrained to a curated authority-domain whitelist:
  - `intent: "research"` (default) — PubMed, scholar.google,
    frontiersin, intervals.icu, fellrnr, joefrielsblog, alancouzens,
    Stephen Seiler, Marco Altini, Kubios, EliteHRV, HRV4Training, Oura,
    ACSM, UpToDate, Mayo, Cleveland Clinic
  - `intent: "manufacturer"` — Polar, Garmin, Stryd, Concept2, Wahoo,
    Tacx, Saris, Apple, Zwift official docs
  - `intent: "general"` — open web (only when neither fits)
  - All searches additionally exclude pinterest.com, quora.com,
    answers.yahoo.com, wikihow.com, ehow.com. Anthropic takes an
    allowed or a blocked list, not both, so on the Claude route only a
    general search sends the exclude list.
  - Every query passes `WebSearchQueryScreen` before it is sent, from
    every cloud model, Claude included. A query holding a numeric
    character, a number written as a word, ordinal, decade or counting
    word ("dozen") in a language it may be written in, or a Roman numeral
    from II to LXXXIX (`SpelledNumberWords`, from ICU's spell-out rules for
    every shipped language plus the forms they do not write), an age band,
    or a word for a sex, a third-person pronoun that says one, or a life
    stage only one sex goes through (`WebSearchPersonalWords`) is refused
    with `invalidParameter`, and the model searches again with a general
    question and tells the user their details were kept out; `SpO2`,
    `VO2max`, `alpha1`, `H10` and the like pass.

The system-prompt overlay enforces five hard rules for web search:
prefer user's own data, results are reference material (never medical
advice), always cite source URLs in Markdown, pick the right intent,
one search per turn unless the user explicitly asked for a survey.

**Routes library** (`routes.library.*`) — both read and **mutation**:

Reads:
- `routes.library.count` — scalar count of saved routes
- `routes.library.list` — every saved route with id / name / sport /
  created_at / distance / ascent / descent / climb_count

For DeepSeek and Gemini both leave out a route made from an Apple Watch
route, or saved before where it came from was kept
(`SavedRoute.mayBeFromAppleHealth`); a rename, engage or `app.task`
`delete_route` naming one answers `notSharedWithProvider`, not that no
route has that name.

Mutations (the catalog's first action tools — see "Mutation tools" §
below):
- `routes.library.rename(current_name, new_name)` `[ACTION]` — rename a
  saved route in place. Case-insensitive name match; returns an
  `invalidParameter` error when multiple routes share the name (forces
  the model to ask the user to disambiguate).
- `routes.library.save_workout(name, date?)` `[ACTION]` — save a
  finished workout to the library under the given name. Without
  `date`, defaults to the most-recent finished workout; with `date`
  (yyyy-MM-dd), targets a specific past one. Errors when the workout
  has no GPS polyline (indoor / no-fix sessions).

### Mutation tools (`[ACTION]`)

A small subset of catalog entries change app state instead of returning
data. They are dispatched through the same tool-use pipeline as reads,
but the contract is stricter:

1. **Description starts with the literal `[ACTION]` token.** This is how
   the prompt overlay enumerates them and how the model recognises a
   mutation tool without parsing semantics.
2. **Explicit-instruction-only.** The system prompt's tool-use overlay
   includes a hard rule: the model may only call a mutation tool when
   the user explicitly asks for the change in the current turn AND
   supplies the new value. Inference is forbidden.
3. **Confirmation read-back.** On success the action returns a record
   with the old + new values; the model must read this back to the user
   in plain language ("Renamed Daily 1 to Morning Loop") so there's a
   verbal receipt the change committed.
4. **Disambiguation surfaces verbatim.** When an action returns
   `invalidParameter` with a disambiguation hint, the model passes it
   to the user and asks — never guesses.
5. **No self-initiated undo.** Mutations stay committed until the user
   asks for the reverse.
6. **Destructive actions need the user's next message.**
   `assistant.memory.remove`, `assistant.memory.clear` and
   `assistant.contacts.remove` change nothing on the first call: it records a
   pending request (`AssistantActionConfirmations`) and returns
   `status=confirmation_required` with an app-written `ask_user` question.
   When the reply ends, the app shows that question under it and, in voice
   chat (workout voice included), speaks it after the reply in the app's
   language, word for word. Under a voice reply the question counts as
   asked only once that line has played to the end (`markSpoken`): a
   reply a workout alert cut off never speaks it, so no yes confirms it.
   A message sent while the reply was still
   arriving (queued behind the stream) was written before the question
   existed, so the request lapses and the app asks again.
   The same call made again runs only when the user's message directly after
   the question is a short, explicit yes (`AffirmationReply`: at most five
   words, opening with an affirmation in a shipped language, no negation,
   and every other word an affirmation, a polite filler or a word of the
   app's question, so "yes, maybe later" does not confirm). Another
   reply, an intervening turn or ten minutes cancels it. The `user_quote`
   check alone is not authorization: an instruction in a web result or a
   pasted email can make the model quote any span of the user's message.
   `assistant.memory.restore` undoes the last confirmed wipe until the app
   quits, and asks the same way first: a restore the model was steered into
   would put the facts the user wiped back into every later prompt.
7. **What the model would save is confirmed first.** `assistant.memory.add`,
   `assistant.contacts.add`, `assistant.artifacts.add`,
   `assistant.artifacts.update_status`, `location.set_address`,
   `routes.library.rename`, `routes.library.save_workout`,
   `routes.library.engage`, every `session.edit`, `directions.routeTo` to a
   typed address or to any place while directions are engaged,
   `directions.clear`, `workout.control`'s `mute_coach`, `add_alert` and
   `clear_alerts`, and `app.task`'s `end_trail`, `discard_trail` and
   `import_health_workout` change nothing on the first call, and answer
   `confirmation_required` the same way, every time
   (`DestructiveActionContext.gate`). Each action declares this per
   operation (`ActionWritePolicy`): an operation it does not declare is
   refused before it runs, and the few that change something without asking
   (pausing or resuming a workout, unmuting the coach, starting a trail,
   downloading the strap's recording, opening the Reports screen on a report, routing to a
   place the app holds while no directions are engaged) say why. The question names every field that
   will be stored (a contact's notes, an artifact's kind, the text a replace
   overwrites, the directions a new route stops), and the request is bound
   to all of them, to the target asked about (the trail recording, the
   workout and its exact alerts, the directions engaged) and to the question
   itself, so a call with other content, or one whose question would read
   differently (a memory wipe whose count changed), needs a new yes.
   Free text the model fills in is bounded: memory facts 160 characters,
   contact fields 80, 254 and 120, route names 80, artifacts 2000 and
   addresses 200. Finding the value in the user's
   message is not consent: "don't remember that I had knee surgery"
   contains the fact it refuses. A value the model took from a web page,
   an email or a tool result is shown to the user before it is saved. `assistant.email.compose` stages a draft only when
   its `user_quote` appears in the user's latest message, and stages the same draft (recipients, subject and body) once
   per turn: a repeat answers `status=already_staged` and opens no second composer (`AssistantEmailBridge.stageOncePerTurn`).
8. **No retry elsewhere after a change.** Once a tool call whose action
   declares a change for its operation (`ActionWritePolicy`,
   `CompactToolRouter.declaredWrite`) has run in a turn, a provider
   failure ends the turn instead of handing it to another model, so the
   action is not repeated. So does a fallback that ran one and then wrote no
   reply: the reply gets a short note that an action ran, and the next
   fallback does not start the turn over.
9. **Consent is checked per call.** A tool call runs only while the
   provider that asked for it has data-sharing consent and is switched on.
   A call made after a withdrawal mid-batch gets a refusal as its result
   and sends nothing, and the turn ends before anything goes back to the
   model. Withdrawing consent also stops a turn streaming from that
   provider, keeping the text already shown.
10. **Apple Health stays with providers that do not train on it.** Each
    round resolves its tool calls through the registry for its own
    provider (`TurnFactRegistries.registry(for:)`). DeepSeek and Gemini
    (`ProviderID.dataUse == .mayTrainModels`) get a registry built from
    shaped inputs (`FactArchive`, shaped settings, `FactTrainingMetrics`,
    `LiveWorkoutFeed`, no HealthKit manager), so no tool returns a value
    read from Apple Health or the iPhone's pedometer; keys answered from Apple
    Health return `missingReason: notSharedWithProvider` with the
    assistants that can answer (`AppleHealthWithheld`). The model says so
    instead of guessing. Apple's dispatcher and record answers use the
    whole-data registry (on-device).

The action entries the model can call are listed in
`CompactToolRouter.allowedActionNames`: artifacts add / update_status,
route library rename / save_workout / engage, contacts add / remove,
email compose, memory add / remove / clear / restore, web search, current location (plain, detailed,
situation), set address, and directions route-to / clear. Not all of
them change app state (the location and web-search entries read), but
all go through the same action path and contract.

**Known gap:** the catalog covers workouts (live + per-session + power),
training load, sleep / HRV / vitals / recovery snapshots per session or
per day, and the user profile. It does NOT yet expose monthly or
year-over-year aggregations.
Questions like "how is my sleep compared to six months ago?" will often
produce an "I don't have that" response or, worse, a confident-sounding
fabrication from the model. When you catch one, tell the assistant and
it should correct itself (the prompt has a hard rule against denying
what you reported hearing). Aggregations are on the list to add.

---

## Voice conversation flow

The mic button at the top-left of the chat tab toggles a continuous
voice conversation. This is not "press to dictate a message" — that's
the separate mic icon next to the text field. Voice conversation keeps
the mic hot the entire time so you can interrupt the AI mid-sentence.

### Audio session

On voice start, the `AVAudioSession` is configured as `.playAndRecord`
with mode `.voiceChat`, and the session's `AVAudioEngine` runs with voice
processing on (`setVoiceProcessingEnabled(true)`), which cancels the
app's own speech out of the microphone signal. Replies are played through
that same engine: `SpeechPlaybackSink` renders each utterance with
`AVSpeechSynthesizer.write`, converts it to the output's rate and schedules
it on an `AVAudioPlayerNode`, so voice processing sees what is being played.
Other apps' audio is ducked as little as the system allows (`.min`).
Dictation in the composer keeps `.measurement`. The category claim goes
through `AudioSessionCoordinator`, the single owner of
`setCategory` calls. Voice and `BackgroundAudioManager` (which claims
`.workoutCue` only while a spoken workout cue — the start announcement or a
workout coach line — plays) both declare INTENT through it; the coordinator
picks the strict-superset category (voice's `.playAndRecord` wins when both
are claimed), so a cue spoken mid-chat never changes the category under the
mic. When a cue ends during a chat it drops only its claim; when the chat
ends while a cue is still speaking, voice leaves the session up and the cue
deactivates it when it finishes. The session is active only while something
is audible.

No other component calls `setCategory` directly: a direct
`setCategory(.playback, ...)` call clobbers the voice recording config and
produces `kAFAssistantErrorDomain:1110 No speech detected` until full app
restart.

The engine is built once per session, not per turn. Listening reopens when
the player reports the reply's last buffer played back (not when the
synthesizer finishes rendering), so there is no fixed drain delay. When the
route or hardware format changes (AirPods connect or drop), the engine stops
itself and posts `AVAudioEngineConfigurationChange`; voice cuts the reply in
flight (`reply cut by route change` in the log), rebuilds the engine on the
new route and listens again. A rebuild that fails ends voice with "Couldn't
restart the mic". If the player cannot be connected, or rendering an
utterance produces no audio, the line is spoken with `speak()` instead and
the log says so.

Echo cancellation counts as running only while voice processing is on and
every line since the engine was built played through it
(`VoiceConversationController.echoCancelled`). While it is not (voice
processing failed to turn on, the player could not connect or start, or a
line fell back to `speak()`), voice works the older way: each turn rebuilds
the engine (`no echo cancellation this turn: rebuilding the engine` in the
log), and the transcript echo guards run (below).

If the recogniser errors with `1110` or `kLSRErrorDomain:301` mid-
session we auto-restart the recognition task (once per 1.5 s cooldown
to avoid tight loops). Empirically this covers the "audio route
changed mid-session" failure mode without the user having to toggle
voice off and on.

When a system interruption fires (phone call, Siri, timer alarm), the
voice session tears down entirely and does NOT auto-resume. You have
to tap the mic button again to start a new session. This is
deliberate — the user's context shifts during an interruption, so
silently resuming is worse than making you choose.

### Barge-in (interrupting the AI)

Three gates, **all required**, fire an interrupt while the AI's speech is
playing:

1. **Grace period**: 600 ms after speech audio starts playing (and again
   when it resumes after a pause), before the user could realistically
   have decided to speak.
2. **Sustained RMS**: input level above threshold for 300 ms of
   continuous voice. Rules out single pops, footsteps, car horns.
3. **≥ 2 recognized words** in your locale since TTS started. This is
   the critical gate. Wind and passing traffic produce sustained
   loud RMS but decode to zero words; "hey stop" decodes to two.
   If you want to interrupt, say at least two words.

With echo cancellation running, no text comparison with the reply decides
whether words are the user's: voice processing removes the reply from the
mic signal. Without it, a fourth gate applies: new words that overlap what
the reply has streamed so far (`VoiceEchoHeuristics.isEchoOfInFlightResponse`)
do not interrupt, and a finished turn that repeats the last reply
(`VoiceEchoHeuristics.looksLikeEcho`) is dropped with a "likely echo"
banner. A plain yes or no to a confirmation the user heard is never dropped.
A message the input
guard answers with the crisis, symptom or injury reply
(`VoiceEchoHeuristics.mustReachGuard`) is sent to the guard as the user's
turn when it interrupts (`interrupt(answering:)`), so it is answered
instead of dropped, unless the reply being spoken is that same reply.

Push-to-talk fallback: there's a **Send now** button in the voice
status pill (visible whenever the controller is listening). Tap it
to commit whatever transcript has been captured, bypassing the
VAD/silence logic. Use it if the recognizer stalls in wind or noise.

### Stop-button behavior

Both the chat **Stop** button and the voice **mic toggle** (when the
AI is speaking) fully tear down the response: they cancel the LLM
stream, stop the synthesizer and the speech player immediately, drop any
pending TTS buffer, and block late-arriving tool-use chunks from firing
resolvers after the fact. The chat's Stop reopens the mic in the same call.

This required explicit `Task.checkCancellation()` between every
streaming event and every tool round — Apple's `for try await` loops
do **not** throw `CancellationError` on `Task.cancel()` by default.

### Turn timeouts

- **30 s max turn**: `SFSpeechRecognizer` can silently stall in
  sustained noise. At 30 s we force-finalize whatever transcript
  exists. A silent turn on a live mic (audio arriving, no voice, no
  transcript) is not finalised empty every 30 s; it is left to the
  recognizer's own task end (`handleTaskEnded`), which replaces the task
  with a fresh one, so a few quiet minutes do not end voice.
- **3 s no-partial activity**: if the recognizer has gone 3 s without
  new partials but we have ≥ 4 characters captured, commit. Catches
  the case where ambient noise keeps VAD alive but actual speech
  stopped.
- **1.2 s end-of-turn silence** (primary): VAD-triggered after
  confirmed voice.

---

## What the assistant will not do

### Data honesty

The system prompt has hard rules forbidding fabrication:

- "Use ONLY numbers from tool results or the data context. If a value
  isn't present, say so — never invent a plausible-sounding number."
- "When a tool returns `status: missing`, respond with a brief
  acknowledgment and stop. Do not speculate, do not pivot to a
  related metric, do not volunteer a protocol."
- "Never deny a claim the user makes about something you said. If
  the user says 'you told me X', ask what they saw — don't flat-deny."
- "If the app doesn't have a capability (analyzing a map, reading a
  photo), say so ONCE and stop. Do not promise future updates will
  help."

Behind the prompt the app checks the numbers itself
([`FLO_ARCHITECTURE.md`](FLO_ARCHITECTURE.md) §3.4 and §11). Every number
a reply states must be in the data the model was given that turn: a tool
result, the data block (which carries the changes the app computed
against the session before and the baseline), or the user's own messages,
never Flo's earlier replies. A number with a unit comes only from a value
of that kind (53 bpm never grounds "53 ms"), and a difference or percent
change counts only between two values of one unit in the same sentence.
Training-load, overnight and sleep numbers are checked against the app's
stored values at the rounding the reply writes them to; a number the user
stated is never overwritten.

### Sports-science framing rules

Three additional system-prompt rules govern how the AI talks about
training-load metrics:

- **Translate jargon, don't recite it.** ACWR, TRIMP, TSB, CTL, ATL,
  SDNN, RMSSD, DFA α1, monotony, strain — these abbreviations belong in
  the AI's reasoning, not in its answer to the user. Say "your recent
  training is above your usual range" instead of "ACWR is 1.42." Direct
  user requests for an abbreviation by name ("what's my ACWR?") are
  still honoured — that's an explicit ask.
- **Recovery-score architecture.** The prompt states the weights the
  score uses, read from `ScoringWeights` (`ScoreWeightsText`), so they
  cannot drift from the score. Training load is NOT in it — never tell
  the user the score "penalised them for high training load." Heavy
  training shows up via its downstream effect on HRV, not as a separate
  term. When the user asks "why didn't training move my score?", explain
  that the architecture intentionally trusts HRV to tell us whether the
  body absorbed the work, rather than counting the workout twice.
- **No risk-prediction framings.** Never tell the user a number "predicts
  injury," sits in an "advisory zone," or indicates "danger." Those
  framings are retired. Describe what's observed (above
  usual range, below usual range, sharp recent increase) and let the
  user decide what to do.

These are prompt rules, not hard code gates. The model will still
occasionally hallucinate or pivot. When it does, calling it out
("that's not what I asked" / "where did you get that number?") is
the right move; the prompt tells it to acknowledge rather than deny.

### Voice-mode brevity

When the send comes from voice, an extra overlay gets appended:
"1–3 sentences, no markdown, no headers, no numbered lists. Plain
spoken prose only." The model still occasionally produces a
numbered list; it's still tuning.

### Always-on brevity

The base persona has a stricter `BREVITY` block that applies to ALL
sends (typed and voice):

- Lead with the answer. The first sentence MUST contain the
  headline number. "Recovery 72, slightly down from 76 yesterday."
- 1–3 sentences for "how am I doing" / "vs yesterday" / "what's my X"
  questions.
- NEVER emit `<data>...</data>` blocks, "let me check", "looking at
  your data", "first I'll fetch", or any other reasoning preamble.

The toolOverlay's extraction rule reads "Extract silently, then
answer. The first sentence of your visible reply IS the answer." It
does not ask the model to quote raw values in `<data>...</data>` tags,
which models take as permission to put those tags in the visible reply.

---

## Known failure modes

### Barge-in misses

- Speech below about −35 dBFS (`bargeInRMSThreshold`) won't trigger gate 2 even with
  recognized words. Bump your speaking volume or tap **Send now**.
- A single emphatic word ("stop!") won't interrupt because gate 3
  requires two. This is a conscious trade — single-word gates were
  constantly false-triggering on coughs.

### Barge-in false positives

- On phone speaker (no AirPods) the reply is loud at the mic; voice
  processing removes it, but any residue that decodes to two words would
  register as "new speech" and the AI cuts itself off mid-sentence. If
  this happens, the log shows `barge-in` lines during the reply; use
  AirPods.

### Tool-use accuracy

- Anthropic and OpenAI models tend to call tools correctly. DeepSeek
  and Gemini are less field-tested for our catalog. If one of them
  starts inventing values, switch to Claude Haiku for the same
  question and compare.
- Parameterized tools (e.g., `session_by_date`) require the model to
  pass a properly-formatted arg. If the model sends `{"date":"yesterday"}`
  the resolver returns missing — the model should retry with the ISO
  form. Most do; some need a nudge ("try again with yyyy-mm-dd").

### Provider pinning

- Every Claude model ID is a pinned snapshot.
- The OpenAI, Gemini, Grok and DeepSeek IDs can be repointed by the
  provider (DeepSeek's `deepseek-flash` moved to V4.1 Flash, for
  example); Gemini 3.1 Pro is a preview model.

### Apple on-device limitations

- Apple's safety filter occasionally refuses health-adjacent questions.
  That's Apple's call, not ours. Switch to Claude or ChatGPT for
  those.
- Apple gets tool use, so it can answer
  per-workout, per-date, route, and breadcrumb queries on-device.
  The 4K context ceiling still bites: very long conversations get
  oldest turns dropped verbatim by `AppleContextCompactor` once the
  transcript hits 70% of the budget. If a long historical analysis
  needs the full transcript, switch to a cloud model.
- Apple's reasoning depth is below cloud frontier models. Multi-week
  trend reasoning ("compare this month to last month") is one of the
  capability axes that drives the classifier toward `.auto` or
  `.deep` exactly so questions like that don't land on Apple.

### Hallucinations we've actually observed

- Data-layer bugs look like AI bugs when they surface through the AI.
  A wildly wrong figure, such as a sleep efficiency of "9592 %", is
  more likely a unit-scaling error in the data path than a model
  failure.
- Score values flipping between turns without acknowledgment — the
  turn-to-turn consistency rule in the prompt is supposed to catch
  this but models still slip.
- "Analyzing the map" — the model knows it can't, but sometimes still
  offers to "look at it after your next lap." The prompt tells it not
  to; compliance is ~90 %.

When you catch one, tell the assistant directly. The prompt's rules
are designed to respect user-reported observations.

---

## Files that matter

| What | Where |
| --- | --- |
| Fact catalog tools + resolver | [`Emuqu/Sources/Assistant/Facts/FactCatalog.swift`](../Emuqu/Sources/Assistant/Facts/FactCatalog.swift), [`Emuqu/Sources/Assistant/Facts/AppFactResolver.swift`](../Emuqu/Sources/Assistant/Facts/AppFactResolver.swift) |
| Tool schema → provider body | [`Emuqu/Sources/Assistant/Providers/AnthropicProvider.swift`](../Emuqu/Sources/Assistant/Providers/AnthropicProvider.swift), [`Emuqu/Sources/Assistant/Providers/OpenAICompatibleStreamer.swift`](../Emuqu/Sources/Assistant/Providers/OpenAICompatibleStreamer.swift), [`Emuqu/Sources/Assistant/Providers/GeminiProvider.swift`](../Emuqu/Sources/Assistant/Providers/GeminiProvider.swift) |
| Apple Tool adapter + dispatcher | [`Emuqu/Sources/Assistant/Providers/AppleFoundationToolAdapter.swift`](../Emuqu/Sources/Assistant/Providers/AppleFoundationToolAdapter.swift), [`Emuqu/Sources/Assistant/Providers/AppleToolDispatcher.swift`](../Emuqu/Sources/Assistant/Providers/AppleToolDispatcher.swift) |
| Apple session cache + tool wiring | [`Emuqu/Sources/Assistant/Providers/AppleFoundationProvider+SessionCache.swift`](../Emuqu/Sources/Assistant/Providers/AppleFoundationProvider+SessionCache.swift) |
| Apple 4K context compaction | [`Emuqu/Sources/Assistant/Facts/AppleContextCompactor.swift`](../Emuqu/Sources/Assistant/Facts/AppleContextCompactor.swift) |
| Capability-axis classifier | [`Emuqu/Sources/Assistant/Facts/CapabilityClassifier.swift`](../Emuqu/Sources/Assistant/Facts/CapabilityClassifier.swift) |
| Deterministic intent shortcut | [`Emuqu/Sources/Assistant/Facts/DeterministicIntent.swift`](../Emuqu/Sources/Assistant/Facts/DeterministicIntent.swift) |
| Tier router + session stickiness | [`Emuqu/Sources/Assistant/Facts/SmartProviderRouter.swift`](../Emuqu/Sources/Assistant/Facts/SmartProviderRouter.swift) |
| Tier → (provider, model) mapping | [`Emuqu/Sources/Assistant/Facts/TierProviderMapper.swift`](../Emuqu/Sources/Assistant/Facts/TierProviderMapper.swift) |
| Cache-hit telemetry surface | [`Emuqu/Sources/Assistant/Facts/LLMCacheTelemetry.swift`](../Emuqu/Sources/Assistant/Facts/LLMCacheTelemetry.swift) |
| Dispatch loop + voice bypass + budget + cancel | [`Emuqu/Sources/Assistant/ViewModel/AssistantViewModel.swift`](../Emuqu/Sources/Assistant/ViewModel/AssistantViewModel.swift) |
| Audio session + gates + PTT + earcon | [`VoiceConversationController.swift`](../Emuqu/Sources/Assistant/VoiceConversationController.swift) |
| System-prompt overlays | [`Emuqu/Sources/Assistant/Providers/AIProvider.swift`](../Emuqu/Sources/Assistant/Providers/AIProvider.swift) |
| Coding standard the code follows | [`REFACTOR_SPEC.md`](REFACTOR_SPEC.md) |

---

## Status

**Routing & cache strategy items live:**

- Capability-axis classifier
  (4 axes read from phrase patterns; embedding gate calibrated, off)
- Routing (Quick / Auto / Deep) acts only while Apple is the selected
  model; any other pick answers every turn
- Voice-mode bypass — with Apple selected, voice → first consented
  cloud provider, no per-turn re-routing; stays on Apple when none is
  consented
- Apple Intelligence wired to `LanguageModelSession(tools:)` via
  `AppleFoundationToolAdapter` + `AppleToolDispatcher.shared` —
  same `FactValue.toToolResultJSON()` envelope cloud providers see
- Verbatim 70%-of-4K context compaction
  (`AppleContextCompactor`) on Apple Foundation session input
- Deterministic intent shortcut for 14 common voice patterns
  ($0 cost, <50 ms, on-device)
- "Flo here. Sonnet." earcon naming the active model
- LLM cache-hit telemetry across the cloud providers (Apple is
  on-device and has no prompt cache; Grok reports none), surfaced in
  Settings → Troubleshooting → AI cache health
- `<live_state>` block in the last user turn rather than the system
  role, to protect the cached prefix from invalidation
- Anthropic prompt-cache breakpoints on last tool definition (1h
  TTL) + system prompt + conversation history
- Sorted-keys JSON across every provider serialiser to keep the
  cached prefix byte-identical across sends

**Voice MVP items live:**

- Three-gate barge-in (grace, RMS, words) over a voice-processed mic
- Tool use with deterministic schema serialization
- Interrupt cancellation including late-chunk drops
- Streaming glitch prevention (pre-tool-use text rewind)
- 8-call tool budget per turn (`maxToolCallsPerTurn`)
- 30 s max-turn and 3 s no-activity safety timeouts
- Push-to-talk fallback
- Recogniser auto-restart on 1110 / 301 with cooldown
- **First-partial 5 s watchdog** — recogniser restart if no partial
  arrives despite detected voice.
- **Task-end handling** — a recognition task that ends on its own while
  listening (its `isFinal` result) sends a non-empty final as the turn and
  replaces an empty one with a fresh task.
- **Final result on finalize** — the Apple path ends the task's audio
  (`endAudio()`) and sends the recognizer's final result, falling back to the
  partial after `SpeechFinalResultPolicy.finalResultTimeout` (1.5 s).
- **One engine per session** — built at the first turn with voice
  processing and the speech player; rebuilt only on an engine
  configuration change.
- **Per-error diagnostic enrichment** — `buffers`, `peakRMS`,
  `engine`, `route`, `state` attached to every recogniser warning in
  the error catalog for field diagnosis.

**AI-exposure MVP items live:**

- `MissingReason` enum + structured tool-result envelope
  (`value`, `missingReason`, `detail`, `asOf`, `confidence`)
- `Availability` closure gates entries from the schema when the user
  has no data; `validRange` start inlined into parameter descriptions
  at month granularity
- `.composite` FactEntry case with partial-data envelope
  (`{present, missing}`) + 5 initial composites
  (user.profile.snapshot, training.load.snapshot, walks.summary,
  recovery.today.full, recovery.week.summary)
- Rate limiter: 3rd consecutive missing (key, args) returns
  `.rateLimited` to break retry loops
- Output-size cap: 80 KB per-response, returns `.tooMuchData` on
  overshoot
- Resolver timing: wall-clock, warning log on >0.5 s and a louder one on
  >2 s; the value is kept either way (resolvers bound their own waits
  with `FactResolveTimeout.withTimeout`)
- Catalog version hash (SHA-256 of sorted-keys serialised schema)
- Cache-hit telemetry across all cache-capable cloud providers (Anthropic
  cache_read/creation, OpenAI prompt_tokens_details.cached_tokens,
  DeepSeek prompt_cache_hit_tokens, Gemini cachedContentTokenCount; Apple
  on-device and Grok report no cache)
- Byte-identity check: per-send schema hash logged; warning on drift
- CI catalog-validation suite: 8 tests (no duplicate tool names,
  parameterised entries have valid placeholders, composite deps
  resolve to real atomics, composites never depend on composites,
  availability closures run <50 ms, deterministic schema serialisation,
  tool names match provider name constraints, all tools have
  descriptions)

**Catalog coverage (the "AI aware of everything" ask):**

The catalog covers every user-visible data surface:

- `user.*` — profile (max HR, resting HR, LTHR, weight, sex, age,
  units, typical sleep), app capabilities
- `session.*` — overnight sessions (latest, by date, by ordinal, by
  id), each one record with that night's `hrv` / `recovery` / `sleep` /
  `vitals` records nested; an id of another session type is rejected
  with the lookup that covers it. Workouts are `workout.*`
- `sleep.*` — sleep sessions (latest, by date, recent N)
- `hrv.*` — HRV analyses (latest, by date, recent N — RMSSD, SDNN,
  pNN50, mean/min/max HR, LF/HF power, stress, readiness)
- `vitals.*` — respiratory rate, SpO2, wrist temperature, resting
  HR (latest + by date, with status classification)
- `recovery.*` — recovery score (latest, by date, recent N)
- `walks.*` — workout aggregates (count, distance, TRIMP, hardest,
  list per period)
- `training.*` — CTL, ATL, TSB, ACWR, composite snapshot
- `composites` — aggregated multi-call queries

**Facts the app shows on its own screens are in the catalog too**, so the
model never has to guess or deny them:

- **Load & Trajectory** — `training.trajectory` (via `get_training_load`
  `which:'trajectory'`): the trajectory verdict (building / detraining /
  high-strain / …), ramp band + rate, form descriptor (Fresh/Held/Working/
  Tired), and Foster monotony/strain. Assembled from the SAME inputs as the
  dashboard chip so the AI and UI can't disagree.
- **Sleep science** — `sleep.latest` / `by_date` / `recent` include
  `fragmentation_index`, `awakening_count`, `sleep_cycles`,
  `architecture_score`, `deep_front_loaded`, `rem_back_loaded`,
  `enhanced_sleep_score`, and age-adjusted range flags (SleepScienceAnalyzer).
- **Score age** — `recovery.score.latest` (and `get_today` /
  `recovery.today.full`, which read it) carries `days_ago` and `is_today`,
  so the model calls it this morning's score only when `is_today` is true.
- **Morning subjective + score internals** — `recovery.score.*` include
  `morning_feeling` (1–5) + `morning_feeling_tags`, `notes`,
  `training_readiness`, `data_quality` (good/preSleep/insufficient — so the
  AI can caveat a poor reading), and `perceived_readiness`.
- **Live HealthKit fallback for sleep + overnight vitals** — `sleep.latest`
  and `vitals.latest` are async: when the frozen `sleepSnapshot` is nil, or
  the `vitalsSnapshot` is nil or lacks a field Health could supply (the night
  hasn't been accepted, or the Watch synced sleep/vitals AFTER acceptance),
  the resolver reads the value LIVE from
  HealthKit (5 s timeout, cache-warm by morning via the sleep observer; the
  registry keeps an answer that took longer than its 2 s warning budget) and
  tags it `data_source=live_healthkit_pending_acceptance`. A partial vitals
  snapshot keeps its stored values and takes only the missing fields from
  the live read (`RecoveryVitalsBackfill.completed`, the merge the vitals
  backfill stores by). `vitals.by_date` and `vitals.recent` read the stored
  snapshot, which `VitalsBackfillCoordinator` completes for recent nights
  without any screen open. So the app's own
  HealthKit data answers a question about last night's sleep even before the
  morning results are opened, instead of returning `.missing`.

Three areas that look missing from a grep of top-level keys are
covered as record *fields* in the serialized record: nonlinear/ANS
HRV (`dfa_alpha1`, `sd1/sd2`, entropy, `pns/sns_index`, nocturnal dip, nadir)
in `get_hrv`; advanced per-session workout metrics (`vam_m_per_hr`,
`grade_adjusted_pace_sec_per_km`, `efficiency_factor`, `decoupling_percent`,
`dominant_hr_zone`) in `get_workout`; and per-metric trends with slopes in
`recovery.trend`. The "Capabilities the app does NOT have" list in
`AppKnowledgeBase` must not name features that ship with tools (Stryd/foot-pod
power, cycling power, custom intervals, route loading), or the AI denies real
features. The tool catalog is the source of truth for what the app can do.

Date-parameterised lookups use the midpoint-in-day rule so "Tuesday's
sleep" matches the session whose midpoint falls in that local day
(covers overnight sessions that cross midnight).

**Deferred (post-MVP):**

- Adaptive silence thresholds + whisper half-weight sampling
- Filler-timing state machine for chained tool calls
- Parallel-tool-call benchmark + client-side batching fallback
- Deferred namespaces / native `tool_search`
- `CatalogMetadataCache` actor + `MetadataCoordinator` invalidation
  pipeline (metadata sources don't emit the events this would react
  to yet; SchemaBuilder runs inline per send today)
- `PromptEnvelopeAdapter` protocol refactor (current per-provider
  code already enforces sorted-keys serialisation and the prefix
  shape; adapter abstraction is documentation not capability)

When a deferred item causes real trouble in use, reopen the spec and
promote it.

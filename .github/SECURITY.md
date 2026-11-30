# Security Policy

Emuqu is a solo-developer iOS app that handles personal HRV and sleep
data. This document covers the project's security posture, the conscious
trade-offs made for a solo workflow, and how to report a vulnerability.

## Reporting a Vulnerability

Please report suspected security vulnerabilities privately by email to
chrissharp80@gmail.com, the same address as Settings → Contact Support.

Please include:

- Affected app version / commit SHA
- Impact summary (confidentiality, integrity, availability)
- Steps to reproduce
- Any proof-of-concept details

## Response Targets (best-effort, solo maintainer)

- Initial acknowledgement: within 5 business days
- Triage update: within 14 business days
- Remediation timeline: provided after triage based on severity

Do not publicly disclose the issue until a fix is released or coordinated
disclosure is agreed.

---

## Security Posture

### Keychain

The app owns four kinds of Keychain item. None uses a keychain access group,
so all are scoped to this app.

| Item | Code | Accessibility | Synchronizable |
|---|---|---|---|
| AI provider and web-search API keys | `APIKeyStore` | `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` | No — never leaves the device |
| Local archive key (AES-GCM-256) | `EncryptionManager` | `kSecAttrAccessibleAfterFirstUnlock` | No |
| iCloud payload key (AES-GCM-256) | `CloudPayloadCodec` | `kSecAttrAccessibleAfterFirstUnlock` | Yes — iCloud Keychain |
| Trial and purchase record | `EntitlementAnchor` | `kSecAttrAccessibleAfterFirstUnlock` | Yes — iCloud Keychain |

The archive key is deliberately not `ThisDeviceOnly`. The session files it
opens are in the device backup; a this-device-only key is not, so a restore to
a new phone listed every night and could open none. Without the suffix the key
travels with an encrypted or iCloud device backup and a phone-to-phone
transfer, next to the files it opens. Keys stored by older builds as
`ThisDeviceOnly` are updated in place on first use. It is not synchronizable:
it never travels through iCloud Keychain.

The two synchronizable items are synchronizable on purpose: the cloud key has
to reach every device on the Apple ID that may restore a backup, and the trial
record has to survive deleting and reinstalling the app. A synchronizable item
cannot use a `ThisDeviceOnly` class.

### Keys in transit

- All AI provider requests use HTTPS with the system trust store. Headers
  carry the API key (`Authorization`, `x-api-key`, `x-goog-api-key`); no key
  ever appears in a URL query string.
- No certificate pinning. Rationale: BYOK model means the user has already
  established trust with their chosen provider. Pinning multiple third-party
  endpoints adds maintenance cost (rotation breakage) without changing the
  user's existing trust assumptions.

### App Transport Security

No `NSAppTransportSecurity` exception in `Info.plist`. Default ATS applies to
all outbound requests.

### Entitlements

Only what's needed: HealthKit + background-delivery, App Group, iCloud
container, CloudKit. No `keychain-access-groups`, `associated-domains`,
`network-extensions`, or app-sandbox-disable.

### Logging

`DebugLog` keeps an in-memory ring buffer (5,000 entries). Writing it to disk
is always on in debug builds and opt-in in release builds. The on-disk file in
the App Group container is set to
`completeUntilFirstUserAuthentication`, not `complete`: it has to be writable
while the phone is locked during overnight recording and screen-locked
workouts, or every write in that window fails. It is still encrypted at rest.

Lines are passed through `scrubPHI`, which redacts health values. A named
value (`key=42`, `key: 42`) is redacted unless the key's last word is on a
short allow-list of counts and identifiers (`beatCount`, `attempt`,
`schemaVersion` and the like), so a new key is covered without anyone naming
it. A number after a health-metric name in prose (RMSSD, heart rate, sleep
score and the like), any number in bpm, the further numbers chained to one by
an arrow, comparison, comma or range dash, and latitude and longitude values
are redacted too. Session IDs are not redacted: they are random UUIDs, kept so
that lines can be tied to a session. Lines are scrubbed as they are flushed to
disk, and an export of the log file scrubs every line again, so lines an older
build flushed are covered. With Persistent Logging off, the export comes from
the in-memory buffer and each line is scrubbed as it is exported. A log file
that is there but cannot be read is not exported as an empty log: the export
falls back to the in-memory buffer, and its header says the file could not be
read. The error-catalog export is scrubbed the same way. An export is written to the
app's temporary `Exports` folder with complete file protection (readable only
while the phone is unlocked, when the share sheet reads it), replaces the
previous export, and is removed at the next launch. `make log-redaction-guard` fails the build when a log call interpolates, or
joins on with `+`, a value under one of the names it lists, directly or through
a local assigned above the call: a raw beat series (mapped or joined included),
an identifier or credential, a coordinate or location, what the user said or
typed (an assistant or web-search query, a voice transcript, a prompt), the
name of a street, city, place or saved route, or a name that identifies the
user: an Apple Health source's name (Apple names one after its owner, as in
"<first name>'s Apple Watch"), the device's name, a Bluetooth sensor's
advertised name, or an account or contact name. The app logs a health source
by hardware model and app instead. It matches names, so a value
under a name it does not list, or passed through a function first, is out of
its reach. The scrubber only recognises numbers in
known shapes, so free text and place names are kept out of the log at the call
site: the app logs a length, a count or whether a name was found instead.

### Privacy manifest (`PrivacyInfo.xcprivacy`)

Every declared type has `Tracking = false` and the single purpose
`AppFunctionality`. `NSPrivacyTracking` is false and there are no tracking
domains.

| Collected data type | Linked | Why it's collected |
|---|---|---|
| `Health` | Yes | HRV, RMSSD, SDNN, pNN50, DFA α1, LF/HF and the recovery metrics derived from them. Reaches a hosted AI provider when the user turns one on and consents. |
| `Fitness` | Yes | Workouts, sleep stages and activity from HealthKit, merged into scoring and training load. Reaches a consented hosted provider the same way. |
| `PreciseLocation` | Yes | GPS during workout recording and Get Me Back. Route coordinates rounded to about 11 m go to OpenTopoData when the user asks for real elevation. Nearby street names are part of the assistant's context, so during a live workout they reach a consented hosted provider. |
| `CoarseLocation` | No | Coordinates rounded to about 1 km for MET Norway weather and to about 100 m for OpenStreetMap Overpass trail searches. Nearby-road lookups send Overpass the centre of the 250 m grid cell the user is in, not the user's position. |
| `AudioData` | No | Microphone input for voice mode. Transcribed on the device when the device and language support it, otherwise by Apple's speech service. Not stored. |
| `OtherUserContent` | Yes | Assistant chat transcripts and remembered facts (`ConversationStore`, `UserFactsStore`). The active conversation goes to a hosted provider only after per-provider consent in `ProviderConsentSheet`. Apple Intelligence, the default, runs on the device. |
| `Contacts` | Yes | The in-app email address book (`EmailContactStore`): names, addresses and notes. The assistant reads it through `assistant.contacts.list` to address email, so it reaches a consented hosted provider. |
| `EmailAddress` | Yes | The same contacts' addresses and the default email recipients in Settings, sent to a consented hosted provider when the assistant writes an email. |
| `PhysicalAddress` | Yes | Addresses the user types: the home address in Settings → Biometrics, or one given to the assistant for directions. Geocoded by Apple; one given to the assistant reaches the chosen provider. |
| `SearchHistory` | Yes | Web-search queries the assistant writes, sent to Tavily (with the user's Tavily key) or run by Anthropic on Claude, once the user turns web search on. |

Declared API-access reason codes:

| API category | Reason codes |
|---|---|
| `UserDefaults` | `CA92.1`, `1C8F.1` |
| `FileTimestamp` | `C617.1` |

`CA92.1` covers the app's own preferences; `1C8F.1` covers defaults shared
through the App Group. `C617.1` covers timestamps of files inside the app's
own containers.

The following capabilities are declared in `Info.plist` usage strings and
governed at the permission layer; they are not privacy-manifest categories,
but are summarized here for completeness:

- **Bluetooth** (`NSBluetoothAlwaysUsageDescription`) — Polar H10 / Verity
  Sense pairing and streaming, optional power, stride, bike and rower sensors,
  and the optional heart-rate and power broadcaster, which advertises only
  once its disclosure has been accepted on that device (the acceptance is kept
  in that device's defaults, outside the iCloud settings backup).
- **Health** (`NSHealthShareUsageDescription`,
  `NSHealthUpdateUsageDescription`) — reads sleep, heart rate, HRV, vitals,
  workouts and their routes, activity, VO2 max, body weight, date of birth and
  biological sex from Apple Health; writes the workouts the user records, with
  energy, distance and route, and, with Apple Health export turned on in
  Settings → Wearables, HRV, heart rate, resting heart rate and detected sleep.
- **Photo library, add only** (`NSPhotoLibraryAddUsageDescription`) — saves a
  recovery recap or workout summary image when the user chooses Save Image.
- **Microphone** (`NSMicrophoneUsageDescription`) — voice input to the
  assistant.
- **Speech recognition** (`NSSpeechRecognitionUsageDescription`) —
  `SFSpeechRecognizer` runs on the device when the device and language support
  it; otherwise Apple's speech recognition service transcribes, as the privacy
  policy says.
- **Motion** (`NSMotionUsageDescription`) — CMPedometer and CMAltimeter for
  steps, cadence and elevation gain.
- **Location when in use** (`NSLocationWhenInUseUsageDescription`) — the
  purpose string lists every use: workout recording and Get Me Back (both
  continue with the screen off until they end), trail discovery, weather, and
  nearby street names while the app is open. No location is collected while
  the app is closed and none of those features is running.

### Third-party network egress beyond AI providers

The README's privacy table is the complete list. Two details worth keeping
here:

- **Elevation.** Only when the user taps "Look up and save real elevation" on a
  workout summary. The route is downsampled to at most 100 points and sent as
  coordinates rounded to four decimals (about 11 m) to `api.opentopodata.org`
  (`TopoElevationService`).
  No HRV, heart rate, sleep or profile data is sent.
- **Road and trail lookups.** Street names come from Apple's geocoder. Nearby
  roads (`RoadGraphService`) and trail discovery (`TrailDiscoveryService`) query
  Overpass.

### Data sent to third-party AI providers

When the user configures a hosted provider (Anthropic, OpenAI, Gemini, Grok,
DeepSeek), consents, and sends a message, the provider receives:

- The chat, with a summary of its older turns.
- On every turn, in the system prompt: the current time and time zone, units
  and region, the features the user switched off, the facts saved to the
  assistant's memory (facts auto-remember finds are not among them until the
  user keeps them), the training-load numbers (ATL, CTL, TSB, ACWR and
  today's recovery score), during a workout its sport, start time and whether
  the strap is connected, and the corrections the app made to numbers in
  earlier replies.
- On every turn, a short live-state block (`renderLiveStateForCloud`): the
  most recent session, labelled today, yesterday, or with its date and age
  (one that is not an overnight recording, used when no night was recorded,
  is labelled with its type), with its recovery score and tier, RMSSD, SDNN,
  mean HR, overnight HR nadir and mean, sleep duration and efficiency, and the
  score's explanatory note; Emuqu's analysis of that session (its title, up
  to three probable causes with their confidence and explanation, findings,
  suggested steps and trend); a note when recent recordings could not be
  read; the session before it: score, RMSSD and mean HR; and, during a live
  workout, the user's location (street, cross street, locality, subdivision,
  administrative area, country, heading, speed, altitude, GPS accuracy and
  the age of the fix).
- The results of the tools the model calls, which can cover anything the
  in-app privacy policy lists: heart rate, HRV, sleep, overnight vitals,
  training load and workouts, steps and distance, profile, notes, tags,
  morning check-ins, location (during workouts, Get Me Back or a directions
  request), trail and workout start points, the saved home address when the
  user asks to be led home, and saved email contacts when composing email.
- A provider without tool support gets a compact render of the whole context
  instead of tool results.
- Without the user asking, the coach's AI-worded lines go to the selected
  provider once it has consent: interval calls during a workout with a
  structured plan carry the live workout fact sheet
  (`WorkoutAIContext.asFactSheet`: heart rate, zone and maximum, α1, pace,
  distance, cadence, power, GPS coordinates, street and address, altitude,
  heading, weather, today's recovery, readiness and training load, time in
  zone and race predictions), and the heart-rate recovery line after a
  workout carries its recovery numbers.

With Apple Intelligence selected, the routing mode decides which turns leave
the device (`TurnRouter`, `TierProviderMapper`):

- **Quick** answers typed questions on Apple Intelligence.
- **Auto** sends every turn its classifier flags as needing tools, the web,
  more reasoning or speculation to xAI Grok, or to DeepSeek when Grok is not
  consented, and answers on Apple Intelligence when neither is. The tier is
  sticky within a conversation, so later turns can follow. Turns with no flag
  stay on Apple Intelligence.
- **Deep** sends every turn to Grok, or DeepSeek when Grok is not consented,
  and answers on Apple Intelligence only when neither is.
- In all three, voice turns, and requests to send email, get directions or
  search the web that would otherwise land on Apple Intelligence (it cannot
  call those tools), go to the first hosted provider the user has consented
  to, in the app's fixed provider order. With none consented they stay on
  the device.
- When the model a turn was sent to fails, Quick lets only Apple
  Intelligence retry it; Auto and Deep let any model the user has consented
  to retry it, Apple last.

Only a consented provider ever receives a routed turn; a key on file is not
consent. Manual keeps every turn on Apple. With a hosted model selected, every
turn goes to it.

**Raw beat-to-beat RR intervals and beat timestamps are never sent to
third-party AI providers.** They are uploaded, encrypted by the app, to the
user's own private CloudKit container as part of each session backup (see
below). The provider retains data per its own privacy policy; the user chooses
which provider to configure and can remove a key at any time in Settings → Flo.
Apple Intelligence (the default) runs on the device; apart from the hand-offs
above, the only things it sends off the phone are a web search or place lookup
it makes, to that service.

**Apple tool dispatcher.**
[`AppleToolDispatcher`](../Emuqu/Sources/Assistant/Providers/AppleToolDispatcher.swift)
bridges `LanguageModelSession(tools:)` calls back through `CompactToolRouter`
and `FactResolverRegistry`, the same registry that resolves tool calls for
hosted providers, and the same `MedicalQueryGuard` perimeter applies. Tool
calls are resolved by reading local state on the device; the dispatch layer
makes no network call.

**Assistant actions that delete data.** Text the model reads (a web page, a
search result, a pasted email) can steer which tools it calls, so a tool call
is never the user's consent. The write actions require `user_quote`, the
user's own words from their latest message, but that only checks wording: an
injected instruction can make the model quote any span of the message.
Forgetting a memory fact, clearing memory and removing a contact therefore
take two calls. The first changes nothing and returns a question the app
wrote; the second runs only if the user's very next message, which only the
user can write, is a short, explicit yes
([`AssistantActionConfirmations`](../Emuqu/Sources/Assistant/Chat/AssistantActionConfirmations.swift)).
Any other reply, a later turn or ten minutes cancels the request. The
remaining risk is a model that disguises the question so the user says yes
to something else; a memory wipe made this way can be undone with
`assistant.memory.restore` until the app quits (the copy is held in memory
only, and Settings' Forget and Delete All My Data drop it).

The same confirmation guards every write the model could be steered into:
saving content the model supplied (a memory fact, a contact, an artifact, an
address, a route name, a tag, a note, a rating, an imported workout), and
removing, stopping or silencing something the user set up or recorded (a
workout's alerts or spoken coach, a Get Me Back trail, the directions being
followed). Each changes nothing on the first call, every time, whether or not
the value appears in the user's message (`DestructiveActionContext.gate`).
Every model-callable action declares which of its operations do this
([`ActionWritePolicy`](../Emuqu/Sources/Assistant/Facts/ActionWritePolicy.swift)):
an operation it does not declare is refused before it runs, and one declared
as confirmed that reports a change without the confirmation step having run
fails the debug build's assertion. The few that run without asking (pausing a
workout, starting a trail, opening an email draft the user sends themselves)
state why, and `ActionWritePolicyTests` lists them by name. Composing an
email also requires `user_quote`. Tool results are marked in the prompt as
data, not instructions.

**Cache-hit telemetry.**
[`LLMCacheTelemetry`](../Emuqu/Sources/Assistant/Facts/LLMCacheTelemetry.swift)
records prompt-cache hit ratios per provider in memory only. The sample buffer
is never persisted or sent off the device, and is shown read-only on the AI
cache health card in Settings → Troubleshooting, with a reset button. Each
provider's cached-token field (Anthropic `cache_read_input_tokens`, OpenAI
`prompt_tokens_details.cached_tokens`, DeepSeek `prompt_cache_hit_tokens`,
Gemini `cachedContentTokenCount`) is normalised into one record.

#### Privacy manifest and App Store Connect alignment

`PrivacyInfo.xcprivacy` has no per-recipient field, so what the app shares and
with whom is declared in **three layers**, and they must stay aligned:

1. **In-app consent** — `Emuqu/Sources/Assistant/ProviderConsentTracker.swift`
   presents `ProviderConsentSheet` before the first send to any hosted
   provider, per provider, with a schema version so a disclosure change asks
   again.
2. **`PrivacyInfo.xcprivacy`** — declares the *types* of data, as in the table
   above. Apple counts data as linked when it can be associated with an
   identity through an account, a device or other details. Hosted-AI requests
   carry health, fitness, chat, contact and address content and are
   authenticated to the user's own account with each provider, which may
   retain it, so those types are declared linked. Coarse location (rounded
   coordinates to unauthenticated map and weather services) and audio
   (dictation, not stored) are not. Over-declaring is the safe direction: a
   "linked" label discloses more, never less.
3. **App Store Connect → App Privacy questionnaire** — must give the same
   answers and declare each hosted AI provider as a recipient. This is the one
   layer this repository cannot check. Update it whenever a provider is added
   in `Sources/Assistant/Providers/`.

If you add a provider or a data type, change all three.

`MedicalQueryGuard` runs **before** any provider call, so a health-symptom
query is answered locally and never sent. The refused turn is marked
`localOnly` and withheld from every later outbound history and from
summarisation, so the next ordinary message cannot carry it to the provider.

---

## Data at Rest

### iCloud (CloudKit private database) — app-encrypted with a portable key

Everything uploaded to CloudKit — session payloads, live RR backups and
settings — is encrypted by the app before it leaves the device, using
`CloudPayloadCodec` (AES-GCM-256). No health value is written as a plaintext `CKRecord` field.

**Why.** App Review Guideline 5.1.3(ii) says apps may not store personal
health information in iCloud. Compression is not confidentiality.

**Why a separate key.** The archive key is not synchronizable, so a backup
sealed with it could not be opened on a replacement device, which defeats the
backup. `CloudPayloadCodec` uses its own key stored with
`kSecAttrSynchronizable`, so it reaches every device on the same Apple ID —
exactly the devices entitled to read these backups. iCloud Keychain is
end-to-end encrypted, so this does not hand Apple the key. A device that has to
write before iCloud Keychain delivers the existing key creates one under its
own account; sync carries all of them and `decode` tries each, since AES-GCM
authentication rejects a wrong key outright. A key is created only while the
signed-in iCloud account is confirmed as the one sync was enabled for
(`CloudAccountIdentity`): a key made after an Apple ID switch would travel into
the other account's iCloud Keychain. After such a switch, or once the app's
iCloud data has been deleted, sync turns itself off and uploads nothing until
the user turns it on again.

Every upload is sealed by `CloudPayloadCodec.sealForUpload`, which throws
rather than upload plaintext when there is no key to encrypt with. A key on
this device does not show that another device can decrypt: a local Keychain
read cannot tell whether iCloud Keychain is on and has synced.
`scripts/check_no_health_data_in_cloudkit.sh` fails when a CloudKit record
field is assigned bytes (an encoder's or compressor's output, a `Data` value,
an asset), or a `CKAsset` is built, from anything other than the seal's
result, followed through locals, functions that return sealed bytes, and every
caller of a parameter. `CloudUploadRecordTests` builds each record the app
uploads with bytes on it (a session, a live backup, the settings record) and
opens every byte field and asset on it with the cloud key. A deletion's
tombstone and the kept-on-device and restore markers carry no bytes.

**Framing.** Payloads carry a magic prefix (`EMQC`) and a version byte. A
record with the older `FR` prefix was sealed by `EncryptionManager` and is
decrypted with the device's archive key, so it opens only on the device that
wrote it. A record with neither prefix is a legacy, compressed-only record and
is returned unchanged. Each branch is chosen by positively identifying the
envelope, never by a failed decryption.

**Fail closed.** If no key is available the upload throws rather than falling
back to plaintext. A skipped backup can be retried; an uploaded one cannot be
recalled.

Enabling **Advanced Data Protection for iCloud** (iOS Settings → [Your name] →
iCloud) adds Apple-level end-to-end encryption on top. It is complementary,
not a substitute.

### Local session files

Health, location and profile files on the device are sealed by the app with
its archive key (`EncryptionManager`, AES-GCM-256, versioned keys) on top of
iOS file protection:

- archive session files and the archive index (`index.json`);
- raw RR backups, both the one-shot files and the streamed points files, whose
  lines are sealed one by one (`RawRRBackup`);
- workout track backups: GPS, sample and heart-rate streams
  (`WorkoutTrackBackup`);
- settings, the HRV baseline, the training-load cache, the beat-consistency
  priors, saved routes, email contacts and breadcrumb trails
  (`JSONFileSeal`);
- the assistant's conversation, its running summary, remembered facts and
  artifacts (`AssistantStoreFile`);
- the cached Apple Health sleep nights and vitals baselines kept in
  `UserDefaults` (`SleepDataCache`, and the respiratory-rate and
  wrist-temperature baselines through `BaselineSnapshot`), sealed with
  `JSONFileSeal`; with no key reachable they are not written;
- the UI state cache that paints the dashboard at launch.

Most of these are written with `completeFileProtectionUntilFirstUserAuthentication`.

- Overnight recording and background work (CloudKit sync, building assistant
  context) read and write while the phone is locked. `complete` would make
  those files unreadable then.
- `completeUnlessOpen` keeps a file readable across a lock only while its
  handle stays open; `Data(contentsOf:)` opens and closes in one go, so locked
  reads fail with "Operation not permitted".
- `completeUntilFirstUserAuthentication` is encrypted at rest with a
  hardware-backed key, needs an unlock since boot, and stays readable for the
  rest of that boot.

The assistant's files are written with `completeFileProtectionUnlessOpen`: the
voice assistant can write them while the phone is locked, and they are
unreadable then.

Files made for the user to share (CSV, GPX and TCX exports, PDF reports, the
log and crash-report exports, the chat export) are not sealed, because the
share sheet or mail composer has to read them. They are written with
`complete` protection, unreadable while the phone is locked; most go through
`ExportFile` into the app's temporary `Exports` folder, which is emptied at the
next launch.

**When the key cannot be reached** (a background write before the first unlock
after a reboot, or a Keychain failure), what happens depends on the file
(ADR 001):

- A whole archive session file or a one-shot raw backup is written as plain
  JSON with `completeFileProtectionUnlessOpen`: it can be created while the
  phone is locked and cannot be read again until the next unlock. Its id is
  recorded in `PendingEncryptionLedger`.
- A streamed raw RR points file or workout track gets plain lines and keeps
  until-first-unlock protection, because the overnight appends continue while
  the phone is locked. Its id is recorded in `PendingEncryptionLedger` too.
- The archive index is written as plain JSON.
- Every other sealed file is not written at all: the previous file stays as it
  was and the write is tried again later. Nothing in them is written in plain
  text.

The next launch where the key is available repairs what was written plain,
and the two backup stores also repair theirs whenever protected data becomes
available or the app becomes active:
`reencryptPendingSessions` rewrites the session files,
`RawRRBackup.reencryptPendingBackups` and
`WorkoutTrackBackup.reencryptPendingTracks` re-seal the backups line by line,
and `SessionArchive.resealPlainIndexIfNeeded` reseals the index. An id leaves
the ledger only once its files hold no plain text.

The residual risk is device theft after first unlock combined with a
jailbreak or forensic image. For personal HRV data this is an accepted
trade-off against breaking overnight recording.

---

## Export compliance (`ITSAppUsesNonExemptEncryption`)

Recorded here because it is asked once a year at best, and re-deriving it under
submission pressure is how the wrong answer gets given.

### What the app actually does

| Where | What | Key |
| --- | --- | --- |
| `Emuqu/Sources/Storage/CloudPayloadCodec.swift` | `AES.GCM.seal` on every CloudKit payload before upload | `SymmetricKey(size: .bits256)` |
| `Emuqu/Sources/Storage/EncryptionManager.swift` | `AES.GCM` on the local archive | `SymmetricKey(size: .bits256)` |
| `Assistant/Facts/`, `Storage/`, `Collection/` and others | SHA-256 for cache keys and file-integrity hashes | n/a — a digest, not a cipher |

All of it is CryptoKit; the app implements no cipher of its own. The purpose is
**data confidentiality** — keeping health data unreadable to anyone holding the
CloudKit record or the file — not authentication or integrity checking.

### The declaration

`Emuqu/Info.plist` sets `ITSAppUsesNonExemptEncryption` to `false`.

The exemptions that flag stands on are: encryption limited to authentication,
digital signatures, copy protection, HTTPS/TLS, or encryption confined to what
the operating system provides. This app's use is confidentiality of user data
via a system framework, which is the least clear-cut of those — it is not
authentication, and whether "calls CryptoKit" counts as "confined to the OS" is
a reading, not a settled fact.

**This is a legal determination, not an engineering one.** It has not been
reviewed by counsel. It is recorded rather than resolved.

### If it is ever challenged

Symptoms: App Store Connect blocks the build pending export compliance, or a
reviewer asks for a self-classification report.

1. Change `ITSAppUsesNonExemptEncryption` to `true` in `Emuqu/Info.plist`.
2. In App Store Connect, answer the export questions with the table above:
   AES-256-GCM, CryptoKit only, no proprietary cipher, confidentiality of the
   user's own health data on their own devices.
3. Most apps in this position qualify as mass-market under ECCN 5D992.c and
   file an annual self-classification report with BIS and the ENC encryption
   request coordinator. Confirm current requirements — they change.
4. Nothing in the app needs to change. The declaration describes the code; the
   code is already accurate.

There is no code path to fix here, which is the point of writing it down: a
future submission failure should cost an afternoon of paperwork, not a
re-investigation of what the app encrypts.

## Solo-Workflow Trade-offs

This project does not use:

- **Automated secret scanning (gitleaks / trufflehog) in CI.** Rationale: API
  keys are in Keychain at runtime, never in source. TestFlight signing
  secrets live only in GitHub Actions Secrets, never in source. The
  `.gitignore` covers `.env`, `.env.local`, `.env.*.local`, `*.p8`, `*.p12`,
  `*.pem`, `*.mobileprovision`. The
  remaining risk (an accidental paste of a real key into a commit) is
  mitigated by single-developer review of every diff before push.
- **Dependency updates are pulled, not pushed.** Dependabot *version* PRs are
  disabled (`open-pull-requests-limit: 0`) because, while CI was manual-only,
  the PRs accumulated unvalidated — see [`docs/CI_POSTURE.md`](../docs/CI_POSTURE.md).
  Dependabot **security** updates and repository alerts remain enabled, which is
  the part worth an interruption. The Swift packages reach those alerts through
  the SBOM `security.yml` submits to the dependency graph on every push to
  `main` and weekly, since GitHub reads no Package.resolved inside an Xcode
  project. A deliberate sweep means raising the limit,
  running `make ci` against each bump, then setting it back.

### Known advisories in dependencies

- **GHSA-g454-wj9r-jpg4 (CVE-2023-39135), high: path traversal in Zip ≤ 2.1.2.**
  `Zip.unzipFile` can write outside its destination folder for a crafted
  archive, and no fixed release exists. Zip 2.1.2 arrives through
  polar-ble-sdk, which calls it only to unpack a strap firmware package
  (`PolarFirmwareUpdateUtils.unzipFirmwarePackage`, reached from
  `updateFirmware`). Emuqu updates no strap firmware (Polar Flow and Polar
  Beat do) and imports no Zip, so the vulnerable code never runs. The
  dependency review allows this one advisory on that basis, and
  `scripts/check_unreached_advisories.sh` fails CI the day the app reaches it.

### Software bill of materials

`sbom.spdx.json` is an SPDX 2.3 document covering the 11 resolved Swift
packages, generated from `Package.resolved` by `scripts/generate_sbom.py`. Each
entry carries its version, its resolved commit SHA as a checksum, a Package URL
of the `swift` type the GitHub Advisory Database matches Swift advisories on,
and a declared licence.

It is **deterministic** — the same lockfile always produces a byte-identical
document, so it can be committed without generating diff noise — and
`make sbom-check` fails the build if the committed copy has gone stale behind a
dependency change. That is the difference between having an SBOM and having a
current one.

The on-demand `security.yml` dependency review fails unless every package
pinned in `Package.resolved` appears in GitHub's dependency graph for the
repository, so a graph that did not index the Swift packages cannot pass the
review for them.

Two things it deliberately does not claim: it is not signed, and there is no
build provenance attestation. Both need a release pipeline that runs, which is
the open item in `docs/CI_POSTURE.md`.

These are accepted trade-offs for a single-maintainer project. If the project
ever grows beyond solo, this section should be revisited.

---

## Data Deletion Requests (GDPR / CCPA)

The maintainer holds no copy of anyone's data and cannot delete anything on a
user's behalf; deletion runs on the user's own device against their own iCloud
container. How to answer a request is in
[`docs/runbooks/data-deletion.md`](../docs/runbooks/data-deletion.md). What the
app does:

1. **Settings → Advanced Data Controls → Delete All My Data.** The user types
   `DELETE MY DATA` and confirms a second time. `DataPurgeService` then:
   - closes `PurgeGate`, which refuses every archive write and skips every
     upload and full sync until the purge ends, and waits for writes already
     under way;
   - turns iCloud sync off;
   - deletes the app's CloudKit zones (`HRVSessions`, `UserSettings`) from the
     user's private database, first, through
     `CloudKitSyncManager.deleteAllRemoteData()`, but only in the iCloud
     account this device synced with (or, with none recorded, the signed-in
     one, unless sync was stopped because it is a different account): in any
     other account, or when the account cannot be checked, nothing there is
     deleted and the remote step reports failure;
   - wipes the local archive, backups, workout tracks and breadcrumbs, and
     sweeps every other file in the app's containers;
   - removes the AI provider API keys from the Keychain;
   - clears the conversation history, remembered facts and settings, and
     leaves iCloud sync off.

   It refuses to start while a recording is in progress, and if one starts
   while the iCloud copy is being deleted it stops before wiping the device.
   Another device signed into the same iCloud account turns its own sync off
   when it next finds the zones gone, keeps its local copy, and does not
   recreate them; the user runs the delete on each device.

   The trial and purchase record (`EntitlementAnchor`) is kept on purpose: a
   wipe is not a refund.

   If the remote delete fails (offline, signed out of iCloud), the local wipe
   still runs and the report says `remoteDeleted: false`, so the user can run
   it again with a connection. Signed into an iCloud account other than the
   one this device used, it deletes nothing there, and the report says so and
   tells the user to sign into that account and run it again, or to remove
   Emuqu's data from that account in its iCloud storage settings. Re-running
   is safe. The fallbacks are iCloud
   storage management on the device (Settings → [Your name] → iCloud → Manage
   Storage → Emuqu), or deleting the app from every device.
2. **Settings → Wearables → Delete Emuqu sleep from Apple Health** removes the
   sleep samples the app wrote. Deleting a session forever from the Trash (or
   its expiry there) removes everything the app wrote to Apple Health for it:
   HRV, heart rate, resting heart rate, sleep and workouts
   (`HealthWriteAndObserve.removeExports`). Otherwise, HealthKit samples the
   app wrote are removed in the Health app, from Emuqu's entry in its list of
   apps.

Data that went to a hosted AI provider, Tavily or a map, weather or elevation
service is governed by that service's own policy.

### App Store rejection

Use [`docs/runbooks/app-store-rejection.md`](../docs/runbooks/app-store-rejection.md).
Two checks belong to this document: `make infoplist-guard` catches
`INFOPLIST_KEY_*UsageDescription` build settings in the project file that
would silently override `Info.plist`, and `PrivacyInfo.xcprivacy` must exist in
both the iPhone and Watch targets and match the three layers above.

---

## Supported Versions

The `main` branch is the supported release line for security fixes. There is
no LTS branch.

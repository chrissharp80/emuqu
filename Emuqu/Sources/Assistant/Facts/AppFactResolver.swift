import CoreLocation
import Foundation
import os
#if canImport(CoreMotion)
    import CoreMotion
#endif

// MARK: - AppFactResolver
//
// Composition root for every fact namespace. Instantiate with
// references to the app's data sources and the returned
// `FactResolverRegistry` answers any key from any surface. Queries
// fan out by first-token namespace (O(1)) then walk the namespace's
// declarative entry list.
//
// Adding a new namespace is one line in `build()`. Adding a new fact
// within a namespace is one new entry in its `entries` list.
//
// **Concurrency contract.**
// Fact resolution runs on the MainActor — `AssistantViewModel` is
// @MainActor, the chat tool-dispatch path stays on it, and the AI
// provider's tool_use callback hops back to main before invoking
// `resolveTool`.
//
// The tool path is ASYNC on the main actor.
// `FactResolverRegistry.resolveTool` / `resolveAsync` (and
// `CompactToolRouter.resolveTool`) are `@MainActor` + `async`. The
// ~226 in-memory/archive resolvers are synchronous
// closures (`FactResolveBody.sync`) and run inline on main.
// The handful of resolvers that genuinely
// wait on the outside world (Tavily search, HealthKit reads,
// Overpass/OSM fetches, CLGeocoder, cold GPS) are declared via
// `.fixedAsync` / `.actionAsync` (`FactResolveBody.awaitable`): their
// closures are `@MainActor` and SUSPEND the actor on
// `FactResolveTimeout.withTimeout(_:onDeadline:_:)` races — budgets and
// timeout fallbacks without a DispatchSemaphore main-thread park,
// which gets the app killed by the App Watchdog, mid-workout included.
//
// The synchronous `resolve(_:)` walk still exists for composite bodies,
// which read their children through it. On the async tool path a
// composite's declared dependencies are awaited first and served from
// `FactResolverRegistry.withPrefetchedChildren`, so async children
// (sleep, vitals, profile reads) arrive with real values. If the sync
// walk ever lands on an undeclared async-only entry it returns
// `FactEntry.syncPathUnavailable(key:)` (an `.internalError` missing
// envelope) — it never blocks and never traps. The registry, every
// namespace (`FactNamespaceResolver`) and every resolver closure are
// `@MainActor`, so a call from off the main actor does not compile.
//
// **Archive reads.** Fact resolvers read sessions through
// `archive.retrieveLightweight(_:)` — the same
// session decode minus the rrSeries Codable round-trip (~45× faster
// per session). Fact resolvers compute over `analysisResult`,
// `vitalsSnapshot`, `workoutMetadata`, etc.; none of which need the
// raw beat-stream. A "what were my last 10 workouts" query drops
// from 50ms+ resolve time to <1ms.
/// Shared period vocabulary for every namespace that takes a `$period`
/// parameter. Every caller parses here, so a tool description promising
/// "7d / 30d / this_week" holds for every namespace rather than one
/// parser silently returning an empty list for a token it doesn't know.
///
/// Accepted vocabulary (case-insensitive, leading "last_" optional):
///   • numeric: 7d, 14d, 30d, 60d, 90d, 180d, 365d
///   • named: today, yesterday, this_week, last_week, last_2_weeks,
///             last_month, last_quarter, last_year, all_time
///   • dated (`PeriodParser+Explicit.swift`): YYYY-MM (a month), YYYY
///             (a year), YYYY-MM-DD (a day), YYYY-MM-DD..YYYY-MM-DD (days
///             inclusive), since_YYYY-MM-DD
///
/// `cutoff(for:)` returns only the start of the period; entries on or
/// after it are "in period". today / yesterday / this_week anchor on
/// calendar days (this_week = the start of the current week, using the
/// locale's first weekday); every other token is a rolling window back
/// from now. A start alone can't express a period that ends in the past,
/// so `interval(for:)` adds the end: yesterday ends at today's start and
/// last_week is the previous calendar week, and a dated form ends after
/// its last day. Fact filters use `interval(for:)`; `cutoff(for:)` is the
/// same interval's start.
enum PeriodParser {
    /// Fast-path first: a single- or double-digit number of days that
    /// the named cases below don't catch (e.g. "2d", "3_days",
    /// "last_4d"). Without it, the AI's "what was my RMSSD the
    /// last 2 nights" question goes through `hrv.recent(2d)` →
    /// PeriodParser returns nil → resolver returns `.missing` → AI
    /// tells the user "I don't have the RMSSD numbers for the last
    /// two days right now".
    static func cutoff(for raw: String, now: Date) -> Date? {
        let cal = Calendar.current
        let key = raw.lowercased().trimmingCharacters(in: .whitespaces)
        if let explicit = explicitInterval(key, now: now) { return explicit.start }
        if let days = Self.numericDayWindow(key) {
            return cal.date(byAdding: .day, value: -days, to: now)
        }
        switch key {
        case "today": return cal.startOfDay(for: now)
        case "yesterday": return cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: now))
        case "this_week": return cal.dateInterval(of: .weekOfYear, for: now)?.start
        case "all_time", "all": return .distantPast
        default:
            guard let days = Self.namedDayWindows[key] else { return nil }
            return cal.date(byAdding: .day, value: -days, to: now)
        }
    }

    /// Named period aliases → how many days back they reach.
    private static let namedDayWindows: [String: Int] = [
        "last_week": 7, "week": 7, "last_7d": 7, "7d": 7, "last_7_days": 7, "7_days": 7,
        "last_14d": 14, "14d": 14, "last_2_weeks": 14, "2_weeks": 14,
        "last_30d": 30, "30d": 30, "last_month": 30, "month": 30,
        "last_60d": 60, "60d": 60,
        "last_90d": 90, "90d": 90, "last_quarter": 90, "quarter": 90,
        "last_180d": 180, "180d": 180,
        "last_365d": 365, "365d": 365, "last_year": 365, "year": 365
    ]

    /// Start and end of the period. Same vocabulary as `cutoff(for:)`;
    /// the end is `now` except for `yesterday` (ends at the start of
    /// today), `last_week` (the previous calendar week, so it never
    /// overlaps `this_week`) and the dated forms (end after their last day).
    static func interval(for raw: String, now: Date) -> DateInterval? {
        let cal = Calendar.current
        let key = raw.lowercased().trimmingCharacters(in: .whitespaces)
        if let explicit = explicitInterval(key, now: now) { return explicit }
        switch key {
        case "yesterday":
            let today = cal.startOfDay(for: now)
            guard let start = cal.date(byAdding: .day, value: -1, to: today) else { return nil }
            return DateInterval(start: start, end: today)
        case "last_week":
            guard let thisWeek = cal.dateInterval(of: .weekOfYear, for: now),
                  let start = cal.date(byAdding: .weekOfYear, value: -1, to: thisWeek.start)
            else { return nil }
            return DateInterval(start: start, end: thisWeek.start)
        default:
            guard let start = cutoff(for: raw, now: now), start <= now else { return nil }
            return DateInterval(start: start, end: now)
        }
    }

    /// The answer for a period string this parser does not know, or nil
    /// when it parses back from `now`: an invalid argument, not a period
    /// without data.
    static func invalidPeriod(_ raw: String, now: Date) -> FactValue? {
        interval(for: raw, now: now) == nil ? unknownPeriod(raw) : nil
    }

    /// The invalid-argument answer for a period that did not parse, listing
    /// the accepted vocabulary.
    static func unknownPeriod(_ raw: String) -> FactValue {
        .missing(
            reason: .invalidParameter,
            detail: "unknown period '\(raw)' — accepts 7d/14d/30d/60d/90d/180d/365d, last_week/this_week, last_month, last_quarter, last_year, all_time, "
                + "or dates: 2026-02 (a month), 2026 (a year), 2026-02-20 (a day), 2026-02-01..2026-02-28 (days inclusive), since_2026-02-01"
        )
    }

    /// Extract N from any of these shapes — `Nd`, `last_Nd`, `N_days`,
    /// `last_N_days`. Returns nil when the token doesn't match. It runs
    /// before the named lookup in `cutoff(for:)`, so `7d` / `30d` etc.
    /// resolve here; the named table only adds the word aliases
    /// (last_week, last_month, …).
    private static func numericDayWindow(_ key: String) -> Int? {
        let trimmed = key.replacingOccurrences(of: "last_", with: "")
        let candidates = [trimmed,
                          trimmed.replacingOccurrences(of: "_days", with: "d"),
                          trimmed.replacingOccurrences(of: "_day", with: "d")]
        for c in candidates where c.hasSuffix("d") {
            let digits = c.dropLast()
            if let n = Int(digits), (1 ... 365).contains(n) {
                return n
            }
        }
        return nil
    }
}

@MainActor
enum AppFactResolverFactory {
    /// Build a fully-populated registry from the archive, the settings and the
    /// services the caller hands in. Fact code reads those and never the
    /// container.
    ///
    /// Composites go LAST so their dependencies (every atomic namespace) are
    /// already registered. Composite resolvers call back into the registry to
    /// fetch children, so the ordering is a correctness requirement: the
    /// registry has to hold every namespace a composite touches before
    /// `resolve()` runs.
    ///
    /// The registry answers the provider `services` was built for
    /// (`FactServices.sharing`): every namespace is handed the archive and the
    /// settings shaped for it, so none can read what that provider may not be
    /// given.
    static func build(
        archive sessionArchive: SessionArchive,
        settings unshapedSettings: @escaping @Sendable () -> UserSettings,
        services: FactServices
    ) -> FactResolverRegistry {
        let sharing = services.sharing
        let archive = FactArchive(sessionArchive, sharing: sharing, settings: unshapedSettings)
        let settings: @Sendable () -> UserSettings = { HealthDataShaping.settings(unshapedSettings(), sharing: sharing) }
        let registry = FactResolverRegistry(sharing: sharing) { services.now }
        registerHealthNamespaces(on: registry, archive: archive, settings: settings, services: services)
        registerAppNamespaces(on: registry, archive: archive, settings: settings, services: services)
        registerTaskNamespaces(on: registry, archive: archive, services: services)
        registry.register(CompositesNamespace())
        return registry
    }

    /// What the coach can do and read across the app's other screens: the
    /// workout's controls, session edits, app tasks, app status and the
    /// night's beat consistency.
    private static func registerTaskNamespaces(on registry: FactResolverRegistry, archive: FactArchive, services: FactServices) {
        registry.register(WorkoutControlNamespace(services: services))
        registry.register(SessionEditNamespace(services: services))
        registry.register(AppTaskNamespace(services: services))
        registry.register(AppStatusNamespace(services: services))
        registry.register(BeatConsistencyNamespace(archive: archive, services: services))
    }

    /// The user's own recorded data: sessions, load, sleep, HRV, workouts.
    private static func registerHealthNamespaces(
        on registry: FactResolverRegistry,
        archive: FactArchive,
        settings: @escaping @Sendable () -> UserSettings,
        services: FactServices
    ) {
        let now: @Sendable () -> Date = { services.now }
        registry.register(UserProfileNamespace(services: services, settings: settings))
        registry.register(SessionNamespace(archive: archive, settings: settings, now: now))
        registry.register(WalksNamespace(archive: archive, settings: settings, now: now))
        registry.register(TrainingLoadNamespace(services: services, archive: archive, settings: settings))
        registry.register(HeatAcclimationNamespace(services: services))
        registry.register(SleepNamespace(services: services, archive: archive, settings: settings))
        registry.register(HRVNamespace(archive: archive, now: now))
        registry.register(VitalsNamespace(services: services, archive: archive))
        registry.register(RecoveryNamespace(archive: archive, settings: settings, trainingMetrics: { services.trainingMetrics.current }, now: now))
        registry.register(BaselineNamespace(services: services, archive: archive))
        registry.register(WorkoutNamespace(services: services, archive: archive))
        registry.register(WorkoutLiveNamespace(services: services, archive: archive))
        registry.register(WorkoutLiveCoachingNamespace(services: services))
        registry.register(HRVLiveNamespace(services: services))
        registry.register(HRRNamespace(archive: archive, settings: settings, now: now))
        registry.register(TagsNamespace(archive: archive, now: now))
        registry.register(StoredRecordNamespace(archive: archive, now: now))
        registry.register(DataQueryNamespace(archive: archive, settings: settings))
    }

    /// App state, device state, and the action-capable surfaces.
    private static func registerAppNamespaces(
        on registry: FactResolverRegistry,
        archive: FactArchive,
        settings: @escaping @Sendable () -> UserSettings,
        services: FactServices
    ) {
        registry.register(AppCapabilitiesNamespace())
        registry.register(RoutesLibraryNamespace(services: services, archive: archive))
        registry.register(AppNowNamespace { services.now })
        registry.register(AppDevicesNamespace(services: services))
        registry.register(AppSettingsNamespace(settings: settings))
        registry.register(AppHealthKitNamespace(services: services))
        registry.register(AssistantMemoryNamespace(services: services))
        registry.register(WebSearchNamespace(services: services))
        registry.register(BreadcrumbNamespace(services: services))
    }
}

// MARK: - Apple Health biometrics, fetched once per question

/// `user.profile.weight_kg`, `biological_sex` and `age` each fall back to the
/// same Apple Health profile; `get_user(field: "profile")` resolves them one
/// after another. One fetch (3 s cap) serves every read within 10 s, so the
/// three fallbacks cost one HealthKit round trip, not three. A read that
/// timed out, or left a field unanswered, serves the rest of the window too,
/// so one question's reads wait on Health once, not once per field.
@MainActor
private enum RecentBiometricProfile {
    /// How long one fetch serves later reads, in seconds: one question's
    /// three field reads.
    private static let reuseWindowSec: TimeInterval = 10

    private static var recent: (startedAt: Date, fetch: Task<BiometricProfileRead?, Never>)?

    /// Nil when the fetch did not finish in time (`AssistantTimeout.onDeviceRead`).
    static func fetch(from healthKit: HealthKitManager) async -> BiometricProfileRead? {
        if let recent, Date().timeIntervalSince(recent.startedAt) < reuseWindowSec {
            return await recent.fetch.value
        }
        let fetch = Task {
            await FactResolveTimeout.withTimeout(.onDeviceRead) {
                await healthKit.profile.fetchBiometricProfileRead()
            }
        }
        recent = (Date(), fetch)
        return await fetch.value
    }
}

// MARK: - user.* namespace

struct UserProfileNamespace: FactNamespaceResolver {
    let namespace = "user"
    let services: FactServices
    let settings: @Sendable () -> UserSettings

    var entries: [FactEntry] {
        [
            userProfileEntries,
            userSettingsEntries,
            coachSettingEntries,
            userProfileVo2MaxEntries
        ]
        .flatMap { $0 }
    }

    private var userProfileEntries: [FactEntry] {
        [
            userProfileMaxHrEntry,
            userProfileRestingHrEntry,
            userProfileLthrEntry,
            userProfileMaxHrIsUserSetEntry,
            userProfileLthrIsUserSetEntry,
            userProfileWeightKgEntry,
            userProfileBiologicalSexEntry,
            userProfileAgeEntry
        ]
    }

    private var userSettingsEntries: [FactEntry] {
        [
            userSettingsUnitsEntry,
            userSettingsTemperatureUnitEntry,
            userSettingsTypicalSleepHoursEntry,
            userSettingsOnTrainingBreakEntry,
            // Comeback-mode + algorithm-version facts
            // so the AI can answer questions like "why does my Vitals
            // factor say 0%?" or "why did my score change last week?"
            userSettingsComebackModeActiveEntry,
            userSettingsComebackModeDayInWindowEntry,
            scoreAlgorithmVersionEntry,
            scoreHistoryRecomputedUnderV2Entry
        ]
    }

    private var userProfileVo2MaxEntries: [FactEntry] {
        [
            userProfileVo2MaxEntry,
            userProfileVo2MaxSourceEntry,
            userProfileUsesHealthkitVo2maxEntry,
            userProfileVo2MaxTrendEntry
        ]
    }

    private var userProfileMaxHrEntry: FactEntry {
        .fixed(key: "user.profile.max_hr", description: "User's physiological max HR (override, else Tanaka 208 − 0.7 × age, else 180 with no birthday). bpm.", valueType: "Int") {
            .integer(self.settings().effectiveMaxHR)
        }
    }

    private var userProfileRestingHrEntry: FactEntry {
        .fixed(key: "user.profile.resting_hr", description: "User's resting HR (baseline HR from HRV readings, 60 fallback). bpm.", valueType: "Int") {
            .integer(self.settings().effectiveRestingHR)
        }
    }

    private var userProfileLthrEntry: FactEntry {
        .fixed(key: "user.profile.lthr", description: "Lactate threshold HR (override, else 0.88 × max HR heuristic), never below 120. bpm.", valueType: "Int") {
            .integer(self.settings().effectiveLTHR)
        }
    }

    private var userProfileMaxHrIsUserSetEntry: FactEntry {
        .fixed(key: "user.profile.max_hr_is_user_set", description: "Whether the user explicitly set their max HR vs relying on the age-based estimate.", valueType: "Bool") {
            // Under the field's minimum reads as unset, as in `MaxHeartRate.effective`.
            .boolean((self.settings().maxHR ?? 0) >= MaxHeartRate.minimumUserEntered)
        }
    }

    private var userProfileLthrIsUserSetEntry: FactEntry {
        .fixed(key: "user.profile.lthr_is_user_set", description: "Whether the user has tested and entered an LTHR vs using the 0.88 × max-HR default.", valueType: "Bool") {
            .boolean((self.settings().lactateThresholdHR ?? 0) >= MaxHeartRate.minimumUserEntered)
        }
    }

    private var userProfileWeightKgEntry: FactEntry {
        .fixedAsync(key: "user.profile.weight_kg", description: """
        Body weight in kg: the user's Settings → Biometrics override if set, else the latest Apple Health body-mass sample. Returns notRecorded when neither has it — then say you don't have their weight on file \
        (estimates such as calories fall back to a 75 kg default, which is not the user's weight).
        """, valueType: "Double") {
            if let override = self.settings().bodyWeightKg { return .double(override) }
            return await healthProfileValue(.weight, none: "no weight in Settings or Apple Health; estimates use a 75 kg default") { profile in
                profile.bodyWeightKg.map(FactValue.double)
            }
        }
    }

    private var userProfileBiologicalSexEntry: FactEntry {
        .fixedAsync(key: "user.profile.biological_sex", description: "Biological sex used for sex-dependent physiology (Banister TRIMP k-coefficient). From Settings if set, else Apple Health. Returns notRecorded when neither has it.", valueType: "String") {
            if let raw = self.settings().biologicalSex?.rawValue { return .string(raw) }
            return await healthProfileValue(.sex, none: "not set in Settings or Apple Health", value: Self.sexValue)
        }
    }

    private static func sexValue(_ profile: HealthBiometricProfile) -> FactValue? {
        profile.appBiologicalSex.map { .string($0.rawValue) }
    }

    private var userProfileAgeEntry: FactEntry {
        .fixedAsync(key: "user.profile.age", description: "Age in years, from the user's birthday in Settings if set, else Apple Health date of birth. Returns notRecorded when neither has it.", valueType: "Int") {
            let now = services.now
            if let b = self.settings().birthday { return Self.age(born: b, now: now) }
            return await healthProfileValue(.dateOfBirth, none: "no birthday in Settings or Apple Health") { Self.ageValue($0, now: now) }
        }
    }

    private static func ageValue(_ profile: HealthBiometricProfile, now: Date) -> FactValue? {
        profile.dateOfBirth.map { age(born: $0, now: now) }
    }

    private static func age(born: Date, now: Date) -> FactValue {
        .from(Calendar.current.dateComponents([.year], from: born, to: now).year)
    }

    /// A profile field from Apple Health (`profileFieldValue`), or
    /// `.notRecorded` with `none` where Health is not on the device, or the
    /// withheld answer for a provider not given Apple Health.
    private func healthProfileValue(
        _ field: BiometricField, none: String, value: (HealthBiometricProfile) -> FactValue?
    ) async -> FactValue {
        guard let health = services.healthKitManager else { return AppleHealthWithheld.answer("This profile value") }
        guard health.isHealthKitAvailable else { return .missing(reason: .notRecorded, detail: none) }
        let read = await RecentBiometricProfile.fetch(from: health)
        return Self.profileFieldValue(field, read: read, none: none, value: value)
    }

    /// One profile field from an Apple Health read: its value;
    /// `HealthFactAnswer.unanswered` when the read timed out (`read` nil) or
    /// left `field` unanswered; else `.notRecorded` with `none`.
    static func profileFieldValue(
        _ field: BiometricField, read: BiometricProfileRead?, none: String, value: (HealthBiometricProfile) -> FactValue?
    ) -> FactValue {
        guard let read else { return HealthFactAnswer.unanswered }
        if let found = value(read.profile) { return found }
        return read.unanswered.contains(field) ? HealthFactAnswer.unanswered : .missing(reason: .notRecorded, detail: none)
    }

    private var userSettingsUnitsEntry: FactEntry {
        .fixed(key: "user.settings.units", description: "Unit system for distances / paces / elevations ('metric' or 'imperial').", valueType: "String") {
            .string(UnitsPreferenceStore.current.resolved == .imperial ? "imperial" : "metric")
        }
    }

    private var userSettingsTemperatureUnitEntry: FactEntry {
        .fixed(key: "user.settings.temperature_unit", description: "Unit the user reads temperatures in ('celsius' or 'fahrenheit').", valueType: "String") {
            .string(self.settings().temperatureUnit == .fahrenheit ? "fahrenheit" : "celsius")
        }
    }

    private var userSettingsTypicalSleepHoursEntry: FactEntry {
        .fixed(key: "user.settings.typical_sleep_hours", description: "User's typical target sleep duration (from onboarding).", valueType: "Double") {
            .double(self.settings().typicalSleepHours)
        }
    }

    private var userSettingsOnTrainingBreakEntry: FactEntry {
        .fixed(key: "user.settings.on_training_break", description: "Whether the user is currently on a documented training break.", valueType: "Bool") {
            .boolean(self.settings().isOnTrainingBreak)
        }
    }

    // Lets the AI explain a score built with Comeback weights
    // without having to infer it from indirect signals.
    private var userSettingsComebackModeActiveEntry: FactEntry {
        .fixed(key: "user.settings.comeback_mode_active", description: "Whether Comeback mode (returning from illness/injury) is on today. When true, for 21 days from start, a recovery score that includes vitals uses \(ScoreWeightsText.comeback) "
            + "instead of the standard \(ScoreWeightsText.allInputs); a score without vitals keeps its weights, and the SpO₂ penalty still applies. A past night was scored with that night's status: its factor_scores weights say which.", valueType: "Bool") {
            .boolean(self.settings().isComebackModeActive)
        }
    }

    private var userSettingsComebackModeDayInWindowEntry: FactEntry {
        .fixed(key: "user.settings.comeback_mode_day_in_window", description: "Day index within the 21-day Comeback-mode window (0 = first day, nil if not active). The window auto-expires on day 21.", valueType: "Int") {
            guard self.settings().isComebackModeActive,
                  let start = self.settings().comebackModeStartDate else {
                return .missing(reason: .notRecorded, detail: "comeback mode not active")
            }
            let today = Calendar.current.startOfDay(for: services.now)
            let startDay = Calendar.current.startOfDay(for: start)
            if let day = Calendar.current.dateComponents([.day], from: startDay, to: today).day {
                return .from(day)
            }
            return .missing(reason: .notRecorded, detail: "could not compute day-in-window")
        }
    }

    private var scoreAlgorithmVersionEntry: FactEntry {
        .fixed(key: "score.algorithm.version", description: """
        Recovery-score algorithm version this build computes (the returned value). The current algorithm weighs \(ScoreWeightsText.allInputs) (no training-load factor; ACWR removed from the score per Impellizzeri 2020/2021). Older sessions in \
        this user's archive may have been computed under v1 \
        (HRV 50% + Sleep 20% + Training 30%) before they ran the migration recompute.
        """, valueType: "String") {
            .string(ScoringVersion.current)
        }
    }

    private var scoreHistoryRecomputedUnderV2Entry: FactEntry {
        .fixed(key: "score.history.recomputed_under_v2", description: """
        Whether the one-shot history recompute offered after the v1 → v2 algorithm change has been settled. True when the user ran it, declined it, or started using the app after \
        the change (nothing to recompute) — so true does NOT prove archived scores were recomputed; never tell the user their history was reanalyzed on this alone. False means the offer is still pending and \
        archived scores from before the change may still reflect the older algorithm.
        """, valueType: "Bool") {
            .boolean(self.settings().hasRunScoreHistoryRecompute)
        }
    }

    private var userProfileVo2MaxEntry: FactEntry {
        .fixed(key: "user.profile.vo2_max", description: Self.vo2MaxDescription, valueType: "Double") {
            guard let value = self.effectiveVO2Max() else {
                return .missing(reason: .notRecorded, detail: "no app VO2max estimate yet and no Apple Health estimate in use")
            }
            return .from(value.vo2Max)
        }
    }

    private static let vo2MaxDescription = "Effective VO2 max, ml/kg/min, the value the recovery and training pipeline uses: "
        + "the app's own estimate once it rests on two weeks of workouts or a lab or ramp test; while it is still starting or learning, "
        + "Apple Health's estimate when 'Apple Health VO2max' is on, else the app's starting value; "
        + "nil while VO2max is hidden for a heart-rate-limiting medication. user.profile.vo2_max_source says which."

    private var userProfileVo2MaxSourceEntry: FactEntry {
        .fixed(key: "user.profile.vo2_max_source", description: "Where user.profile.vo2_max comes from: app_estimate (the app's own estimate, including any lab or ramp test the user entered), apple_health, or app_starting_estimate (the app's equation-based starting value).", valueType: "String") {
            guard let value = self.effectiveVO2Max() else {
                return .missing(reason: .notRecorded, detail: "no VO2max in use")
            }
            return .string(value.source.rawValue)
        }
    }

    private func effectiveVO2Max() -> EffectiveVO2Max.Value? {
        EffectiveVO2Max.current(appleHealth: services.trainingMetrics.metrics?.vo2MaxLatest, useAppleHealth: settings().useHealthKitVO2Max)
    }

    private var userProfileUsesHealthkitVo2maxEntry: FactEntry {
        .fixed(key: "user.profile.uses_healthkit_vo2max", description: "Whether the app may use Apple Health's VO2max estimate while its own estimate is still starting or learning.", valueType: "Bool") {
            .boolean(self.settings().useHealthKitVO2Max)
        }
    }

    // VO2max trend record. Latest reading from HealthKit + 30-day
    // delta so the AI can answer "is my fitness trending up?" with
    // real numbers. Sample count gates the AI's confidence ("based
    // on 12 samples" vs "based on 2 samples").
    private var userProfileVo2MaxTrendEntry: FactEntry {
        .fixed(
            key: "user.profile.vo2_max_trend",
            description: """
            Latest VO2max plus the 30-day change from HealthKit. Returns a record { latest, change_30_days, sample_count_30_days }. Positive change = improving fitness, negative = detraining. Use to answer 'is my fitness trending up \
            or down?' Returns notRecorded when HealthKit has no VO2max samples.
            """,
            valueType: "Record"
        ) { self.resolveUserProfileVo2MaxTrend() }
    }

    private func resolveUserProfileVo2MaxTrend() -> FactValue {
        guard let metrics = services.trainingMetrics.metrics,
              let latest = metrics.vo2MaxLatest
        else {
            return .missing(reason: .notRecorded, detail: "no HealthKit VO2max samples")
        }
        var rec: [String: FactValue] = [
            "latest": .double(latest),
            "sample_count_30_days": .integer(metrics.vo2MaxSampleCount30Days)
        ]
        if let change = metrics.vo2MaxChange30Days {
            rec["change_30_days"] = .double(change)
        }
        return .record(rec)
    }
}

// MARK: - app.* namespace

struct AppCapabilitiesNamespace: FactNamespaceResolver {
    let namespace = "app"
    var entries: [FactEntry] { [
        .fixed(key: "app.capabilities.has_barometer", description: "Whether this device has a barometric pressure sensor (drives elevation accuracy).", valueType: "Bool") {
            .boolean(CMAltimeterIsAvailable())
        },
        .fixed(key: "app.version.schema.workout_metadata", description: "Schema version for WorkoutMetadata (for migration / debug).", valueType: "Int") {
            .integer(WorkoutMetadata.currentSchemaVersion)
        }
    ] }
}

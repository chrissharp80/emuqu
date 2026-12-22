import CoreLocation
import CoreMotion
import Foundation
import os

// The hrv.live, tags, hrr and composites namespaces.

// MARK: - hrv.live.* namespace
//
// Live HRV-recording facts sourced from `LiveHRVBroker`. Mirrors the
// `workout.live.*` pattern but for the RR/HRV side — quick streaming,
// overnight recordings, paused, analyzing. Hosted providers (Claude,
// GPT, Gemini, Grok, DeepSeek) query facts via tool calls and don't
// see the on-device `compactRender()` output, so without this the AI
// would say "I don't have access to live data" mid-overnight recording
// even though the screen shows a real beat count.
//
// `.alwaysAvailable` so the model can ask "is a recording active?" at
// any time; when no snapshot exists every atomic field returns
// `.missing(.notRecorded)` with a human-readable "no HRV recording
// active" detail.
struct HRVLiveNamespace: FactNamespaceResolver {
    // "hrv", the first token of every hrv.live.* key: the registry's primary
    // dispatch matches a key's head against this.
    let namespace = "hrv"
    let services: FactServices

    private var snapshot: AssistantContext.LiveHRVSnapshot? {
        services.liveHRVBroker.currentSnapshot()
    }

    private func missing(_ detail: String = "no HRV recording active") -> FactValue {
        .missing(reason: .notRecorded, detail: detail)
    }

    /// Full snapshot record — one tool call returns everything the AI
    /// needs about the current recording. Atomic keys below exist for
    /// models that prefer narrower reads.
    private func snapshotRecord() -> FactValue {
        guard let s = snapshot else { return missing() }
        var rec: [String: FactValue] = [
            "phase": .string(s.phase),
            "phase_description": .string(s.phaseDescription),
            "is_collecting": .boolean(s.isCollecting),
            "beat_count": .integer(s.beatCount),
            "snapshot_at": .date(s.snapshotAt)
        ]
        if let elapsed = s.elapsedSeconds { rec["elapsed_sec"] = .integer(elapsed) }
        if let start = s.sessionStartAt { rec["session_started_at"] = .date(start) }
        if let err = s.lastErrorDescription, !err.isEmpty {
            rec["last_error"] = .string(err)
        }
        if let hr = s.heartRate, let at = s.heartRateAt {
            rec["heart_rate_bpm"] = .integer(hr)
            rec["heart_rate_age_sec"] = .integer(max(0, Int(s.snapshotAt.timeIntervalSince(at))))
        }
        return .record(rec)
    }

    var entries: [FactEntry] {
        [
            hrvLiveActiveEntry,
            hrvLiveSnapshotEntry,
            hrvLivePhaseEntry,
            hrvLivePhaseDescriptionEntry,
            hrvLiveIsCollectingEntry,
            hrvLiveBeatCountEntry,
            hrvLiveElapsedSecEntry,
            hrvLiveSessionStartedAtEntry,
            hrvLiveLastErrorEntry
        ]
    }

    private var hrvLiveActiveEntry: FactEntry {
        .fixed(
            key: "hrv.live.active",
            description: """
            Whether an HRV recording is currently in progress (quick streaming, overnight, paused, or analyzing). Check this first before calling other hrv.live.* facts. Independent of workout.live.active — a user can have HRV running \
            without a workout (overnight) or a workout without HRV.
            """,
            valueType: "Bool"
        ) {
            .boolean(self.snapshot != nil)
        }
    }

    private var hrvLiveSnapshotEntry: FactEntry {
        .fixed(
            key: "hrv.live.snapshot",
            description: """
            Full live-recording state in one record: phase, phase_description, is_collecting, beat_count, elapsed_sec, session_started_at, last_error, and the strap's \
            heart_rate_bpm with heart_rate_age_sec (how many seconds ago it came). Use this when answering any 'what's happening with my recording right now' or \
            'what's my heart rate' during a reading.
            """,
            valueType: "Record"
        ) {
            self.snapshotRecord()
        }
    }

    private var hrvLivePhaseEntry: FactEntry {
        .fixed(
            key: "hrv.live.phase",
            description: "Machine-readable phase label: 'streaming', 'overnight', 'deviceRecording', 'paused', 'analyzing', 'awaitingAcceptance'. For human-readable phrasing use hrv.live.phase_description.",
            valueType: "String"
        ) {
            self.snapshot.map { .string($0.phase) } ?? self.missing()
        }
    }

    private var hrvLivePhaseDescriptionEntry: FactEntry {
        .fixed(
            key: "hrv.live.phase_description",
            description: "Human-readable phase string — use this verbatim when explaining state to the user. Examples: 'Overnight recording', 'Quick streaming (target 3m)', 'Paused', 'Analyzing'. Prefer this over `phase`.",
            valueType: "String"
        ) {
            self.snapshot.map { .string($0.phaseDescription) } ?? self.missing()
        }
    }

    private var hrvLiveIsCollectingEntry: FactEntry {
        .fixed(
            key: "hrv.live.is_collecting",
            description: "True only while beats are actively landing. A paused or analyzing session returns false even though a snapshot exists — useful to distinguish 'still recording' from 'recorded, now processing'.",
            valueType: "Bool"
        ) {
            self.snapshot.map { .boolean($0.isCollecting) } ?? self.missing()
        }
    }

    private var hrvLiveBeatCountEntry: FactEntry {
        .fixed(
            key: "hrv.live.beat_count",
            description: "Total RR beats captured in the active session so far. Zero is legitimate (session just started, no beats yet) — distinguish from 'missing' which means no session is active.",
            valueType: "Int"
        ) {
            self.snapshot.map { .integer($0.beatCount) } ?? self.missing()
        }
    }

    private var hrvLiveElapsedSecEntry: FactEntry {
        .fixed(
            key: "hrv.live.elapsed_sec",
            description: "Seconds since the active recording began. Nil when a session hasn't started yet (pre-warm / permission check).",
            valueType: "Int"
        ) {
            guard let s = self.snapshot else { return self.missing() }
            return s.elapsedSeconds.map { .integer($0) } ?? self.missing("session not started yet")
        }
    }

    private var hrvLiveSessionStartedAtEntry: FactEntry {
        .fixed(
            key: "hrv.live.session_started_at",
            description: "Wall-clock timestamp of when the active session began. Nil if pre-start.",
            valueType: "Date"
        ) {
            guard let s = self.snapshot else { return self.missing() }
            return s.sessionStartAt.map { .date($0) } ?? self.missing("session not started yet")
        }
    }

    private var hrvLiveLastErrorEntry: FactEntry {
        .fixed(
            key: "hrv.live.last_error",
            description: "Last-error string from the recording path, if one exists. Populated when a session stumbled (e.g. strap disconnect, audio-session interruption). Explain this to the user verbatim when they ask why a recording paused — do not paraphrase.",
            valueType: "String"
        ) {
            guard let s = self.snapshot else { return self.missing() }
            return (s.lastErrorDescription.flatMap { $0.isEmpty ? nil : .string($0) })
                ?? self.missing("no error on the recording path")
        }
    }
}

// MARK: - tags.* namespace
//
// Tag-based queries over all archived sessions. Tags, dates, session types
// and recovery scores are all mirrored on the lightweight
// `SessionArchiveEntry` index, so every query here is an in-memory scan with
// no session file read or decrypted.
//
// A session belongs to the local day its midpoint falls in, the rule
// `session.by_date` and the other overnight lookups use: a night that
// starts at 23:00 on the 5th is the 6th's night, here as there.

struct TagsNamespace: FactNamespaceResolver {
    let namespace = "tags"
    let archive: FactArchive
    /// The moment periods are read back from, read on each resolve.
    let now: @Sendable () -> Date

    /// Match a tag parameter against a ReadingTag (case-insensitive name
    /// match). Accepts either the system-tag accessor (e.g. "caffeine")
    /// or the display name ("Caffeine", "Post-Exercise").
    private static func nameMatches(_ param: String, tag: ReadingTag) -> Bool {
        tag.name.caseInsensitiveCompare(param) == .orderedSame
            || tag.name.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")
            .caseInsensitiveCompare(param.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")) == .orderedSame
    }

    /// Index entries whose tag list contains the named tag, newest first.
    private func sessionsWithTag(_ tagName: String) -> [SessionArchiveEntry] {
        archive.entries
            .filter { entry in entry.tags.contains { Self.nameMatches(tagName, tag: $0) } }
            .sorted { $0.date > $1.date }
    }

    /// Stored 0–10 recovery score on the dashboard's 0–100 scale; nil for a
    /// non-finite score, which the record leaves out rather than telling as 0.
    private static func displayScore(_ score10: Double) -> Int? {
        ScoreVerdict.shownScore(score10 * 10)
    }

    private func tagsAvailability() -> Availability {
        let hasAny = !archive.entries.isEmpty
        guard hasAny else { return .unavailable }
        let dates = archive.entries.map(\.date)
        guard let earliest = dates.min(), let latest = dates.max() else {
            return .alwaysAvailable
        }
        return Availability(hasData: true, validRange: earliest ... latest, lastUpdated: latest)
    }

    /// The instant that files a session under a day or period: its midpoint.
    private static func anchor(of entry: SessionArchiveEntry) -> Date {
        OvernightArchive.midpoint(of: entry)
    }

    /// Sessions on that local day (midpoint rule); nil when `iso` is not a
    /// yyyy-MM-dd date.
    private func sessionsOn(_ iso: String) -> [SessionArchiveEntry]? {
        guard let target = FactLocalDay.formatter().date(from: iso) else { return nil }
        let cal = Calendar.current
        return archive.entries.filter { cal.isDate(Self.anchor(of: $0), inSameDayAs: target) }
    }

    /// Tagged sessions filed in the interval (midpoint rule), newest first.
    private func taggedSessions(in interval: DateInterval) -> [SessionArchiveEntry] {
        archive.entries
            .filter { !$0.tags.isEmpty && interval.containsBeforeEnd(Self.anchor(of: $0)) }
            .sorted { $0.date > $1.date }
    }

    var entries: [FactEntry] {
        return [
            tagsCountTagEntry,
            tagsCountInPeriodEntry,
            tagsRecentTaggedTagEntry,
            tagsTaggedInPeriodEntry,
            tagsListPeriodEntry,
            tagsListActiveDateEntry,
            tagsCorrelationTagEntry
        ]
    }

    private var tagsCountTagEntry: FactEntry {
        .parameterized(
            pattern: "tags.count($tag)",
            paramExample: "Caffeine",
            description: "Total number of sessions tagged with the named system or custom tag across the entire archive. Accepts the display name (e.g. 'Caffeine', 'Post-Exercise', 'Alcohol').",
            availability: { self.tagsAvailability() },
            resolve: { param, _ in
                .integer(self.sessionsWithTag(param).count)
            }
        )
    }

    private var tagsCountInPeriodEntry: FactEntry {
        .parameterized(
            pattern: "tags.count_in_period($params)",
            paramExample: "Caffeine,30d",
            description: """
            Number of sessions tagged with the named tag within a period ('how many nights did I tag alcohol in March'). Param format: 'tag,period' — e.g. 'Caffeine,30d' or 'Alcohol,2026-03'. Periods: 7d / 14d / 30d / 90d / \
            180d / 365d / yesterday / last_week / last_month / last_year / all_time, or dated: 2026-02 (a month), 2026 (a year), 2026-02-01..2026-02-28 (days inclusive), since_2026-02-01. \
            A session counts on the day its midpoint falls in.
            """,
            availability: { self.tagsAvailability() },
            resolve: { param, _ in self.resolveTagsCountInPeriod(param) }
        )
    }

    private func resolveTagsCountInPeriod(_ raw: String) -> FactValue {
        guard let (tag, interval) = Self.tagAndPeriod(raw, now: now()) else { return Self.invalidTagAndPeriod(raw) }
        return .integer(sessionsWithTag(tag).filter { interval.containsBeforeEnd(Self.anchor(of: $0)) }.count)
    }

    /// The tag and period of a `tag,period` argument, or nil when it has no
    /// comma, no tag or a period `PeriodParser` does not read. The tag is
    /// everything before the LAST comma, so a tag name that contains one
    /// still resolves.
    private static func tagAndPeriod(_ raw: String, now: Date) -> (String, DateInterval)? {
        guard let comma = raw.lastIndex(of: ",") else { return nil }
        let tag = raw[..<comma].trimmingCharacters(in: .whitespaces)
        let period = raw[raw.index(after: comma)...].trimmingCharacters(in: .whitespaces)
        guard !tag.isEmpty, let interval = PeriodParser.interval(for: period, now: now) else { return nil }
        return (tag, interval)
    }

    private static func invalidTagAndPeriod(_ raw: String) -> FactValue {
        .missing(reason: .invalidParameter, detail: "expected 'tag,period' with a tag and a known period (e.g. 'Caffeine,30d' or 'Alcohol,2026-03'), got '\(raw)'")
    }

    private var tagsRecentTaggedTagEntry: FactEntry {
        .parameterized(
            pattern: "tags.recent_tagged($tag)",
            paramExample: "Caffeine",
            description: "Up to the last 10 sessions carrying the named tag, each with date, session_id, session_type and recovery_score (0–100) if available. Most recent first. For a period, or more than 10, use tags.tagged_in_period.",
            availability: { self.tagsAvailability() },
            resolve: { param, _ in self.resolveTagsRecentTaggedTag(param) }
        )
    }

    private func resolveTagsRecentTaggedTag(_ param: String) -> FactValue {
        let sessions = self.sessionsWithTag(param).prefix(10)
        guard !sessions.isEmpty else {
            return .missing(reason: .notRecorded, detail: "no sessions have the '\(param)' tag")
        }
        return .list(sessions.map { entry in
            var record: [String: FactValue] = [
                "date": .date(entry.date),
                "session_id": .string(entry.sessionId.uuidString),
                "session_type": .string(entry.sessionType.rawValue)
            ]
            if let score = entry.recoveryScore.flatMap(Self.displayScore) { record["recovery_score"] = .integer(score) }
            return .record(record)
        })
    }

    private var tagsTaggedInPeriodEntry: FactEntry {
        .parameterized(
            pattern: "tags.tagged_in_period($params)",
            paramExample: "Alcohol,2026-03",
            description: """
            Every session carrying the named tag within a period, newest first, with no count cap: 'how did I feel on nights I tagged alcohol in March', 'which nights did I tag caffeine last month'. Param format: 'tag,period', e.g. \
            'Alcohol,2026-03' or 'Caffeine,30d'; periods as tags.count_in_period. Each item: date (the local yyyy-MM-dd day the session is filed under, its midpoint's day, the same day session.by_date takes), started_at, \
            session_id (pass to session.by_id for that night's HRV, sleep and how the user felt), session_type, tags (every tag on that session) and recovery_score (0–100) when scored.
            """,
            availability: { self.tagsAvailability() },
            resolve: { param, _ in self.resolveTaggedInPeriod(param) }
        )
    }

    private func resolveTaggedInPeriod(_ raw: String) -> FactValue {
        guard let (tag, interval) = Self.tagAndPeriod(raw, now: now()) else { return Self.invalidTagAndPeriod(raw) }
        let sessions = taggedSessions(in: interval).filter { entry in entry.tags.contains { Self.nameMatches(tag, tag: $0) } }
        guard !sessions.isEmpty else {
            return .missing(reason: .notRecorded, detail: "no sessions tagged '\(tag)' in that period")
        }
        return .list(sessions.map(Self.taggedSessionRecord))
    }

    private var tagsListPeriodEntry: FactEntry {
        .parameterized(
            pattern: "tags.list($period)",
            paramExample: "2026-02",
            description: """
            Every tagged session in a period with its tags, newest first: 'what did I tag last February', 'my tags this week', 'which nights had tags in March'. Period: 7d / 30d / last_month / all_time and the rest of the \
            period vocabulary, or dated: 2026-02 (a month), 2026 (a year), 2026-02-01..2026-02-28 (days inclusive), since_2026-02-01. Each item: date (the local yyyy-MM-dd day the session is filed under, its midpoint's day, \
            the same day session.by_date takes), started_at, session_id, session_type, tags (tag names) and recovery_score (0–100) when scored. Untagged sessions are left out.
            """,
            availability: { self.tagsAvailability() },
            resolve: { param, _ in self.resolveTagsList(param) }
        )
    }

    private func resolveTagsList(_ period: String) -> FactValue {
        guard let interval = PeriodParser.interval(for: period, now: now()) else { return PeriodParser.unknownPeriod(period) }
        let sessions = taggedSessions(in: interval)
        guard !sessions.isEmpty else {
            return .missing(reason: .notRecorded, detail: "no tagged sessions in that period")
        }
        return .list(sessions.map(Self.taggedSessionRecord))
    }

    /// One tagged session as `tags.list` and `tags.tagged_in_period` return it.
    private static func taggedSessionRecord(_ entry: SessionArchiveEntry) -> FactValue {
        var record: [String: FactValue] = [
            "date": .string(FactLocalDay.formatter().string(from: anchor(of: entry))),
            "started_at": .date(entry.date),
            "session_id": .string(entry.sessionId.uuidString),
            "session_type": .string(entry.sessionType.rawValue),
            "tags": .list(entry.tags.map { .string($0.name) })
        ]
        if let score = entry.recoveryScore.flatMap(displayScore) { record["recovery_score"] = .integer(score) }
        return .record(record)
    }

    private var tagsListActiveDateEntry: FactEntry {
        .parameterized(
            pattern: "tags.list_active($date)",
            paramExample: "2026-04-21",
            description: """
            List of tags attached to sessions on a specific local date (yyyy-MM-dd). Returns names of every tag present across all sessions that day. A session is on the day its midpoint falls in, \
            so a night that starts before midnight is the next day's, as in session.by_date. For a period use tags.list.
            """,
            availability: { self.tagsAvailability() },
            resolve: { param, _ in self.resolveTagsListActive(param) }
        )
    }

    private func resolveTagsListActive(_ param: String) -> FactValue {
        guard let sessions = self.sessionsOn(param) else {
            return .missing(reason: .invalidParameter, detail: "'\(param)' is not a date — pass a local date as yyyy-MM-dd")
        }
        guard !sessions.isEmpty else {
            return .missing(reason: .notRecorded, detail: "no sessions on \(param)")
        }
        var names: Set<String> = []
        for s in sessions {
            for t in s.tags { names.insert(t.name) }
        }
        guard !names.isEmpty else {
            return .missing(reason: .notRecorded, detail: "no tags on any session that day")
        }
        return .list(names.sorted().map { .string($0) })
    }

    private var tagsCorrelationTagEntry: FactEntry {
        .composite(
            key: "tags.correlation($tag)",
            description: """
            Average recovery score (0–100) on overnight readings tagged with the named tag vs those without it, counting only readings the app trusts for HRV averages (as the dashboard does). Returns a record with \
            tagged_avg, untagged_avg, sample_size (tagged), and total_sessions. Use to detect tag-value correlations (e.g. 'do alcohol days reduce recovery?').
            """,
            valueType: "Record",
            dependencies: [],
            availability: { self.tagsAvailability() },
            resolve: { param, _ in self.resolveTagsCorrelationTag(param) }
        )
    }

    private func resolveTagsCorrelationTag(_ param: String?) -> FactValue {
        guard let param else {
            return .missing(reason: .invalidParameter, detail: "missing tag arg")
        }
        let (tagged, untagged) = taggedScores(matching: param)
        guard !tagged.isEmpty else {
            return .missing(reason: .notRecorded, detail: "no scored sessions with the '\(param)' tag")
        }
        return .record([
            "tagged_avg": .double(tagged.reduce(0, +) * 10 / Double(tagged.count)),
            "untagged_avg": untagged.isEmpty ? .missing(reason: .notRecorded, detail: "no untagged scored sessions") : .double(untagged.reduce(0, +) * 10 / Double(untagged.count)),
            "sample_size": .integer(tagged.count),
            "total_sessions": .integer(tagged.count + untagged.count)
        ])
    }

    /// Stored 0–10 scores of tagged and untagged sessions, from the index.
    /// Only overnight readings reliable for HRV aggregates count, the same
    /// gate the dashboard's recovery figures use.
    private func taggedScores(matching param: String) -> ([Double], [Double]) {
        var tagged: [Double] = []
        var untagged: [Double] = []
        for s in self.archive.entries where s.sessionType == .overnight && s.isReliableForHRVAggregates {
            guard let score = s.recoveryScore else { continue }
            let has = s.tags.contains { Self.nameMatches(param, tag: $0) }
            if has { tagged.append(score) } else { untagged.append(score) }
        }
        return (tagged, untagged)
    }
}

// MARK: - hrr.* namespace
//
// HRR-aggregate queries over recent workouts. Reads archive-side
// workouts (which snapshot their HealthKit-derived HRR samples at
// acceptance time) so this is synchronous — no live HealthKit calls.
//
// Averages and trends compare like with like: every drop is measured from
// the reference Settings has now (`UserSettings.hrrBaseline`), and a
// workout that holds no drop from it (one recorded from Stop, asked from the
// peak) is left out (`HRRSample.drop(from:)`).

struct HRRNamespace: FactNamespaceResolver {
    let namespace = "hrr"
    let archive: FactArchive
    /// The settings, read on each resolve for the reference the drops are
    /// measured from.
    let settings: @Sendable () -> UserSettings
    /// The moment periods are read back from, read on each resolve.
    let now: @Sendable () -> Date

    /// The reference every drop here is measured from.
    private var baseline: HRRBaseline { settings().hrrBaseline }

    /// The sentence each entry's description ends with.
    private static let referenceSentence = "Each drop is measured from the reference set in Settings (user.settings.hrr_from_peak: the heart rate at Stop, or the workout's peak); workouts that hold no drop from it are left out."

    /// Sessions in period that carry HRR samples. Sorted newest first. Nil
    /// when `period` is not one `PeriodParser` reads.
    private func sessionsWithHRR(_ period: String) -> [HRVSession]? {
        guard let interval = PeriodParser.interval(for: period, now: now()) else { return nil }
        return archive.entries
            .filter { $0.sessionType == .workout && interval.containsBeforeEnd($0.date) }
            .sorted { $0.date > $1.date }
            .compactMap { archive.retrieveLightweightOrLog($0.sessionId) }
            .filter { ($0.workoutMetadata?.hrrSamples ?? []).isEmpty == false }
    }

    private func hrrAvailability() -> Availability {
        .workouts(in: archive)
    }

    var entries: [FactEntry] {
        return [
            hrrRecentAvg1minPeriodEntry,
            hrrRecentAvg2minPeriodEntry,
            hrrTrendPeriodEntry
        ]
    }

    private var hrrRecentAvg1minPeriodEntry: FactEntry {
        .parameterized(
            pattern: "hrr.recent_avg_1min($period)",
            paramExample: "last_30d",
            description: "Average 1-minute HRR drop (bpm) across workouts with valid HRR captured in the period. Periods: last_7d / last_14d / last_30d / last_90d / all_time. \(Self.referenceSentence)",
            availability: { self.hrrAvailability() },
            resolve: { param, _ in
                let baseline = self.baseline
                return self.averageDrop(param, label: "1-min") { $0.workoutMetadata?.hrrSamples?.bestAtOneMinute?.drop(from: baseline) }
            }
        )
    }

    private var hrrRecentAvg2minPeriodEntry: FactEntry {
        .parameterized(
            pattern: "hrr.recent_avg_2min($period)",
            paramExample: "last_30d",
            description: "Average 2-minute HRR drop (bpm) across workouts with valid HRR captured in the period; a workout whose heart rate rose again after the first minute is left out. \(Self.referenceSentence)",
            availability: { self.hrrAvailability() },
            resolve: { param, _ in
                let baseline = self.baseline
                return self.averageDrop(param, label: "2-min") { $0.workoutMetadata?.hrrSamples?.recoveryAtTwoMinutes?.drop(from: baseline) }
            }
        )
    }

    /// Mean of the `drop` each HRR-bearing workout in `period` has (the 1-
    /// or 2-minute reading), shared by the two average entries.
    private func averageDrop(_ period: String, label: String, drop: (HRVSession) -> Int?) -> FactValue {
        guard let sessions = sessionsWithHRR(period) else { return Self.unknownPeriod(period) }
        let drops = sessions.compactMap(drop)
        guard !drops.isEmpty else {
            return .missing(reason: .notRecorded, detail: "no \(label) HRR samples in period")
        }
        return .double(Double(drops.reduce(0, +)) / Double(drops.count))
    }

    private static func unknownPeriod(_ period: String) -> FactValue {
        .missing(reason: .invalidParameter, detail: "unknown period '\(period)' — use last_7d / last_14d / last_30d / last_90d / all_time")
    }

    private var hrrTrendPeriodEntry: FactEntry {
        .parameterized(
            pattern: "hrr.trend($period)",
            paramExample: "last_30d",
            description: """
            HRR trend over the period — splits the HRR-bearing workouts in the window, oldest first, into an earlier and a later half by count (not by time, so the halves can cover different spans) and returns \
            {first_half_avg, second_half_avg, change_bpm, sample_size} for the 1-minute drop. Positive change_bpm = improving recovery. \(Self.referenceSentence)
            """,
            availability: { self.hrrAvailability() },
            resolve: { param, _ in self.resolveHrrTrendPeriod(param) }
        )
    }

    /// Each workout's 1-minute drop from `baseline`, oldest first; a workout
    /// that holds none from it is left out.
    private static func oneMinuteDrops(_ sessions: [HRVSession], from baseline: HRRBaseline) -> [(date: Date, drop: Int)] {
        sessions
            .compactMap { s -> (date: Date, drop: Int)? in
                guard let d = s.workoutMetadata?.hrrSamples?.bestAtOneMinute?.drop(from: baseline) else { return nil }
                return (s.startDate, d)
            }
            .sorted { $0.date < $1.date }
    }

    private func resolveHrrTrendPeriod(_ param: String) -> FactValue {
        guard let withHRR = self.sessionsWithHRR(param) else { return Self.unknownPeriod(param) }
        let sessions = Self.oneMinuteDrops(withHRR, from: baseline)
        guard sessions.count >= 2 else {
            return .missing(reason: .notYetComputed, detail: "fewer than 2 HRR-bearing workouts in period")
        }
        let midpoint = sessions.count / 2
        let (firstHalf, secondHalf) = (sessions.prefix(midpoint), sessions.suffix(sessions.count - midpoint))
        let firstAvg = Double(firstHalf.map(\.drop).reduce(0, +)) / Double(firstHalf.count)
        let secondAvg = Double(secondHalf.map(\.drop).reduce(0, +)) / Double(secondHalf.count)
        return .record([
            "first_half_avg": .double(firstAvg),
            "second_half_avg": .double(secondAvg),
            "change_bpm": .double(secondAvg - firstAvg),
            "sample_size": .integer(sessions.count)
        ])
    }
}

// MARK: - Composites namespace
//
// Composites aggregate multiple atomic facts into a single tool call, so
// the common questions don't fan out into 5–10 round-trips. Each composite
// calls atomics ONLY (never other composites — the flat-leaf invariant,
// docs/FLO_ARCHITECTURE.md §6) and reports partial failures via the standard
// CompositeResult envelope + `missingReason: .partialData`.
//
// The five shipped here are the top-5 "read everything about this one
// thing" questions for this app. Review real user prompts before adding
// more, so the catalog grows to match actual usage, not speculation.

struct CompositesNamespace: FactNamespaceResolver {
    let namespace = "composites"

    var entries: [FactEntry] {
        return [
            // Every user.profile.* and the units / sleep settings in one call.
            userProfileSnapshotEntry,
            // CTL / ATL / TSB / ACWR in one call.
            trainingLoadSnapshotEntry,
            // Walk count + distance + TRIMP + hardest walk for a period.
            walksSummaryPeriodEntry,
            // Score + latest sleep + HRV + vitals: "how am I today?".
            recoveryTodayFullEntry,
            // Seven days of scores, sleep and HRV: "how's my week been?".
            recoveryWeekSummaryEntry
        ]
    }

    private var userProfileSnapshotEntry: FactEntry {
        .composite(
            key: "user.profile.snapshot",
            description: """
            User's complete profile as a single record: max_hr, resting_hr, lthr, weight_kg, biological_sex, age, units, typical_sleep_hours. Use this at the start of any question that needs physiology (\"is X high for me?\", \"what's \
            my zone 2?\", \"how much sleep do I need?\") rather than calling the individual user.profile.* atomics.
            """,
            valueType: "Record",
            dependencies: [
                "user.profile.max_hr",
                "user.profile.resting_hr",
                "user.profile.lthr",
                "user.profile.weight_kg",
                "user.profile.biological_sex",
                "user.profile.age",
                "user.settings.units",
                "user.settings.typical_sleep_hours"
            ],
            resolve: { _, registry in self.resolveUserProfileSnapshot(registry) }
        )
    }

    private func resolveUserProfileSnapshot(_ registry: FactResolverRegistry) -> FactValue {
        let keys = [
            "user.profile.max_hr",
            "user.profile.resting_hr",
            "user.profile.lthr",
            "user.profile.weight_kg",
            "user.profile.biological_sex",
            "user.profile.age",
            "user.settings.units",
            "user.settings.typical_sleep_hours"
        ]
        let children = keys.map { ($0, registry.resolve($0)) }
        return CompositeResult.recordFromChildren(children)
    }

    private var trainingLoadSnapshotEntry: FactEntry {
        .composite(
            key: "training.load.snapshot",
            description: "Complete training-load snapshot: ctl (chronic load, fitness proxy), atl (acute load, fatigue proxy), tsb (training-load balance, form), acwr (acute:chronic ratio). Use for 'am I ready to train?' / 'am I carrying too much accumulated load?'. "
                + CompositeResult.bundleShapeSentence,
            valueType: "Record",
            dependencies: [
                "training.load.ctl",
                "training.load.atl",
                "training.load.tsb",
                "training.load.acwr"
            ],
            resolve: { _, registry in self.resolveTrainingLoadSnapshot(registry) }
        )
    }

    private func resolveTrainingLoadSnapshot(_ registry: FactResolverRegistry) -> FactValue {
        let keys = [
            "training.load.ctl",
            "training.load.atl",
            "training.load.tsb",
            "training.load.acwr"
        ]
        let children = keys.map { ($0, registry.resolve($0)) }
        return CompositeResult.recordFromChildren(children)
    }

    private var walksSummaryPeriodEntry: FactEntry {
        .composite(
            key: "walks.summary($period)",
            description: "Walks-and-hikes summary for a period: count, total_distance_m, total_trimp (heart-rate TRIMP), hardest walk record. Period: last_7d / last_14d / last_30d / last_90d / all_time. Use for 'how much did I walk this week?'; for training across every sport use workout.recent. "
                + CompositeResult.bundleShapeSentence,
            valueType: "Record",
            dependencies: [
                "walks.count($period)",
                "walks.total_distance_m($period)",
                "walks.total_trimp($period)",
                "walks.hardest($period)"
            ],
            resolve: { param, registry in self.resolveWalksSummaryPeriod(param, registry) }
        )
    }

    private func resolveWalksSummaryPeriod(_ param: String?, _ registry: FactResolverRegistry) -> FactValue {
        guard let period = param else {
            return .missing(reason: .invalidParameter, detail: "missing period arg")
        }
        let specs: [(String, String)] = [
            ("count", "walks.count(\(period))"),
            ("total_distance_m", "walks.total_distance_m(\(period))"),
            ("total_trimp", "walks.total_trimp(\(period))"),
            ("hardest", "walks.hardest(\(period))")
        ]
        let children = specs.map { ($0.1, registry.resolve($0.1)) }
        return CompositeResult.recordFromChildren(children)
    }

    private var recoveryTodayFullEntry: FactEntry {
        .composite(
            key: "recovery.today.full",
            description: "Everything about today's recovery in one call: recovery score, last night's sleep record, last night's HRV record, last night's vitals. Use this at the start of any 'how am I today?' / 'should I train hard?' / 'what's my recovery?' conversation. "
                + CompositeResult.bundleShapeSentence,
            valueType: "Record",
            dependencies: [
                "recovery.score.latest",
                "sleep.latest",
                "hrv.latest",
                "vitals.latest"
            ],
            resolve: { _, registry in self.resolveRecoveryTodayFull(registry) }
        )
    }

    private func resolveRecoveryTodayFull(_ registry: FactResolverRegistry) -> FactValue {
        let keys = [
            "recovery.score.latest",
            "sleep.latest",
            "hrv.latest",
            "vitals.latest"
        ]
        let children = keys.map { ($0, registry.resolve($0)) }
        return CompositeResult.recordFromChildren(children)
    }

    private var recoveryWeekSummaryEntry: FactEntry {
        .composite(
            key: "recovery.week.summary",
            description: "Last 7 days of recovery: daily recovery scores + sleep records + HRV records. Use for 'how's my week been?' / 'have I been recovering?' / 'is there a trend?'. " + CompositeResult.bundleShapeSentence,
            valueType: "Record",
            dependencies: [
                "recovery.score.recent(last_7d)",
                "sleep.recent(last_7d)",
                "hrv.recent(last_7d)"
            ],
            resolve: { _, registry in
                let keys = [
                    "recovery.score.recent(last_7d)",
                    "sleep.recent(last_7d)",
                    "hrv.recent(last_7d)"
                ]
                let children = keys.map { ($0, registry.resolve($0)) }
                return CompositeResult.recordFromChildren(children)
            }
        )
    }
}

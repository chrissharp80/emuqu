import Foundation

// The session.* namespace: one overnight recording as a record, by date,
// ordinal or id. The workout record it shares with workout.* and walks.* is in
// `SessionNamespace+WorkoutRecord.swift`.

// MARK: - session.* namespace

/// One recorded overnight session as a single record: identity and timing,
/// the HRV analysis, the recovery score, sleep and vitals. Overnights only;
/// workouts are `workout.*`, and naps and quick readings come through
/// `hrv.*` / `sleep.*`, which label them by `session_type`.
///
/// Days follow the midpoint rule `hrv.by_date`, `sleep.by_date` and
/// `recovery.score.by_date` use. Within a day the main recording comes
/// first: a reliable recording before a partial one, then the longest. So
/// `session.by_date(D)` is the night those return for D whenever D has a
/// reliable overnight; when it has none, they fall back to a nap or quick
/// reading (or nothing) while this returns the partial night.
struct SessionNamespace: FactNamespaceResolver {
    let namespace = "session"
    let archive: FactArchive
    let settings: @Sendable () -> UserSettings
    /// The moment periods are read back from, read on each resolve.
    let now: @Sendable () -> Date

    /// Metadata-only: whether any overnight exists, and the range of their
    /// start dates. Reads the in-memory archive index — no disk I/O, no
    /// HealthKit call — which satisfies the synchronous, metadata-only
    /// `availability` contract.
    func overnightAvailability() -> Availability {
        let dates = archive.entries.filter { $0.sessionType == .overnight }.map(\.date)
        guard let earliest = dates.min(), let latest = dates.max() else { return .unavailable }
        return Availability(hasData: true, validRange: earliest ... latest, lastUpdated: latest)
    }

    /// Every overnight: newest local day first, and within a day reliable
    /// before partial, then longest first.
    func overnightEntries() -> [SessionArchiveEntry] {
        let calendar = Calendar.current
        return archive.entries
            .filter { $0.sessionType == .overnight }
            .sorted { Self.precedes($0, $1, calendar: calendar) }
    }

    private static func precedes(_ lhs: SessionArchiveEntry, _ rhs: SessionArchiveEntry, calendar: Calendar) -> Bool {
        let lhsDay = day(of: lhs, calendar: calendar)
        let rhsDay = day(of: rhs, calendar: calendar)
        if lhsDay != rhsDay { return lhsDay > rhsDay }
        if lhs.isReliableForHRVAggregates != rhs.isReliableForHRVAggregates { return lhs.isReliableForHRVAggregates }
        return OvernightArchive.duration(of: lhs) > OvernightArchive.duration(of: rhs)
    }

    static func day(of entry: SessionArchiveEntry, calendar: Calendar) -> Date {
        calendar.startOfDay(for: OvernightArchive.midpoint(of: entry))
    }

    /// The newest reliable overnight, or the newest overnight of any quality
    /// when none is reliable. `hrv.latest` / `sleep.latest` report the same
    /// night unless a nap or quick reading is on a newer day (they then
    /// report that reading), and report nothing when no reading is reliable.
    private func latestEntry() -> SessionArchiveEntry? {
        let entries = overnightEntries()
        return entries.first { $0.isReliableForHRVAggregates } ?? entries.first
    }

    private func entry(atOrdinal n: Int) -> SessionArchiveEntry? {
        let entries = overnightEntries()
        return entries.indices.contains(n) ? entries[n] : nil
    }

    /// The main overnight filed under that local day.
    private func entry(onDate iso: String) -> SessionArchiveEntry? {
        guard let target = FactLocalDay.formatter().date(from: iso) else { return nil }
        let calendar = Calendar.current
        return overnightEntries().first { calendar.isDate(Self.day(of: $0, calendar: calendar), inSameDayAs: target) }
    }

    var entries: [FactEntry] {
        return [
            sessionLatestEntry,
            sessionLatestIdEntry,
            sessionLatestDateEntry,
            sessionByOrdinalNEntry,
            sessionByIdIdEntry,
            sessionByDateDateEntry,
            sessionRecentPeriodEntry
        ]
    }

    // --- latest convenience ---
    private var sessionLatestEntry: FactEntry {
        .fixed(
            key: "session.latest",
            description: """
            The latest overnight session as one record — the newest reliable night (a partial recording only when no night is reliable; check reliable_for_trends). Overnights only: when a nap or quick reading is newer, hrv.latest and \
            sleep.latest report that reading instead. \(Self.overnightFieldsSentence) The nested sleep and vitals are the snapshots saved when the night was accepted; when they say there is no snapshot (night not yet \
            accepted, or synced late), sleep.latest / vitals.latest read HealthKit live for the latest night.
            """,
            valueType: "Record",
            availability: { self.overnightAvailability() },
            resolve: { self.record(for: self.latestEntry()) }
        )
    }

    private var sessionLatestIdEntry: FactEntry {
        .fixed(
            key: "session.latest.id",
            description: "UUID of the latest overnight session (the one session.latest returns).",
            valueType: "String",
            availability: { self.overnightAvailability() },
            resolve: { .from(self.latestEntry()?.sessionId.uuidString) }
        )
    }

    private var sessionLatestDateEntry: FactEntry {
        .fixed(
            key: "session.latest.date",
            description: "Start date of the latest overnight session (the one session.latest returns).",
            valueType: "Date",
            availability: { self.overnightAvailability() },
            resolve: { .from(self.latestEntry()?.date) }
        )
    }

    // --- parameterized: session.by_ordinal(N).* ---
    private var sessionByOrdinalNEntry: FactEntry {
        .parameterized(
            pattern: "session.by_ordinal($n)",
            paramExample: "0",
            description: """
            An overnight session by recency (0 = newest night, 1 = the one before, …), including partial recordings, which come after the night's main recording. Same record as session.latest; tail tokens reach any field, e.g. \
            session.by_ordinal(2).hrv.rmssd_ms. session.recent lists each night's ordinal. \(Self.overnightFieldsSentence)
            """,
            availability: { self.overnightAvailability() },
            resolve: { param, tail in
                do throws(FactArgumentError) {
                    let n = try FactNumericArgument.ordinal.integer(param)
                    return Self.field(of: self.record(for: self.entry(atOrdinal: n)), tail: tail)
                } catch {
                    return error.factValue
                }
            }
        )
    }

    private var sessionByIdIdEntry: FactEntry {
        .parameterized(
            pattern: "session.by_id($id)",
            paramExample: "A43B2C4F-0000-4000-8000-000000000000",
            description: """
            An overnight session by UUID (the id session.recent and session.latest give). A workout UUID is answered with the workout.by_id key that reads it; a nap or quick-reading UUID with the tool to use instead. \
            Tail tokens reach any field. \(Self.overnightFieldsSentence)
            """,
            availability: { self.overnightAvailability() },
            resolve: { param, tail in self.resolveByID(param, tail: tail) }
        )
    }

    private var sessionByDateDateEntry: FactEntry {
        .parameterized(
            pattern: "session.by_date($date)",
            paramExample: "2026-04-21",
            description: """
            The overnight session filed under a local date (yyyy-MM-dd): the night whose midpoint falls on that day, so '2026-04-21' is the night ending that morning. When that day has a reliable overnight it is the night hrv.by_date \
            and sleep.by_date return; when it has only a partial recording this returns the partial (reliable_for_trends false) while those return a nap, a quick reading or nothing. When overnights_that_day is above 1, the others are \
            reachable through session.by_ordinal. Any date back to the first recording; to compare two nights ('how does tonight compare with February 20'), call it once per date. \(Self.overnightFieldsSentence)
            """,
            availability: { self.overnightAvailability() },
            resolve: { param, tail in self.resolveByDate(param, tail: tail) }
        )
    }

    /// A malformed date is the caller's error, not a night without data.
    private func resolveByDate(_ iso: String, tail: FactKey?) -> FactValue {
        guard FactLocalDay.formatter().date(from: iso) != nil else {
            return .missing(reason: .invalidParameter, detail: "expected yyyy-MM-dd, got '\(iso)'")
        }
        return Self.field(of: record(for: entry(onDate: iso)), tail: tail)
    }

    /// Only an overnight's UUID resolves; any other session type names the
    /// lookup that does cover it rather than returning a record of the wrong
    /// shape.
    private func resolveByID(_ idString: String, tail: FactKey?) -> FactValue {
        guard let uuid = UUID(uuidString: idString) else {
            return .missing(reason: .invalidParameter, detail: "expected a session UUID, got '\(idString)'")
        }
        guard let entry = archive.entries.first(where: { $0.sessionId == uuid }) else {
            return .missing(reason: .notRecorded, detail: "session not found")
        }
        guard entry.sessionType == .overnight else {
            return .missing(reason: .invalidParameter, detail: Self.wrongTypeDetail(idString, entry: entry))
        }
        return Self.field(of: record(for: entry), tail: tail)
    }

    private static func wrongTypeDetail(_ idString: String, entry: SessionArchiveEntry) -> String {
        let day = FactLocalDay.formatter().string(from: entry.date)
        let instead = entry.sessionType == .workout
            ? "lookup_fact with key 'workout.by_id(\(idString))', the get_workout record of exactly this workout (workout.by_date(\(day)) can return another workout that day)"
            : "get_hrv with which='recent' (hrv.recent), whose items carry session_type"
        return "\(idString) is a \(entry.sessionType.rawValue) session; get_session (session.*) reads overnights only. Use \(instead)"
    }

    // MARK: Overnight record

    /// The night as one record. The nested records are built by the same
    /// builders `hrv.*`, `recovery.*`, `sleep.by_date` and `vitals.by_date`
    /// use for this session. Sleep and vitals are the accepted-night
    /// snapshots: `sleep.latest` and `vitals.latest` also fall back to a live
    /// HealthKit read when the snapshot is missing, which this does not.
    private func record(for entry: SessionArchiveEntry?) -> FactValue {
        guard let entry, let session = archive.retrieveLightweightOrLog(entry.sessionId) else {
            return .missing(reason: .notRecorded, detail: "no overnight session matched")
        }
        let cfg = settings()
        var fields = Self.overnightIdentityFields(session)
        fields["overnights_that_day"] = .integer(overnightsSharingDay(with: entry))
        fields["hrv"] = HRVNamespace.hrvRecord(for: session, archive: archive)
        fields["recovery"] = RecoveryNamespace.scoreRecord(for: session)
        fields["sleep"] = SleepNamespace.sleepRecord(for: session, userAge: archive.ageOnNight(of: session, settings: cfg), typicalSleepHours: cfg.typicalSleepHours)
        fields["vitals"] = VitalsNamespace.vitalsRecord(for: session)
        return .record(fields)
    }

    private static func overnightIdentityFields(_ session: HRVSession) -> [String: FactValue] {
        let identity: [String: FactValue] = [
            "id": .string(session.id.uuidString),
            "session_type": .string(session.sessionType.rawValue),
            "date": .date(session.startDate),
            "end_date": .from(session.endDate),
            "duration_sec": .from(session.duration.map { Int($0) }),
            "mean_hr_bpm": .from(session.meanHR.map { Int($0.rounded()) }),
            "data_quality": .from(session.hrvDataQuality?.rawValue),
            "reliable_for_trends": .boolean(session.isReliableForHRVAggregates)
        ]
        return identity.merging(overnightProvenanceFields(session)) { current, _ in current }
    }

    private func overnightsSharingDay(with entry: SessionArchiveEntry) -> Int {
        let calendar = Calendar.current
        let day = Self.day(of: entry, calendar: calendar)
        return overnightEntries().filter { Self.day(of: $0, calendar: calendar) == day }.count
    }

    /// Walks `tail` down `record`, one field per step; with no tail, the whole
    /// record. Shared by the overnight record here and the workout record
    /// below.
    nonisolated static func field(of record: FactValue, tail: FactKey?) -> FactValue {
        guard let tail, case .record = record else { return record }
        let tokens = tail.tokens
        var cursor = record
        var index = 0
        while index < tokens.count {
            guard case .record(let dict) = cursor else {
                return .missing(reason: .invalidParameter, detail: "cannot descend into non-record at '\(tokens[index].rendered)'")
            }
            guard let step = fieldStep(dict, tokens: tokens, at: index) else {
                return .missing(reason: .invalidParameter, detail: "no field '\(tokens[index].rendered)' on session record")
            }
            cursor = step.value
            index += step.tokensUsed
        }
        return cursor
    }
}

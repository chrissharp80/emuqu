// Availability and lookups over overnight sessions, shared by the sleep, hrv,
// vitals and recovery namespaces.

import CoreLocation
import CoreMotion
import Foundation
import os

/// Overnight sessions are the app's primary HRV + sleep + vitals surface.
/// Four namespaces (sleep, hrv, vitals, recovery) all read from them,
/// so their availability / lookup helpers live here to avoid duplication.
enum OvernightArchive {
    /// Session types that carry an HRV analysis the assistant can reason
    /// about. Naps and quick spot-checks run the same analysis pipeline, so
    /// they count toward availability: a user whose only reading is a quick
    /// one still gets the `hrv.*` tools. The single-reading lookups below
    /// prefer the overnight, the way the dashboard does, and every record
    /// carries `session_type` so the model can tell a nap or quick reading
    /// from a night.
    private static let hrvBearingTypes: Set<SessionType> = [.overnight, .nap, .quick]

    /// Earliest + latest HRV-bearing-session date, or nil when none exist.
    /// Availability closures read this to gate the schema — no sessions of
    /// any HRV-bearing type means all four `hrv.*` / `sleep.*` / `vitals.*` /
    /// `recovery.*` namespaces vanish from the tool catalog.
    static func availability(_ archive: FactArchive) -> Availability {
        let dates = archive.entries
            .filter { hrvBearingTypes.contains($0.sessionType) }
            .map(\.date)
        guard let earliest = dates.min(), let latest = dates.max() else {
            return .unavailable
        }
        return Availability(hasData: true, validRange: earliest ... latest, lastUpdated: latest)
    }

    /// The reading the dashboard would headline: on the most recent local
    /// day (midpoint rule) with a reliable reading, the longest overnight,
    /// else the longest nap or quick reading. `.insufficient` / `.preSleep`
    /// partials never qualify. `scoredOnly` keeps only readings with a
    /// recovery score, which quick readings never get, so the recovery facts
    /// agree with the ring.
    static func latest(_ archive: FactArchive, scoredOnly: Bool = false) -> HRVSession? {
        let candidates = reliableEntries(archive, scoredOnly: scoredOnly)
        let cal = Calendar.current
        guard let latestDay = candidates.map({ cal.startOfDay(for: midpoint(of: $0)) }).max() else { return nil }
        let sameDay = candidates.filter { cal.isDate(midpoint(of: $0), inSameDayAs: latestDay) }
        return representative(of: sameDay).flatMap { archive.retrieveLightweightOrLog($0.sessionId) }
    }

    /// Look up an HRV-bearing session by local calendar date using the
    /// midpoint-in-day rule: a session is assigned to the
    /// local day its midpoint falls in. This matches how users refer to
    /// "Tuesday's sleep" — it started Monday night but covers Tuesday.
    /// Same selection as `latest` within that day.
    static func byDate(_ iso: String, archive: FactArchive, scoredOnly: Bool = false) -> HRVSession? {
        guard let target = FactLocalDay.formatter().date(from: iso) else { return nil }
        let cal = Calendar.current
        let sameDay = reliableEntries(archive, scoredOnly: scoredOnly)
            .filter { cal.isDate(midpoint(of: $0), inSameDayAs: target) }
        return representative(of: sameDay).flatMap { archive.retrieveLightweightOrLog($0.sessionId) }
    }

    /// Every HRV-bearing reading filed under that local day (midpoint rule),
    /// in the order they were recorded: the overnight, naps and quick
    /// readings, the unreliable ones (`.insufficient` / `.preSleep`)
    /// included, so a reading the day's headline leaves out is still
    /// reachable. [] for a date that does not parse.
    static func readings(on iso: String, archive: FactArchive) -> [SessionArchiveEntry] {
        guard let target = FactLocalDay.formatter().date(from: iso) else { return [] }
        let cal = Calendar.current
        return archive.entries
            .filter { hrvBearingTypes.contains($0.sessionType) && cal.isDate(midpoint(of: $0), inSameDayAs: target) }
            .sorted { $0.date < $1.date }
    }

    /// The day's reading `byDate` would pick, else, on a day with no reliable
    /// one, its representative unreliable reading: the user's morning
    /// feeling and notes are kept on a partial night too.
    static func anyByDate(_ iso: String, archive: FactArchive, scoredOnly: Bool = false) -> HRVSession? {
        byDate(iso, archive: archive, scoredOnly: scoredOnly)
            ?? representative(of: readings(on: iso, archive: archive)).flatMap { archive.retrieveLightweightOrLog($0.sessionId) }
    }

    /// Every reliable reading in the period, newest first. Lists keep naps
    /// and quick readings; each record's `session_type` labels them. Same
    /// midpoint rule as `byDate`: on the start date, last night began
    /// yesterday and "today" came back empty beside this morning's score.
    /// An unknown period gives []; callers reject it first with
    /// `PeriodParser.invalidPeriod` so the model is not told the user has
    /// no data.
    static func inPeriod(_ period: String, now: Date, archive: FactArchive, types: Set<SessionType>? = nil) -> [HRVSession] {
        guard let interval = PeriodParser.interval(for: period, now: now) else { return [] }
        let allowed = types ?? hrvBearingTypes
        return reliableEntries(archive, scoredOnly: false)
            .filter { allowed.contains($0.sessionType) && interval.containsBeforeEnd(midpoint(of: $0)) }
            .sorted { $0.date > $1.date }
            .compactMap { archive.retrieveLightweightOrLog($0.sessionId) }
    }

    /// Adds `session_type` to a record so a nap or quick reading is never
    /// mistaken for a night. Non-record values pass through unchanged.
    /// The record with its session type, the day it is filed under (its
    /// midpoint's, as by_date reads it) and the day the recording ended.
    static func labeled(_ value: FactValue, _ session: HRVSession) -> FactValue {
        guard case .record(var fields) = value else { return value }
        let end = max(session.endDate ?? session.startDate, session.startDate)
        let formatter = FactLocalDay.formatter()
        fields["session_type"] = .string(session.sessionType.rawValue)
        fields["day"] = .string(formatter.string(from: session.startDate.addingTimeInterval(end.timeIntervalSince(session.startDate) / 2)))
        fields["woke_on"] = .string(formatter.string(from: end))
        if DemoSessionSeeder.isSampleData(session.tags) { fields["sample_data"] = .boolean(true) }
        return .record(fields)
    }

    private static func reliableEntries(_ archive: FactArchive, scoredOnly: Bool) -> [SessionArchiveEntry] {
        archive.entries.filter {
            hrvBearingTypes.contains($0.sessionType) && $0.isReliableForHRVAggregates
                && (!scoredOnly || $0.recoveryScore != nil)
        }
    }

    /// The longest overnight, else the longest other reading. Longest, not
    /// newest: a 22-minute partial must not beat the real night.
    private static func representative(of entries: [SessionArchiveEntry]) -> SessionArchiveEntry? {
        let overnights = entries.filter { $0.sessionType == .overnight }
        let pool = overnights.isEmpty ? entries : overnights
        return pool.max { duration(of: $0) < duration(of: $1) }
    }

    static func duration(of entry: SessionArchiveEntry) -> TimeInterval {
        max(0, (entry.endDate ?? entry.date).timeIntervalSince(entry.date))
    }

    static func midpoint(of entry: SessionArchiveEntry) -> Date {
        entry.date.addingTimeInterval(duration(of: entry) / 2)
    }
}

import CoreLocation
import CoreMotion
import Foundation
import os

// MARK: - sleep.* namespace
//
// Sleep data lives on `HRVSession.sleepSnapshot` for overnight sessions.
// Exposes last-night convenience, historic by-date lookup, and recent-N
// listing so the AI can answer both "how did I sleep?" and "how did I
// sleep last Tuesday compared to the week before?" without guesswork.

struct SleepNamespace: FactNamespaceResolver {
    let namespace = "sleep"
    let services: FactServices
    let archive: FactArchive
    let settings: @Sendable () -> UserSettings

    /// Build a sleep record for one session. Keys map 1:1 to fields on
    /// `SleepData` and are snake-cased for JSON consumption.
    ///
    /// efficiency_percent is already on 0–100 scale (matches the source
    /// `SleepData.sleepEfficiency`); the AssistantContext seam divides by
    /// 100 for Apple's compact render, but for tool results the model is
    /// easier to read when percent means percent. It is left out for a night
    /// whose wake was not measured (`SleepData.measuredSleepEfficiency`).
    ///
    /// The source is the frozen `sleepSnapshot` OR a live HealthKit read
    /// (see `sleepRecordAsync`). Same shape either way — `data_source` tells
    /// the model when the numbers came from a LIVE read because the night
    /// hadn't been accepted (or synced late), so it can say "based on your
    /// synced sleep, not yet locked into today's score."
    private static func sleepRecordFromData(_ sleep: SleepData, session: HRVSession, userAge: Int?, typicalSleepHours: Double, live: Bool) -> FactValue {
        var record: [String: FactValue] = [
            "date": .date(session.startDate),
            "total_sleep_minutes": .integer(sleep.nightSleepMinutes),
            "in_bed_minutes": .integer(sleep.inBedMinutes),
            "awake_minutes": .integer(sleep.awakeMinutes)
        ]
        if let efficiency = sleep.measuredSleepEfficiency { record["efficiency_percent"] = .double(efficiency) }
        if let deep = sleep.deepSleepMinutes { record["deep_minutes"] = .integer(deep) }
        if let rem = sleep.remSleepMinutes { record["rem_minutes"] = .integer(rem) }
        if let latency = sleep.sleepLatencyMinutes { record["latency_minutes"] = .integer(latency) }
        record.merge(
            sleepScienceFields(sleep, userAge: userAge, typicalSleepHours: typicalSleepHours)
        ) { current, _ in current }
        record.merge(sleepTimingFields(sleep)) { current, _ in current }
        record.merge(heartRateQualityFields(sleep)) { current, _ in current }
        if live { record["data_source"] = .string("live_healthkit_pending_acceptance") }
        return .record(record)
    }

    /// Sleep-science layer (SleepScienceAnalyzer) — the fragmentation,
    /// cycles, architecture, and enhanced 0–100 quality score the app's
    /// Sleep detail screen shows. Pure computation over the stored stages,
    /// so it's free to include on every sleep read. `age_norms` fields appear
    /// only when the user set a birthday.
    private static func sleepScienceFields(
        _ sleep: SleepData,
        userAge: Int?,
        typicalSleepHours: Double
    ) -> [String: FactValue] {
        guard let sci = SleepScienceAnalyzer.analyze(
            sleepData: sleep, userAge: userAge, typicalSleepHours: typicalSleepHours
        ) else { return [:] }
        var out: [String: FactValue] = [
            "fragmentation_index": .double(sci.fragmentationIndex),
            "awakening_count": .integer(sci.awakeningCount),
            "sleep_cycles": .integer(sci.cycleCount),
            "architecture_score": .double(sci.architecture.architectureScore),
            "deep_front_loaded": .boolean(sci.architecture.deepFrontLoaded),
            "rem_back_loaded": .boolean(sci.architecture.remBackLoaded),
            "enhanced_sleep_score": .double(sci.enhancedScore)
        ]
        if let norms = sci.ageNorms {
            out["deep_in_expected_range"] = .boolean(norms.isDeepInRange)
            out["rem_in_expected_range"] = .boolean(norms.isREMInRange)
        }
        return out
    }

    /// Snapshot path (sync) — used by by_date / recent.
    static func sleepRecord(for session: HRVSession?, userAge: Int?, typicalSleepHours: Double) -> FactValue {
        guard let session else { return .missing(reason: .notRecorded, detail: "no overnight session matched") }
        guard let sleep = session.sleepSnapshot else { return .missing(reason: .notRecorded, detail: "session has no sleep snapshot") }
        let record = sleepRecordFromData(sleep, session: session, userAge: userAge, typicalSleepHours: typicalSleepHours, live: false)
        return OvernightArchive.labeled(record, session)
    }

    /// Snapshot-first, else a LIVE HealthKit read. The frozen `sleepSnapshot`
    /// is written at morning acceptance; before that (un-accepted night) or
    /// when the Watch synced sleep AFTER acceptance, the snapshot is nil and
    /// the app's own HealthKit data still has the night. Rather than answer
    /// "no sleep", fetch it live (cache-warm by morning via the sleep observer)
    /// so the assistant reflects the app's truth.
    private func sleepRecordAsync(for session: HRVSession?, userAge: Int?, typicalSleepHours: Double) async -> FactValue {
        guard let session else { return .missing(reason: .notRecorded, detail: "no overnight session matched") }
        if session.sleepSnapshot != nil {
            return Self.sleepRecord(for: session, userAge: userAge, typicalSleepHours: typicalSleepHours)
        }
        guard let queries = services.healthKitManager?.sleepQueries else { return AppleHealthWithheld.answer("Sleep") }
        let start = session.startDate, end = session.endDate ?? services.now
        return await Self.sleepRecordFromRead(session: session, userAge: userAge, typicalSleepHours: typicalSleepHours) {
            try await queries.fetchSleepData(for: start, recordingEnd: end)
        }
    }

    /// The live sleep record `read` returns, labeled with `session`. A night
    /// Health has no sleep for, or a read Health answered with none
    /// (`HealthFactAnswer`), is `.notRecorded`; any other failure and a read
    /// that does not finish within `timeout` are unanswered
    /// (`.notYetComputed`), never "no sleep".
    static func sleepRecordFromRead(
        session: HRVSession, userAge: Int?, typicalSleepHours: Double,
        timeout: AssistantTimeout = .healthKitHistory,
        read: @escaping @Sendable () async throws -> SleepData
    ) async -> FactValue {
        let noSleep = "no sleep snapshot and HealthKit returned no sleep for that window"
        switch await HealthFactAnswer.boundedRead(within: timeout, read) {
        case nil: return HealthFactAnswer.unanswered
        case let .failure(error)?: return HealthFactAnswer.missing(forFailure: error, noneDetail: noSleep)
        case let .success(data)?:
            guard data.nightSleepMinutes > 0 else { return .missing(reason: .notRecorded, detail: noSleep) }
            let record = sleepRecordFromData(data, session: session, userAge: userAge, typicalSleepHours: typicalSleepHours, live: true)
            return OvernightArchive.labeled(record, session)
        }
    }

    var entries: [FactEntry] {
        return [
            sleepLatestEntry,
            sleepByDateDateEntry,
            sleepRecentPeriodEntry
        ]
    }

    private var sleepByDateDateEntry: FactEntry {
        .parameterized(
            pattern: "sleep.by_date($date)",
            paramExample: "2026-04-21",
            description: """
            Sleep record for a specific local date (yyyy-MM-dd). Uses the midpoint-in-day rule — a session spanning midnight is assigned to the local day its midpoint falls in, \
            so 'Tuesday's sleep' is the night that ends Tuesday morning, not the one that started Tuesday. Answers 'what time did I go to bed on February 20', 'when did I fall asleep', 'what was my wake time', \
            'how much core sleep', 'did I nap': sleep_start_iso is when the user fell asleep, sleep_end_iso the wake time, in_bed_start_iso the bedtime (got into bed), segment_count how many pieces the night split into, \
            nap_minutes the daytime nap counted toward that day, and the heart-rate sleep read (avg_sleep_rmssd_ms, min_sleep_hr_bpm, avg_sleep_hr_bpm, restorative_minutes, restorative_ratio 0-1) where RR data was recorded. \
            \(RecordFields.sentence(RecordFields.sleep, except: ["data_source"]))
            """,
            availability: { OvernightArchive.availability(self.archive) },
            resolve: { param, _ in
                let (cfg, night) = (self.settings(), OvernightArchive.byDate(param, archive: self.archive))
                return Self.sleepRecord(for: night, userAge: self.archive.ageOnNight(of: night, settings: cfg), typicalSleepHours: cfg.typicalSleepHours)
            }
        )
    }

    private var sleepRecentPeriodEntry: FactEntry {
        .parameterized(
            pattern: "sleep.recent($period)",
            paramExample: "last_7d",
            description: """
            Night-by-night sleep over a period (last_7d / last_14d / last_30d / last_90d / all_time): one record per night or nap, most recent first; session_type says which. Use for sleep across several nights \
            ('how much deep sleep did I get each night this week', 'my average sleep this month', 'what time did I go to bed each night', 'my bedtime and wake time this week', 'when did I fall asleep'). Same record as sleep.latest: \
            in_bed_start_iso is the bedtime, sleep_start_iso when the user fell asleep, sleep_end_iso the wake time. \(RecordFields.sentence(RecordFields.sleep, except: ["data_source"]))
            """,
            availability: { OvernightArchive.availability(self.archive) },
            resolve: { param, _ in
                let now = self.services.now
                if let invalid = PeriodParser.invalidPeriod(param, now: now) { return invalid }
                let sessions = OvernightArchive.inPeriod(param, now: now, archive: self.archive, types: [.overnight, .nap])
                guard !sessions.isEmpty else {
                    return .missing(reason: .notRecorded, detail: "no overnight sessions in period")
                }
                let cfg = self.settings()
                return .list(sessions.map { Self.sleepRecord(for: $0, userAge: self.archive.ageOnNight(of: $0, settings: cfg), typicalSleepHours: cfg.typicalSleepHours) })
            }
        )
    }

    private var sleepLatestEntry: FactEntry {
        .fixed(
            key: "sleep.latest",
            description: """
            Last overnight sleep as a record: total_sleep_minutes, in_bed_minutes, efficiency_percent (0–100; absent when the night's wake was not measured), \
            awake_minutes, deep_minutes, rem_minutes, latency_minutes, PLUS the sleep-science layer the app's Sleep detail screen shows \
            — fragmentation_index, awakening_count, sleep_cycles, architecture_score, deep_front_loaded, rem_back_loaded, enhanced_sleep_score (0–100), and deep/rem_in_expected_range (age-adjusted). If last night hasn't been accepted \
            yet (or HealthKit synced sleep after acceptance), this falls back to a LIVE HealthKit read and marks data_source=live_healthkit_pending_acceptance — so 'how did I sleep last night?' answers even before the morning results \
            are opened. Use for 'how did I sleep?', 'was my sleep fragmented?', 'how many cycles?', 'was my sleep architecture healthy?', 'what time did I go to bed', 'when did I fall asleep', 'what was my wake time'. \
            Bedtime is in_bed_start_iso, fell asleep is sleep_start_iso, wake time is sleep_end_iso; also core_minutes, nap_minutes, segment_count and the heart-rate sleep read (avg_sleep_rmssd_ms, min_sleep_hr_bpm, \
            avg_sleep_hr_bpm, restorative_minutes, restorative_ratio). For several nights use sleep.recent. \
            \(RecordFields.sentence(RecordFields.sleep))
            """,
            valueType: "Record",
            availability: { OvernightArchive.availability(self.archive) },
            body: .awaitable {
                let (cfg, night) = (self.settings(), OvernightArchive.latest(self.archive))
                return await self.sleepRecordAsync(for: night, userAge: self.archive.ageOnNight(of: night, settings: cfg), typicalSleepHours: cfg.typicalSleepHours)
            }
        )
    }
}

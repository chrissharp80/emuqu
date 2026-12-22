// The vitals.* namespace: respiratory rate, SpO2, wrist temperature and
// resting heart rate from overnight sessions.

import CoreLocation
import CoreMotion
import Foundation
import os

// MARK: - vitals.* namespace
//
// Respiratory rate, SpO2, wrist temperature, resting HR — from the
// RecoveryVitals snapshot on overnight sessions.

struct VitalsNamespace: FactNamespaceResolver {
    let namespace = "vitals"
    let services: FactServices
    let archive: FactArchive

    nonisolated static func vitalsRecordFromData(_ v: RecoveryVitals, date: Date, live: Bool) -> FactValue {
        var record: [String: FactValue] = ["date": .date(date)]
        if let rr = v.respiratoryRate { record["respiratory_rate_bpm"] = .double(rr) }
        if let rrb = v.respiratoryRateBaseline { record["respiratory_rate_baseline_bpm"] = .double(rrb) }
        if let dev = v.respiratoryDeviation { record["respiratory_deviation_bpm"] = .double(dev) }
        if let spo2 = v.oxygenSaturation { record["oxygen_saturation_percent"] = .double(spo2) }
        if let spo2min = v.oxygenSaturationMin { record["oxygen_saturation_min_percent"] = .double(spo2min) }
        // Tonight minus the personal baseline. The raw reading and baseline
        // are offsets from a population 36.5 °C, so neither is passed on.
        if let temp = v.wristTemperatureDeviation { record["wrist_temperature_deviation_c"] = .double(temp) }
        if let rhr = v.restingHeartRate { record["resting_heart_rate_bpm"] = .double(rhr) }
        record["status"] = .string({
            switch v.status {
            case .normal: "normal"
            case .elevated: "elevated"
            case .warning: "warning"
            }
        }())
        if live { record["data_source"] = .string("live_healthkit_pending_acceptance") }
        return .record(record)
    }

    /// Snapshot path (sync) — used by by_date.
    static func vitalsRecord(for session: HRVSession?) -> FactValue {
        guard let session else { return .missing(reason: .notRecorded, detail: "no overnight session matched") }
        guard let v = session.vitalsSnapshot, !v.isEmpty else {
            return .missing(reason: .notRecorded, detail: "session has no vitals recorded")
        }
        return OvernightArchive.labeled(vitalsRecordFromData(v, date: session.startDate, live: false), session)
    }

    /// The stored snapshot, completed from a LIVE HealthKit read when it
    /// lacks a field Health could supply. Vitals (SpO2 / respiration / wrist
    /// temp) frequently sync minutes-to-hours AFTER acceptance, so the frozen
    /// snapshot can be empty or partial even when HealthKit already has the
    /// rest.
    private func vitalsRecordAsync(for session: HRVSession?) async -> FactValue {
        guard let health = services.healthKitManager else { return AppleHealthWithheld.answer("Overnight vitals") }
        return await Self.completedVitalsRecord(for: session) { ref in
            await health.vitals.fetchRecoveryVitals(relativeTo: ref)
        }
    }

    var entries: [FactEntry] {
        return [
            vitalsLatestEntry,
            vitalsByDateDateEntry,
            vitalsRecentPeriodEntry,
            // "What's my heart rate right now" outside a workout: the newest
            // HealthKit HR sample from the last 10 minutes.
            vitalsHrNowEntry
        ]
    }

    private var vitalsByDateDateEntry: FactEntry {
        .parameterized(
            pattern: "vitals.by_date($date)",
            paramExample: "2026-04-21",
            description: "Vitals record for a specific local date (yyyy-MM-dd). " + RecordFields.sentence(RecordFields.vitals, except: ["data_source"]),
            availability: { OvernightArchive.availability(self.archive) },
            resolve: { param, _ in
                Self.vitalsRecord(for: OvernightArchive.byDate(param, archive: self.archive))
            }
        )
    }

    private var vitalsRecentPeriodEntry: FactEntry {
        .parameterized(
            pattern: "vitals.recent($period)",
            paramExample: "last_7d",
            description: """
            Night-by-night vitals over a period: one record per overnight, most recent first. Use for resting heart rate, respiratory rate, SpO2 or wrist temperature across several nights \
            ('my resting heart rate this week', 'has my breathing rate been up lately'). Nights without a saved vitals snapshot are left out. \
            \(RecordFields.sentence(RecordFields.vitals, except: ["data_source"]))
            """,
            availability: { OvernightArchive.availability(self.archive) },
            resolve: { param, _ in self.vitalsRecentPeriod(param) }
        )
    }

    /// One vitals record per overnight in `param`'s period, most recent first; nights without vitals left out.
    private func vitalsRecentPeriod(_ param: String) -> FactValue {
        let now = services.now
        if let invalid = PeriodParser.invalidPeriod(param, now: now) { return invalid }
        let records = OvernightArchive.inPeriod(param, now: now, archive: archive, types: [.overnight])
            .filter { $0.vitalsSnapshot?.isEmpty == false }
            .map(Self.vitalsRecord(for:))
        guard !records.isEmpty else { return .missing(reason: .notRecorded, detail: "no overnight vitals in period") }
        return .list(records)
    }

    private var vitalsLatestEntry: FactEntry {
        .fixed(
            key: "vitals.latest",
            description: """
            Latest overnight vitals: respiratory rate, SpO2, wrist temperature (deviation from baseline), resting HR. Includes baselines and a status flag (normal/elevated/warning) \
            for readings above the personal baseline. The flag is not evidence of illness; the usual causes are training, alcohol, heat and stress. Falls back \
            to a LIVE HealthKit read (data_source=live_healthkit_pending_acceptance) when the night isn't accepted yet or vitals synced late. For several nights use vitals.recent. \
            \(RecordFields.sentence(RecordFields.vitals))
            """,
            valueType: "Record",
            availability: { OvernightArchive.availability(self.archive) },
            body: .awaitable { await self.vitalsRecordAsync(for: OvernightArchive.latest(self.archive)) }
        )
    }

    private var vitalsHrNowEntry: FactEntry {
        .fixedAsync(
            key: "vitals.hr_now",
            description: """
            Most recent heart-rate reading from any source (Apple Watch, chest strap, or the live workout pipeline), via HealthKit. Use this when the user asks 'what's my HR right now' or 'how high is my heart rate' OUTSIDE an active \
            workout — once a workout ends and the strap disconnects, `workout.live.hr` returns notRecorded; this tool fills the gap. Returns the bpm value plus the timestamp of the sample so the AI can say 'your HR was 68 bpm 30 seconds \
            ago'. Samples older than 10 min count as notRecorded, because an old reading is not 'right now'; for the last known reading of any age within 24 hours use `app.healthkit.heart_rate_latest`.
            """,
            valueType: "Record"
        ) {
            guard let heartRate = services.healthKitManager?.heartRate else { return AppleHealthWithheld.answer("Heart rate right now") }
            let now = services.now
            return await Self.heartRateNowFromRead(now: now) {
                try await heartRate.fetchHeartRateSamplesDetailed(from: now.addingTimeInterval(-Self.heartRateNowWindowSec), to: now)
            }
        }
    }
}

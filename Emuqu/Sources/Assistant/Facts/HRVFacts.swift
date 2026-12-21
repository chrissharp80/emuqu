// The hrv.* namespace: HRV records from overnight sessions' analysis.

import CoreLocation
import CoreMotion
import Foundation
import os

// MARK: - hrv.* namespace
//
// Time + frequency domain HRV metrics from overnight sessions'
// analysisResult. Exposes the canonical metrics (RMSSD, SDNN, meanHR,
// LF/HF) plus the full record for deep inspection.

struct HRVNamespace: FactNamespaceResolver {
    let namespace = "hrv"
    let archive: FactArchive
    /// The moment periods are read back from, read on each resolve.
    let now: @Sendable () -> Date

    /// `archive` lets a single-night lookup load the session's RR series,
    /// which the lightweight decode skips, to put the nadir and the analysis
    /// window on the wall clock; list callers pass nil and the record has no
    /// nadir or window clock times.
    static func hrvRecord(for session: HRVSession?, archive: FactArchive? = nil) -> FactValue {
        guard let session else {
            return .missing(reason: .notRecorded, detail: "no overnight session matched")
        }
        guard let analysis = session.analysisResult else {
            return .missing(reason: .notYetComputed, detail: "session has no analysis result yet")
        }
        var record = timeDomainFields(session: session, analysis: analysis)
        record.merge(nonlinearFields(analysis)) { current, _ in current }
        record.merge(frequencyFields(analysis)) { current, _ in current }
        record.merge(ansFields(analysis)) { current, _ in current }
        record.merge(windowFields(analysis)) { current, _ in current }
        record.merge(peakFields(analysis)) { current, _ in current }
        for key in estimatedFactKeys(analysis) { record[key] = nil }
        record.merge(clockFields(analysis: analysis, session: session, archive: archive)) { current, _ in current }
        return OvernightArchive.labeled(.record(record), session)
    }

    /// How the analysis window was chosen, as stored on the analysis: the
    /// same values `hrv.window.*` reads for the latest reading.
    private static func windowFields(_ analysis: HRVAnalysisResult) -> [String: FactValue] {
        var out = optionalDoubles([
            ("window_relative_position", analysis.windowRelativePosition),
            ("window_hr_stability", analysis.windowHRStability)
        ])
        out["window_selection_reason"] = analysis.windowSelectionReason.map { .string($0) }
        out["window_classification"] = analysis.windowClassification.map { .string($0) }
        out["is_consolidated"] = analysis.isConsolidated.map { .boolean($0) }
        out["is_organized_recovery"] = analysis.isOrganizedRecovery.map { .boolean($0) }
        return out
    }

    /// The night's peak capacity: the highest sustained HRV window, stored
    /// apart from the analysis window the score reads.
    private static func peakFields(_ analysis: HRVAnalysisResult) -> [String: FactValue] {
        guard let peak = analysis.peakCapacity else { return [:] }
        return optionalDoubles([
            ("peak_rmssd_ms", peak.peakRMSSD),
            ("peak_sdnn_ms", peak.peakSDNN),
            ("peak_total_power_ms2", peak.peakTotalPower)
        ])
    }

    /// The nadir and the analysis window on the wall clock. Both are stored
    /// as cumulative RR time, which runs behind the clock by every strap gap
    /// before them, so they are placed through the RR series: the nadir at
    /// its nearest beat's stamp, the window as the app's screens show it
    /// (`RRSeries.clockTime(forTMs:)`). Nothing without the series rather
    /// than a drifted time.
    private static func clockFields(analysis: HRVAnalysisResult, session: HRVSession, archive: FactArchive?) -> [String: FactValue] {
        let offsets = [analysis.overnightNadirTimeMs, analysis.windowStartMs, analysis.windowEndMs]
        guard offsets.contains(where: { $0 != nil }),
              let series = session.rrSeries ?? archive?.retrieveOrLog(session.id)?.rrSeries
        else { return [:] }
        var out: [String: FactValue] = [:]
        out["overnight_nadir_at_iso"] = analysis.overnightNadirTimeMs.map { .date(series.wallClockTime(forTMs: $0)) }
        out["window_start_iso"] = analysis.windowStartMs.map { .date(series.clockTime(forTMs: $0)) }
        out["window_end_iso"] = analysis.windowEndMs.map { .date(series.clockTime(forTMs: $0)) }
        return out
    }

    /// The fact keys whose values `analysis` holds as estimates. They are
    /// left out of the record, so the AI is given measurements only.
    private static func estimatedFactKeys(_ analysis: HRVAnalysisResult) -> [String] {
        let keys: [EstimatedMetric: [String]] = [
            .sdnn: ["sdnn_ms"], .pnn50: ["pnn50_percent"], .sdsd: ["sdsd_ms"], .sdHR: ["sd_hr_bpm"],
            .hrRange: ["window_min_hr_bpm", "window_max_hr_bpm"], .meanHR: ["window_mean_hr_bpm"],
            .sd1: ["sd1_ms"], .sd2: ["sd2_ms"], .sd1Sd2Ratio: ["sd1_sd2_ratio"]
        ]
        return keys.filter { analysis.isEstimated($0.key) }.flatMap { $0.value }
    }

    /// The optional metrics in the field tables below are a field table, not
    /// control flow: every entry says "include this key when the value
    /// exists". Assigning `nil` to a dictionary subscript removes the key,
    /// which is exactly what an `if let` per field would do — `record`
    /// is a dictionary, so insertion order does not matter either.
    private static func optionalDoubles(_ pairs: [(String, Double?)]) -> [String: FactValue] {
        var out: [String: FactValue] = [:]
        for (key, value) in pairs {
            out[key] = value.map { FactValue.double($0) }
        }
        return out
    }

    /// Time-domain metrics plus the window-scoped HR summary.
    ///
    /// Window-scoped HR (the recovery window, at least 5 min and 400 beats): the AI should treat these as
    /// the recovery-window snapshot, not the whole-night numbers — the latter
    /// come from the `overnight_*` keys in `nonlinearFields`.
    ///
    /// `artifact_percent` is exposed so the AI
    /// can caveat answers when the artifact rate is high.
    private static func timeDomainFields(
        session: HRVSession,
        analysis: HRVAnalysisResult
    ) -> [String: FactValue] {
        let td = analysis.timeDomain
        return [
            "date": .date(session.startDate),
            "rmssd_ms": .double(td.rmssd),
            "sdnn_ms": .double(td.sdnn),
            "pnn50_percent": .double(td.pnn50),
            "sdsd_ms": .double(td.sdsd),
            "sd_hr_bpm": .double(td.sdHR),
            "window_mean_hr_bpm": .double(td.meanHR),
            "window_min_hr_bpm": .double(td.minHR),
            "window_max_hr_bpm": .double(td.maxHR),
            "artifact_percent": .double(analysis.artifactPercentage)
        ]
    }

    /// Nonlinear metrics — DFA α1 is the gold-standard nonlinear
    /// marker; SD1/SD2 visualize the same parasympathetic signal as
    /// RMSSD on the Poincaré plot.
    ///
    /// The whole-night HR summary rides along here: it's what the user
    /// actually means when they ask "what was my nadir last night?".
    /// Computed across the FULL series at analysis time and persisted on the
    /// result so we don't have to ship the RR series in every prompt.
    private static func nonlinearFields(_ analysis: HRVAnalysisResult) -> [String: FactValue] {
        let nl = analysis.nonlinear
        var out: [String: FactValue] = [
            "sd1_ms": .double(nl.sd1),
            "sd2_ms": .double(nl.sd2),
            "sd1_sd2_ratio": .double(nl.sd1Sd2Ratio)
        ]
        out.merge(optionalDoubles([
            ("triangular_index", analysis.timeDomain.triangularIndex),
            ("dfa_alpha1", nl.dfaAlpha1),
            ("dfa_alpha2", nl.dfaAlpha2),
            ("dfa_alpha1_r2", nl.dfaAlpha1R2),
            ("sample_entropy", nl.sampleEntropy),
            ("approximate_entropy", nl.approxEntropy),
            ("overnight_nadir_hr_bpm", analysis.overnightNadirHR),
            ("overnight_min_hr_bpm", analysis.overnightMinHR),
            ("overnight_max_hr_bpm", analysis.overnightMaxHR),
            ("overnight_mean_hr_bpm", analysis.overnightMeanHR)
        ])) { current, _ in current }
        return out
    }

    private static func frequencyFields(_ analysis: HRVAnalysisResult) -> [String: FactValue] {
        guard let fd = analysis.frequencyDomain else { return [:] }
        var out: [String: FactValue] = [
            "lf_power_ms2": .double(fd.lf),
            "hf_power_ms2": .double(fd.hf),
            "total_power_ms2": .double(fd.totalPower)
        ]
        out.merge(optionalDoubles([
            ("lf_hf_ratio", fd.lfHfRatio),
            ("vlf_power_ms2", fd.vlf)
        ])) { current, _ in current }
        return out
    }

    /// PNS/SNS Index + respiration
    /// rate + nocturnal HR dip are all useful coaching signals
    /// the AI can cite. Daytime resting HR + nocturnal
    /// median HR provide the dip's denominator/numerator so the
    /// AI can explain WHY the dip is what it is.
    private static func ansFields(_ analysis: HRVAnalysisResult) -> [String: FactValue] {
        guard let ans = analysis.ansMetrics else { return [:] }
        return optionalDoubles([
            ("stress_index", ans.stressIndex),
            ("readiness_score", ans.readinessScore),
            ("pns_index", ans.pnsIndex),
            ("sns_index", ans.snsIndex),
            ("respiration_rate_per_min", ans.respirationRate),
            ("nocturnal_hr_dip_percent", ans.nocturnalHRDip),
            ("daytime_resting_hr_bpm", ans.daytimeRestingHR),
            ("nocturnal_median_hr_bpm", ans.nocturnalMedianHR)
        ])
    }

    var entries: [FactEntry] {
        return [
            hrvLatestEntry,
            hrvByDateDateEntry,
            hrvRecentPeriodEntry
        ] + timelineEntries
    }

    private var hrvByDateDateEntry: FactEntry {
        .parameterized(
            pattern: "hrv.by_date($date)",
            paramExample: "2026-04-21",
            description: """
            HRV analysis and overnight heart rate for a specific local date (yyyy-MM-dd), any date back to the first recording. Midpoint-in-day session matching. To compare two nights \
            ('how does tonight compare with February 20'), call it once per date. Also says which analysis window was used and when (window_start_iso, window_end_iso on the clock, window_selection_reason, \
            window_classification, is_consolidated, is_organized_recovery) and the night's peak capacity (peak_rmssd_ms, peak_sdnn_ms, peak_total_power_ms2). For the heart rate at a time of night use hrv.timeline.by_date; \
            for naps and quick readings that day use hrv.readings.by_date. \(RecordFields.sentence(RecordFields.hrv))
            """,
            availability: { OvernightArchive.availability(self.archive) },
            resolve: { param, _ in
                Self.hrvRecord(for: OvernightArchive.byDate(param, archive: self.archive), archive: self.archive)
            }
        )
    }

    private var hrvRecentPeriodEntry: FactEntry {
        .parameterized(
            pattern: "hrv.recent($period)",
            paramExample: "last_7d",
            description: """
            Night-by-night HRV and overnight heart rate over a period: one record per night (naps and quick readings marked by session_type), most recent first. Use for the lowest heart rate, nadir, mean heart rate or \
            HRV across several nights ('my lowest heart rate this week', 'my nadir every night', 'how has my RMSSD trended', 'my peak HRV each night', 'which nights were organized recovery'). Same record as hrv.latest \
            without the clock times of the nadir and analysis window (hrv.by_date gives one night's). \(RecordFields.sentence(RecordFields.hrv, except: RecordFields.hrvSingleNightOnly))
            """,
            availability: { OvernightArchive.availability(self.archive) },
            resolve: { param, _ in
                let now = self.now()
                if let invalid = PeriodParser.invalidPeriod(param, now: now) { return invalid }
                let sessions = OvernightArchive.inPeriod(param, now: now, archive: self.archive)
                guard !sessions.isEmpty else {
                    return .missing(reason: .notRecorded, detail: "no overnight sessions in period")
                }
                return .list(sessions.map { Self.hrvRecord(for: $0) })
            }
        )
    }

    private var hrvLatestEntry: FactEntry {
        .fixed(
            key: "hrv.latest",
            description: """
            Latest HRV analysis as a record: the dashboard's reading (the night's overnight; a nap or quick reading only on a day with no reliable overnight — session_type says which). Window-scoped fields (window_mean_hr_bpm, window_min_hr_bpm, window_max_hr_bpm) \
            come from the recovery analysis window (at least 5 minutes and 400 beats; window_start_iso to window_end_iso). Whole-night fields (overnight_nadir_hr_bpm, overnight_nadir_at_iso, \
            overnight_min_hr_bpm, overnight_max_hr_bpm, overnight_mean_hr_bpm) span the entire recording — use these when the user asks about 'nadir' / 'lowest HR last night' / 'when did my HR bottom out'. Also: rmssd_ms, sdnn_ms, pnn50_percent, \
            lf/hf power, lf_hf_ratio, stress_index, readiness_score, the analysis window (window_start_iso, window_end_iso, window_selection_reason, window_classification) and peak capacity (peak_rmssd_ms). \
            For several nights use hrv.recent; for the heart rate at a time of night ('what was my heart rate at 3am') use hrv.timeline.by_date. \
            \(RecordFields.sentence(RecordFields.hrv))
            """,
            valueType: "Record",
            availability: { OvernightArchive.availability(self.archive) },
            resolve: { Self.hrvRecord(for: OvernightArchive.latest(self.archive), archive: self.archive) }
        )
    }
}

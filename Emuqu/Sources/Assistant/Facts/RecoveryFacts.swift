// The recovery.* namespace: the recovery score and its day-over-day trend.

import CoreLocation
import CoreMotion
import Foundation
import os

// MARK: - recovery.* namespace
//
// Recovery score — the 0-100 composite of HRV, sleep, vitals (`ScoringVersion.current`; training load lives on the parallel Load & Trajectory surface).
// The score is the user-facing summary; this namespace exposes it + its
// day-over-day history so the AI can explain trend questions.

struct RecoveryNamespace: FactNamespaceResolver {
    let namespace = "recovery"
    let archive: FactArchive
    /// The user's settings; the breakdown says temperatures in their unit.
    let settings: @Sendable () -> UserSettings
    /// The training-load cache the Dashboard's live readiness reads.
    let trainingMetrics: @MainActor @Sendable () -> TrainingMetrics?
    /// The moment periods and today's readiness are read at, read on each resolve.
    let now: @Sendable () -> Date

    /// The recovery score plus the parallel signals the AI needs to caveat it.
    ///
    /// `training_readiness` is frozen (0–10) and a separate number from the
    /// recovery score — it lets the AI answer "how ready am I to train?"
    /// distinctly.
    ///
    /// `data_quality` is the flag that lets the AI CAVEAT a poor reading
    /// instead of presenting a baseline-fallback number as if it were a clean
    /// overnight: good = normal scoring path · preSleep = strap ended before
    /// sleep · insufficient = too short / awake partial.
    ///
    /// A night without a score (a partial, or one never scored) still gives
    /// its morning feeling and notes, with `score` absent, so "what did I
    /// say I felt like that morning" answers for every night that has them.
    static func scoreRecord(for session: HRVSession?) -> FactValue {
        guard let session else {
            return .missing(reason: .notRecorded, detail: "no overnight session matched")
        }
        let subjective = subjectiveMorningFields(session)
        guard session.recoveryScore != nil || !subjective.isEmpty else {
            return .missing(reason: .notYetComputed, detail: "session has no recovery score yet")
        }
        var record: [String: FactValue] = [
            "date": .date(session.startDate),
            "reliable_for_trends": .boolean(session.isReliableForHRVAggregates)
        ]
        record.merge(scoreFields(session)) { current, _ in current }
        if let q = session.hrvDataQuality { record["data_quality"] = .string(q.rawValue) }
        record.merge(subjective) { current, _ in current }
        record.merge(breakdownSummary(session)) { current, _ in current }
        return OvernightArchive.labeled(.record(record), session)
    }

    /// The score on the dashboard's 0-100 scale, and the frozen training
    /// readiness. Stored as 0-10; sent raw, the model would read 7.2 while
    /// the ring shows 72. Empty for an unscored night; a non-finite stored
    /// score is said to be unavailable, never 0.
    static func scoreFields(_ session: HRVSession) -> [String: FactValue] {
        var out: [String: FactValue] = [:]
        if let score = session.recoveryScore {
            out["score"] = ScoreVerdict.shownScore(score * 10).map(FactValue.integer)
                ?? .missing(reason: .unreadable, detail: "score unavailable: the stored score is not a number")
            out["scale"] = .string("0-100 (higher = more recovered)")
        }
        if let readiness = session.frozenReadiness { out["training_readiness"] = .double(readiness) }
        return out
    }

    /// Subjective morning signals — captured BEFORE the score is revealed and
    /// stored as a PARALLEL signal (never blended into the score). Answers
    /// "did I say I felt bad this morning?" and routes divergence advice.
    ///
    /// `perceived_readiness` (0–1) is offered when HRV quality is poor and is
    /// then blended into the HRV factor at 30% alongside the baseline fallback.
    private static func subjectiveMorningFields(_ session: HRVSession) -> [String: FactValue] {
        var out: [String: FactValue] = [:]
        if let feeling = session.morningFeeling { out["morning_feeling"] = .integer(feeling) }
        if let tags = session.morningFeelingTags, !tags.isEmpty {
            out["morning_feeling_tags"] = .list(tags.map { .string($0.rawValue) })
        }
        if let perceived = session.perceivedReadiness { out["perceived_readiness"] = .double(perceived) }
        if let notes = session.notes, !notes.isEmpty { out["notes"] = .string(notes) }
        return out
    }

    var entries: [FactEntry] {
        return [
            recoveryScoreLatestEntry,
            recoveryScoreByDateDateEntry,
            recoveryScoreRecentPeriodEntry,
            recoveryTrendPeriodEntry,
            recoveryBreakdownByDateEntry,
            recoveryReadinessLiveEntry
        ]
    }

    private var recoveryScoreByDateDateEntry: FactEntry {
        .parameterized(
            pattern: "recovery.score.by_date($date)",
            paramExample: "2026-04-21",
            description: """
            Recovery score (0-100) for a specific local date (yyyy-MM-dd), any date back to the first recording, with what the user said that morning: morning_feeling (1-5), morning_feeling_tags, \
            perceived_readiness and notes. A night without a score (a partial or unreliable recording, reliable_for_trends false) still returns its feeling and notes, with score absent. \
            score_tier and factor_scores (each factor's label, score, weight and contribution) say in brief why the score was high or low; recovery.breakdown.by_date has the full breakdown with penalties. \
            Use for 'what was my recovery on February 20', 'how did I say I felt that morning', 'what notes did I write'. \(RecordFields.sentence(RecordFields.recovery))
            """,
            availability: { OvernightArchive.availability(self.archive) },
            resolve: { param, _ in
                Self.scoreRecord(for: OvernightArchive.anyByDate(param, archive: self.archive, scoredOnly: true))
            }
        )
    }

    private var recoveryScoreRecentPeriodEntry: FactEntry {
        .parameterized(
            pattern: "recovery.score.recent($period)",
            paramExample: "last_7d",
            description: """
            Night-by-night recovery scores over a period, most recent first: one record per reading with a score or a morning feeling (a night the user rated but that has no score gives its feeling and notes with score absent). \
            Use for 'have I been recovering?', 'am I trending up?', 'how have I felt each morning this week'. Same record as recovery.score.by_date. \(RecordFields.sentence(RecordFields.recovery))
            """,
            availability: { OvernightArchive.availability(self.archive) },
            resolve: { param, _ in
                let now = self.now()
                if let invalid = PeriodParser.invalidPeriod(param, now: now) { return invalid }
                let records = OvernightArchive.inPeriod(param, now: now, archive: self.archive).map { Self.scoreRecord(for: $0) }.filter(Self.isRecord)
                guard !records.isEmpty else {
                    return .missing(reason: .notRecorded, detail: "no scored overnight sessions in period")
                }
                return .list(records)
            }
        )
    }

    private var recoveryTrendPeriodEntry: FactEntry {
        .parameterized(
            pattern: "recovery.trend($period)",
            paramExample: "last_30d",
            description: """
            Whether recovery is IMPROVING, STABLE, or DECLINING over a period. `overall` is the HRV (RMSSD) verdict from the app's one trend rule — the same rule, on the same overnight readings, as the RMSSD card on the Trends screen: \
            the last 7 days' ln(RMSSD) mean against the earlier readings, beyond the smallest worthwhile change (0.5 SD) and clear of day-to-day noise, or a significant drift across the whole window. Needs 4+ readings for a direction \
            ('Insufficient Data' below that). Also returns the recent-week change in percent, slope-per-day for HRV and resting HR, per-metric directions for resting HR and readiness, sample size, and plain-language insights. \
            Reads the archive, so it works with NO strap on and no reading today. This is the tool for 'am I improving over time?' / 'is my recovery trending up?' / 'am I getting fitter?' — \
            use it instead of the latest/today facts, which need a fresh reading.
            """,
            availability: { OvernightArchive.availability(self.archive) },
            resolve: { param, _ in Self.resolveRecoveryTrend(param, archive: self.archive, now: self.now()) }
        )
    }

    private static func resolveRecoveryTrend(_ param: String, archive: FactArchive, now: Date) -> FactValue {
        // Archive-backed, NOT strap-gated: window the overnight
        // sessions by the requested period, then let the analyzer
        // (period .all — inPeriod already did the windowing) apply the
        // shared trend verdict the Trends screen uses. Needs ≥2 readings
        // for statistics and ≥4 for a direction.
        if let invalid = PeriodParser.invalidPeriod(param, now: now) { return invalid }
        let sessions = OvernightArchive.inPeriod(param, now: now, archive: archive)
        guard let summary = TrendAnalyzer.analyze(sessions: sessions, period: .all) else {
            return .missing(
                reason: .notYetComputed,
                detail: "need at least 2 overnight readings in this period to compute a trend"
            )
        }
        let record = Self.trendRecord(from: summary)
        return .record(record)
    }

    /// The last 7 days' geometric-mean RMSSD against the earlier readings,
    /// from the same verdict that sets `hrv_rmssd_trend`.
    private static func recentWeekChange(_ summary: TrendAnalyzer.TrendSummary) -> FactValue {
        let readings = summary.dataPoints.map { TrendVerdict.Reading(date: $0.date, value: $0.rmssd) }
        guard let percent = TrendVerdict.evaluate(readings, scale: .logarithmic).recentChangePercent else {
            return .missing(reason: .notYetComputed, detail: "need at least 4 overnight readings to compare the last 7 days")
        }
        return .double(percent)
    }

    private static func trendRecord(from summary: TrendAnalyzer.TrendSummary) -> [String: FactValue] {
        var record: [String: FactValue] = [
            "overall": .string(summary.overallTrend.rawValue),
            "data_points": .integer(summary.dataPoints.count),
            "hrv_rmssd_trend": .string(summary.rmssdStats.trend.rawValue),
            "hrv_rmssd_slope_per_day": .double(summary.rmssdStats.trendSlope),
            "hrv_rmssd_recent_week_change_percent": recentWeekChange(summary),
            "hrv_rmssd_mean": .double(summary.rmssdStats.mean),
            "resting_hr_trend": .string(summary.hrStats.trend.rawValue),
            "resting_hr_slope_per_day": .double(summary.hrStats.trendSlope)
        ]
        if let readiness = summary.readinessStats {
            record["readiness_trend"] = .string(readiness.trend.rawValue)
            record["readiness_slope_per_day"] = .double(readiness.trendSlope)
        }
        if !summary.insights.isEmpty {
            record["insights"] = .list(summary.insights.map { .string($0) })
        }
        return record
    }

    /// `scoreRecord` for the newest scored reading, with how old it is:
    /// `days_ago` (calendar days from the morning it woke on to `now`) and
    /// `is_today`. The newest score is only today's when the strap was worn
    /// last night; after nights without it, it is days old.
    static func latestScoreRecord(for session: HRVSession?, now: Date) -> FactValue {
        let value = scoreRecord(for: session)
        guard case .record(var fields) = value, let session else { return value }
        let calendar = Calendar.current
        let wake = calendar.startOfDay(for: session.endDate ?? session.startDate)
        let days = calendar.dateComponents([.day], from: wake, to: calendar.startOfDay(for: now)).day ?? 0
        fields["days_ago"] = .integer(days)
        fields["is_today"] = .boolean(days == 0)
        return .record(fields)
    }

    private var recoveryScoreLatestEntry: FactEntry {
        .fixed(
            key: "recovery.score.latest",
            description: """
            The newest recovery score (0–100) — this morning's only when is_today is true; days_ago says how old it is otherwise \
            (no strap overnight leaves it days old), so present an older one as that day's, never as today's. Plus its context: training_readiness (0–10, separate from the score), \
            data_quality (good / preSleep / insufficient — cite this to caveat a poor reading), morning_feeling (1–5, what the user \
            SAID before seeing the score), morning_feeling_tags (e.g. infection/hangover/sore), perceived_readiness (0–1), and notes. Composite of \(ScoreWeightsText.allInputs) (\(ScoringVersion.current)); comeback mode shifts a Tier 3 score to \(ScoreWeightsText.comeback). Training \
            load lives on the Load & Trajectory page, not in the score. Source of truth for 'how recovered am I?', 'am I ready to train?', and 'did I say I felt bad this morning?'. \
            score_tier and factor_scores say in brief why the score is what it is; recovery.breakdown.by_date has the full breakdown. Also days_ago and is_today. \(RecordFields.sentence(RecordFields.recovery))
            """,
            valueType: "Record",
            availability: { OvernightArchive.availability(self.archive) },
            resolve: { Self.latestScoreRecord(for: OvernightArchive.latest(self.archive, scoredOnly: true), now: self.now()) }
        )
    }
}

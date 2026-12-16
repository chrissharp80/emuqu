import Foundation

/// What one `analyze_data` call asks of one metric.
struct AnalyzeDataRequest: Sendable {
    let analyzeMetric: String
    let analyzeSource: AnalyzeDataSource
    /// Kept only for workout metrics, where list_workouts takes it.
    let analyzeSport: String?
    /// What summary and trend count the values against, in the metric's unit.
    var analyzeLimit: Double?

    var analyzeIsClock: Bool { AnalyzeDataClock.analyzeClockMetrics.contains(analyzeMetric) }
}

/// One day of compare_dates: the day, the by-date lookup read, its value and,
/// when the day's reading is not an overnight, its session type.
struct AnalyzeDataDateSide: Sendable {
    let analyzeSideDay: String
    let analyzeSideKey: String
    let analyzeSideAmount: Double?
    let analyzeSideKind: String?
    /// The lookup's own failure, when it failed for another reason than an
    /// empty day (`analyzeDataFailure`).
    var analyzeSideFailure: FactValue?
}

// `analyze_data`: averages, lowest and highest days, trends and comparisons
// of one metric, computed by the app from the records the other read tools
// return. Values are read through the existing lookups (hrv.recent,
// sleep.recent, vitals.recent, recovery.score.recent, workout.list and their
// by-date twins), so the data each figure comes from is the data the user
// would see from those tools.
extension CompactToolRouter {
    static let analyzeDataDescription = """
        Averages, lowest/highest with dates, trends, compare two days or two periods, computed by the app: use this instead of computing yourself from listed records. `metric` is a field name from the \
        get_hrv, get_sleep, get_vitals, get_recovery or list_workouts records (overnight metrics give one value per night, naps and quick readings left out unless the period has no overnight; workout metrics one value per workout, `sport` keeps one sport). Bedtime (in_bed_start_iso), \
        falling asleep (sleep_start_iso) and wake time (sleep_end_iso) are averaged and compared as clock times, as is when the heart rate was lowest \
        (overnight_nadir_at_iso, the latest 14 nights of a period): min is the earliest, max the latest. nap_length_minutes gives one value per recorded nap ('my longest nap' is its max over all_time). \
        With `limit`, summary and trend also return how many values lie on each side of it ('how many nights over 7 hours', 'how many nights in bed before 11'): n_above_limit, n_at_or_above_limit, n_below_limit, \
        n_at_or_below_limit, or for clock times n_after_limit, n_at_or_after_limit, n_before_limit, n_at_or_before_limit. \
        `op`: 'summary' over `period` returns n, mean, median, min, min_date, max, max_date, sum, stdev, first_date, last_date, normal_range_low and normal_range_high \
        (mean ±1 SD, in log space for HRV: over last_60d, the band the Trends screen shades, for 'what's normal for me'); 'trend' over `period` returns n, mean, slope_per_day, slope_per_week \
        (least squares), first_date, first_value, last_date, last_value, change; 'compare_dates' with `date_a` and `date_b` ('tonight vs February 20') returns date_a, value_a, date_b, value_b, session_type_a / \
        session_type_b (only for a nap or quick reading), source_lookup_a, source_lookup_b, difference (b minus a), percent_change; 'compare_periods' with `period_a` and `period_b` ('this month vs last February') \
        returns period_a and period_b (each: period, n, mean, min, min_date, max, max_date, first_date, last_date, source_lookup) plus difference (mean b minus mean a) and percent_change; 'compare_tag' with `tag` over `period` (default last_90d; 'is my HRV lower after alcohol') \
        returns with_tag and without_tag (each: n, mean, min, max and their dates) plus difference (mean with minus mean without) and percent_change (with against without): the way to answer any with-versus-without tag question. Every answer also has \
        metric, op, unit, sport, period and source_lookup (the lookup the values came from), values (date and value pairs, with session_type for a nap or quick reading, up to 31; past 31, summary and trend give months instead: \
        one record per calendar month, oldest first, with month, n, mean, median, min, min_date, max, max_date, first_date and last_date, \
        so one call answers a month-by-month question over any period), dates_without_value (days \
        with a recording but no value) and dates_without_recording (days of a short period with no overnight). A pace metric adds a *_pace_display beside each figure, and a distance, elevation or temperature metric a *_display, in the user's units: say that one. \
        Quote these numbers as given; a missing figure says why.
        """

    func resolveAnalyzeData(args: [String: String]) async -> FactValue {
        guard let metric = Self.analyzeDataArg(args["metric"]) else {
            return Self.analyzeDataInvalid("analyze_data requires 'metric', a field name from the records (e.g. rmssd_ms, total_sleep_minutes, resting_heart_rate_bpm, score, distance_m)")
        }
        guard let source = AnalyzeDataSource.analyzeDataSource(forMetric: metric) else {
            return Self.analyzeDataInvalid("unknown metric '\(metric)': pass a numeric field name from a get_hrv, get_sleep, get_vitals, get_recovery or list_workouts record")
        }
        let sport = source == .workout ? Self.analyzeDataArg(args["sport"]) : nil
        var request = AnalyzeDataRequest(analyzeMetric: metric, analyzeSource: source, analyzeSport: sport)
        if let text = Self.analyzeDataArg(args["limit"]) {
            guard let limit = AnalyzeDataReport.analyzeDataLimit(text, metric: metric) else {
                return Self.analyzeDataInvalid("'limit' must be \(request.analyzeIsClock ? "a 24-hour time like 23:00" : "a plain number in \(AnalyzeDataSource.analyzeDataUnit(forMetric: metric) ?? "the metric's unit")")")
            }
            request.analyzeLimit = limit
        }
        let value = await analyzeDataRun(Self.analyzeDataArg(args["op"]) ?? "summary", request: request, args: args)
        if request.analyzeIsClock { return AnalyzeDataClock.analyzeClockDisplay(value) }
        return AnalyzeDataReport.analyzeDataWithUnitDisplay(value, metric: metric, units: await UnitDisplay.Units.current(from: registry))
    }

    private func analyzeDataRun(_ op: String, request: AnalyzeDataRequest, args: [String: String]) async -> FactValue {
        switch op {
        case "summary", "trend":
            return await analyzeDataPeriodOp(op, request: request, period: Self.analyzeDataArg(args["period"]) ?? "last_30d")
        case "compare_dates":
            return await analyzeDataCompareDates(request, args: args)
        case "compare_periods":
            return await analyzeDataComparePeriods(request, args: args)
        case "compare_tag":
            return await analyzeDataCompareTag(request, args: args)
        default:
            return Self.analyzeDataInvalid("unknown op '\(op)': summary, trend, compare_dates, compare_periods or compare_tag")
        }
    }

    // MARK: - Ops

    private func analyzeDataPeriodOp(_ op: String, request: AnalyzeDataRequest, period: String) async -> FactValue {
        let series = await analyzeDataSeries(request, period: period)
        if let failure = series.analyzeFailure { return failure }
        guard !series.analyzePoints.isEmpty else { return Self.analyzeDataNoValues(request, period: period, series: series) }
        var fields = Self.analyzeDataHeader(request, op: op)
        fields["period"] = .string(period)
        fields["source_lookup"] = .string(series.analyzeSourceKey)
        var stats = op == "trend" ? AnalyzeDataReport.analyzeDataTrendFields(series) : AnalyzeDataReport.analyzeDataSummaryFields(series)
        if op == "summary" { stats.merge(Self.analyzeDataNormalRange(series, metric: request.analyzeMetric)) { current, _ in current } }
        if let limit = request.analyzeLimit {
            fields["limit"] = request.analyzeIsClock ? .string(AnalyzeDataClock.analyzeClockText(limit)) : .double(limit)
            stats.merge(AnalyzeDataReport.analyzeDataLimitFields(series.analyzePoints, limit: limit, metric: request.analyzeMetric)) { current, _ in current }
        }
        return .record(fields.merging(stats) { current, _ in current })
    }

    /// `second` as far from `first` as the clock goes the short way round.
    private static func analyzeDataSecondSide(_ request: AnalyzeDataRequest, _ first: Double?, _ second: Double?) -> Double? {
        guard request.analyzeIsClock, let first, let second else { return second }
        return AnalyzeDataClock.analyzeClockNear(first, second)
    }

    /// The normal range the Trends screen shades: mean ±1 SD, in log space
    /// for HRV, which is log-normal. Over last_60d it is the Trends band.
    static func analyzeDataNormalRange(_ series: AnalyzeDataSeries, metric: String) -> [String: FactValue] {
        let logScale = ["rmssd", "sdnn", "power"].contains(where: metric.contains)
        let band = TrendsV2View.BaselineStats.from(series.analyzePoints.map(\.analyzeAmount), logScale: logScale)
        guard band.hasData else { return [:] }
        let places = AnalyzeDataMath.analyzeDataStatPlaces(series.analyzePoints.map(\.analyzeAmount))
        return [
            "normal_range_low": .double(AnalyzeDataMath.analyzeDataRounded(band.low, places: places)),
            "normal_range_high": .double(AnalyzeDataMath.analyzeDataRounded(band.high, places: places))
        ]
    }

    private func analyzeDataComparePeriods(_ request: AnalyzeDataRequest, args: [String: String]) async -> FactValue {
        guard let periodA = Self.analyzeDataArg(args["period_a"]), let periodB = Self.analyzeDataArg(args["period_b"]) else {
            return Self.analyzeDataInvalid("op='compare_periods' requires 'period_a' and 'period_b'")
        }
        let seriesA = await analyzeDataSeries(request, period: periodA)
        let seriesB = await analyzeDataSeries(request, period: periodB)
        if let failure = seriesA.analyzeFailure ?? seriesB.analyzeFailure { return failure }
        let meanA = AnalyzeDataMath.analyzeDataMean(seriesA.analyzePoints.map(\.analyzeAmount))
        let meanB = AnalyzeDataMath.analyzeDataMean(seriesB.analyzePoints.map(\.analyzeAmount))
        let places = AnalyzeDataMath.analyzeDataStatPlaces((seriesA.analyzePoints + seriesB.analyzePoints).map(\.analyzeAmount))
        var fields = Self.analyzeDataHeader(request, op: "compare_periods")
        fields["period_a"] = Self.analyzeDataPeriodSide(periodA, series: seriesA)
        fields["period_b"] = Self.analyzeDataPeriodSide(periodB, series: seriesB)
        return .record(fields.merging(AnalyzeDataReport.analyzeDataDifferenceFields(meanA, Self.analyzeDataSecondSide(request, meanA, meanB), places: places)) { current, _ in current })
    }

    /// The metric on days carrying `tag` against the period's other days,
    /// a tagged day being the day a tagged session is filed under.
    private func analyzeDataCompareTag(_ request: AnalyzeDataRequest, args: [String: String]) async -> FactValue {
        guard let tag = Self.analyzeDataArg(args["tag"]) else {
            return Self.analyzeDataInvalid("op='compare_tag' requires 'tag', a tag name from get_tags")
        }
        let period = Self.analyzeDataArg(args["period"]) ?? "last_90d"
        let series = await analyzeDataSeries(request, period: period)
        if let failure = series.analyzeFailure { return failure }
        let taggedKey = "tags.tagged_in_period(\(tag),\(period))"
        let tagged = await registry.resolveAsync(taggedKey)
        if let failure = Self.analyzeDataFailure(tagged) { return failure }
        let taggedDays = Set(AnalyzeDataReport.analyzeDataRecords(tagged).compactMap(Self.analyzeDataTaggedDay))
        var fields = Self.analyzeDataHeader(request, op: "compare_tag")
        fields["tag"] = .string(tag)
        fields["tag_lookup"] = .string(taggedKey)
        return Self.analyzeDataTagSplit(fields, series: series, period: period, taggedDays: taggedDays)
    }

    /// `fields` with the period's days split by `taggedDays`: each side's
    /// summary and the difference of their means.
    private static func analyzeDataTagSplit(
        _ header: [String: FactValue], series: AnalyzeDataSeries, period: String, taggedDays: Set<String>
    ) -> FactValue {
        var fields = header
        var withTag = series, withoutTag = series
        withTag.analyzePoints = series.analyzePoints.filter { taggedDays.contains($0.analyzeDay) }
        withoutTag.analyzePoints = series.analyzePoints.filter { !taggedDays.contains($0.analyzeDay) }
        fields["with_tag"] = Self.analyzeDataPeriodSide(period, series: withTag)
        fields["without_tag"] = Self.analyzeDataPeriodSide(period, series: withoutTag)
        let means = [withoutTag, withTag].map { AnalyzeDataMath.analyzeDataMean($0.analyzePoints.map(\.analyzeAmount)) }
        let places = AnalyzeDataMath.analyzeDataStatPlaces(series.analyzePoints.map(\.analyzeAmount))
        return .record(fields.merging(AnalyzeDataReport.analyzeDataDifferenceFields(means[0], means[1], places: places)) { current, _ in current })
    }

    private static func analyzeDataTaggedDay(_ fields: [String: FactValue]) -> String? {
        if case let .string(day)? = fields["date"] { return day }
        return nil
    }

    private func analyzeDataCompareDates(_ request: AnalyzeDataRequest, args: [String: String]) async -> FactValue {
        let now = registry.now()
        guard let dayA = Self.analyzeDataDay(args["date_a"], now: now), let dayB = Self.analyzeDataDay(args["date_b"], now: now) else {
            return Self.analyzeDataInvalid("op='compare_dates' requires 'date_a' and 'date_b' as YYYY-MM-DD (or today / yesterday)")
        }
        let sideA = await analyzeDataDateSide(request, day: dayA)
        let sideB = await analyzeDataDateSide(request, day: dayB)
        if let failure = sideA.analyzeSideFailure ?? sideB.analyzeSideFailure { return failure }
        var fields = Self.analyzeDataHeader(request, op: "compare_dates")
        fields.merge(Self.analyzeDataSideFields(sideA, suffix: "a")) { current, _ in current }
        fields.merge(Self.analyzeDataSideFields(sideB, suffix: "b")) { current, _ in current }
        let secondAmount = Self.analyzeDataSecondSide(request, sideA.analyzeSideAmount, sideB.analyzeSideAmount)
        let without = [sideA, sideB].filter { $0.analyzeSideAmount == nil }.map(\.analyzeSideDay)
        if !without.isEmpty { fields["dates_without_value"] = .list(without.map(FactValue.string)) }
        let places = AnalyzeDataMath.analyzeDataStatPlaces([sideA.analyzeSideAmount, sideB.analyzeSideAmount].compactMap { $0 })
        return .record(fields.merging(AnalyzeDataReport.analyzeDataDifferenceFields(sideA.analyzeSideAmount, secondAmount, places: places)) { current, _ in current })
    }

    // MARK: - Reading the lookups

    /// Last night's sleep or vitals, read live while it isn't in the
    /// per-period list: they are saved only when the night is accepted.
    /// Nil once today's night is in `listed`, or when the period leaves it out.
    func analyzeDataUnsavedNight(_ source: AnalyzeDataSource, period: String, listed: [[String: FactValue]]) async -> [String: FactValue]? {
        let now = registry.now()
        let formatter = FactLocalDay.formatter()
        let nights = listed.filter(Self.analyzeDataIsOvernight)
        guard [.sleep, .vitals].contains(source), let interval = PeriodParser.interval(for: period, now: now), interval.end > Calendar.current.startOfDay(for: now),
              !nights.contains(where: { Self.analyzeDataText($0["woke_on"]) == formatter.string(from: now) }),
              let latest = AnalyzeDataReport.analyzeDataRecords(await registry.resolveAsync("\(source.rawValue).latest")).first(where: Self.analyzeDataIsOvernight),
              let day = Self.analyzeDataText(latest["day"]), day >= formatter.string(from: interval.start),
              !nights.contains(where: { Self.analyzeDataText($0["day"]) == day }) else { return nil }
        return latest
    }

    static func analyzeDataIsOvernight(_ fields: [String: FactValue]) -> Bool { analyzeDataText(fields["session_type"]) == SessionType.overnight.rawValue }

    private static func analyzeDataText(_ value: FactValue?) -> String? {
        if case let .string(text)? = value { return text }
        return nil
    }

    /// When the heart rate was lowest on each of the period's latest nights.
    private func analyzeDataNadirSeries(_ series: AnalyzeDataSeries, period: String) async -> AnalyzeDataSeries {
        let request = AnalyzeDataRequest(analyzeMetric: "overnight_nadir_hr_bpm", analyzeSource: .hrv, analyzeSport: nil)
        let nights = await analyzeDataSeries(request, period: period).analyzePoints.suffix(AnalyzeDataClock.analyzeNadirNights)
        var items: [AnalyzeDataItem] = []
        for night in nights {
            guard let fields = AnalyzeDataReport.analyzeDataRecords(await registry.resolveAsync("hrv.by_date(\(night.analyzeDay))")).first, case let .date(start)? = fields["date"] else { continue }
            items.append(AnalyzeDataItem(analyzeDay: night.analyzeDay, analyzeStart: start, analyzeKind: night.analyzeKind, analyzeDuration: 0, analyzeFields: fields))
        }
        return AnalyzeDataReport.analyzeDataFilled(series, items: items, metric: AnalyzeDataClock.analyzeNadirMetric, recordedDays: [])
    }

    /// One value per nap, on the day it is filed under.
    private static func analyzeDataNapSeries(_ series: AnalyzeDataSeries, records: [[String: FactValue]], metric: String) -> AnalyzeDataSeries {
        var out = series
        out.analyzePoints = records.reversed().compactMap { nap in
            guard let day = analyzeDataText(nap["date"]), let length = AnalyzeDataReport.analyzeDataNumber(nap[metric]) else { return nil }
            return AnalyzeDataPoint(analyzeDay: day, analyzeAmount: length)
        }
        return out
    }

    /// The metric over `period`, one value per night for overnight metrics
    /// and one per workout or nap for theirs.
    private func analyzeDataSeries(_ request: AnalyzeDataRequest, period: String) async -> AnalyzeDataSeries {
        let source = request.analyzeSource
        var series = AnalyzeDataSeries(analyzeSourceKey: source.analyzeDataPeriodKey(period, sport: request.analyzeSport))
        let invalid = PeriodParser.invalidPeriod(period, now: registry.now())
        let listed = if let invalid { invalid } else { await registry.resolveAsync(series.analyzeSourceKey) }
        if let failure = invalid ?? Self.analyzeDataFailure(listed) {
            series.analyzeFailure = failure
            return series
        }
        series.analyzeUnreadable = AnalyzeDataReport.analyzeDataUnreadable(listed)
        if source == .nap { return Self.analyzeDataNapSeries(series, records: AnalyzeDataReport.analyzeDataRecords(listed), metric: request.analyzeMetric) }
        guard source.analyzeDataIsOvernight else {
            let items = AnalyzeDataReport.analyzeDataRecords(listed).compactMap { AnalyzeDataReport.analyzeDataItem($0, nights: [:]) }
            return AnalyzeDataReport.analyzeDataFilled(series, items: items.sorted { $0.analyzeStart < $1.analyzeStart }, metric: request.analyzeMetric, recordedDays: [])
        }
        if request.analyzeMetric == AnalyzeDataClock.analyzeNadirMetric { return await analyzeDataNadirSeries(series, period: period) }
        let saved = AnalyzeDataReport.analyzeDataRecords(listed)
        let nights = saved + [await analyzeDataUnsavedNight(source, period: period, listed: saved)].compactMap { $0 }
        return await analyzeDataOvernightSeries(series, listed: nights, metric: request.analyzeMetric, period: period)
    }

    /// Overnight records placed on their filed day (from session.recent),
    /// one per day, with the period's days that had no recording.
    private func analyzeDataOvernightSeries(_ series: AnalyzeDataSeries, listed: [[String: FactValue]], metric: String, period: String) async -> AnalyzeDataSeries {
        let recent = await registry.resolveAsync("session.recent(\(period))")
        if let failure = Self.analyzeDataFailure(recent) {
            var failed = series
            failed.analyzeFailure = failure
            return failed
        }
        let nights = Self.analyzeDataNights(recent)
        let items = AnalyzeDataReport.analyzeDataOnePerDay(listed.compactMap { AnalyzeDataReport.analyzeDataItem($0, nights: nights) })
        let recorded = Set(nights.values.map(\.analyzeNightDay))
        var out = AnalyzeDataReport.analyzeDataFilled(series, items: items, metric: metric, recordedDays: recorded)
        let seen = recorded.union(items.map(\.analyzeDay))
        out.analyzeDaysWithoutRecording = AnalyzeDataReport.analyzeDataDays(in: period, now: registry.now())?.filter { !seen.contains($0) }
        return out
    }

    /// A lookup that failed for another reason than an empty period or day
    /// (`.notRecorded`, which is an answer: nothing there). Its failure is
    /// handed back as `analyze_data`'s, never read as no data.
    static func analyzeDataFailure(_ value: FactValue) -> FactValue? {
        guard case let .missing(reason, _) = value, reason != .notRecorded else { return nil }
        return value
    }

    /// Every overnight recording in `recent` (the period's `session.recent`)
    /// by start second: its filed day and length.
    static func analyzeDataNights(_ recent: FactValue) -> [Int: AnalyzeDataNight] {
        var nights: [Int: AnalyzeDataNight] = [:]
        for fields in AnalyzeDataReport.analyzeDataRecords(recent) {
            guard case let .date(start)? = fields["date"], case let .string(day)? = fields["day"] else { continue }
            let length = AnalyzeDataReport.analyzeDataNumber(fields["duration_sec"]) ?? 0
            nights[Int(start.timeIntervalSince1970.rounded())] = AnalyzeDataNight(analyzeNightDay: day, analyzeNightDuration: length)
        }
        return nights
    }

    /// One day's value from the by-date lookup.
    private func analyzeDataDateSide(_ request: AnalyzeDataRequest, day: String) async -> AnalyzeDataDateSide {
        let key = request.analyzeSource.analyzeDataDateKey(day, sport: request.analyzeSport)
        let value = await registry.resolveAsync(key)
        let found = AnalyzeDataReport.analyzeDataRecords(value)
        var record = found.first ?? [:]
        if !Self.analyzeDataIsOvernight(record), let unsaved = await analyzeDataUnsavedNight(request.analyzeSource, period: day, listed: []) { record = unsaved }
        let amounts = (request.analyzeSource == .nap ? found : [record]).compactMap { AnalyzeDataReport.analyzeDataAmount($0[request.analyzeMetric], metric: request.analyzeMetric) }
        var kind: String?
        if case let .string(type)? = record["session_type"], type != SessionType.overnight.rawValue { kind = type }
        return AnalyzeDataDateSide(
            analyzeSideDay: day, analyzeSideKey: key, analyzeSideAmount: amounts.isEmpty ? nil : amounts.reduce(0, +),
            analyzeSideKind: kind, analyzeSideFailure: Self.analyzeDataFailure(value)
        )
    }

    // MARK: - Shaping

    private static func analyzeDataHeader(_ request: AnalyzeDataRequest, op: String) -> [String: FactValue] {
        var fields: [String: FactValue] = ["metric": .string(request.analyzeMetric), "op": .string(op)]
        if let unit = AnalyzeDataSource.analyzeDataUnit(forMetric: request.analyzeMetric) { fields["unit"] = .string(unit) }
        if let sport = request.analyzeSport { fields["sport"] = .string(sport) }
        return fields
    }

    private static func analyzeDataSideFields(_ side: AnalyzeDataDateSide, suffix: String) -> [String: FactValue] {
        var fields: [String: FactValue] = [
            "date_\(suffix)": .string(side.analyzeSideDay),
            "value_\(suffix)": side.analyzeSideAmount.map(FactValue.double) ?? .missing(reason: .notRecorded, detail: "no value on \(side.analyzeSideDay)"),
            "source_lookup_\(suffix)": .string(side.analyzeSideKey)
        ]
        if let kind = side.analyzeSideKind { fields["session_type_\(suffix)"] = .string(kind) }
        return fields
    }

    /// One period of compare_periods: its n, mean, min and max with their
    /// days, first and last day, and the days without a value.
    private static func analyzeDataPeriodSide(_ period: String, series: AnalyzeDataSeries) -> FactValue {
        let summary = AnalyzeDataReport.analyzeDataSummaryFields(series)
        var fields = summary.filter { ["n", "mean", "min", "min_date", "max", "max_date", "first_date", "last_date", "dates_without_value", "dates_without_recording", "session_types", "unreadable_sessions"].contains($0.key) }
        fields["period"] = .string(period)
        fields["source_lookup"] = .string(series.analyzeSourceKey)
        return .record(fields)
    }

    private static func analyzeDataNoValues(_ request: AnalyzeDataRequest, period: String, series: AnalyzeDataSeries) -> FactValue {
        let days = series.analyzeDaysWithoutValue.prefix(AnalyzeDataReport.analyzeDataListedLimit).joined(separator: ", ")
        let recorded = days.isEmpty ? "" : "; recorded days without a value: \(days)"
        return .missing(reason: .notRecorded, detail: "no \(request.analyzeMetric) values in \(period) from \(series.analyzeSourceKey)\(recorded)")
    }

    /// A yyyy-MM-dd day; today and yesterday become the local day of `now` and the one before.
    static func analyzeDataDay(_ raw: String?, now: Date) -> String? {
        guard let text = analyzeDataArg(raw)?.lowercased() else { return nil }
        let formatter = FactLocalDay.formatter()
        switch text {
        case "today", "tonight", "last_night": return formatter.string(from: now)
        case "yesterday": return Calendar.current.date(byAdding: .day, value: -1, to: now).map(formatter.string(from:))
        default: return text.wholeMatch(of: #/\d{4}-\d{2}-\d{2}/#) != nil && formatter.date(from: text) != nil ? text : nil
        }
    }

    static func analyzeDataArg(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespaces), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func analyzeDataInvalid(_ detail: String) -> FactValue {
        .missing(reason: .invalidParameter, detail: detail)
    }
}

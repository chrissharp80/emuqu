import Foundation

// How the record answers read the user's nights and workouts. The sums are
// `analyze_data`'s; what counts as a night or a run is decided here.

extension RecordQuestion.Activity {
    /// The sports as records name them: a treadmill or trail run is a run.
    var sportNames: Set<String>? {
        let sports: Set<Sport> = switch self {
        case .any: []
        case .run: Sport.run.sportsItCovers
        case .ride: Sport.bike.sportsItCovers
        case .walk: [.walk]
        case .hike: [.hike]
        case .row: [.row]
        case .strength: [.crossFit]
        case .swim: []
        }
        return self == .any ? nil : Set(sports.map(\.displayName))
    }
}

extension RecordAnswerer {
    /// A lookup's records; empty when there are none, nil when they could not
    /// be read.
    func rows(_ key: String) async -> [Fields]? {
        switch await registry.resolveAsync(key) {
        case let .missing(reason, _): return reason == .notRecorded ? [] : nil
        case let value: return AnalyzeDataReport.analyzeDataRecords(value)
        }
    }

    /// The workouts of the sport asked about, oldest first.
    func workouts(_ question: RecordQuestion, _ span: RecordDays) async -> [Fields]? {
        let names = question.activity.sportNames
        return await rows("workout.list(\(span.period))")?.filter { workout in names.map { $0.contains(workout["sport"].flatMap(Self.string) ?? "") } ?? true }.sorted(by: Self.isEarlier)
    }

    /// The overnights of a lookup, oldest first, without naps or quick
    /// readings. Last night's sleep and vitals are read live until it is accepted.
    func nights(_ source: AnalyzeDataSource, _ span: RecordDays) async -> [Fields]? {
        guard var found = await rows(source.analyzeDataPeriodKey(span.period, sport: nil)) else { return nil }
        found = found.filter(CompactToolRouter.analyzeDataIsOvernight)
        if let unsaved = await CompactToolRouter(registry: registry).analyzeDataUnsavedNight(source, period: span.period, listed: found) { found.append(unsaved) }
        return found.sorted(by: Self.isEarlier)
    }

    private static func isEarlier(_ first: Fields, _ second: Fields) -> Bool { (date(first["date"]) ?? .distantPast) < (date(second["date"]) ?? .distantPast) }

    private static func point(_ workout: Fields, _ metric: String) -> AnalyzeDataPoint? {
        guard let start = date(workout["date"]), let amount = number(workout[metric]) else { return nil }
        return AnalyzeDataPoint(analyzeDay: FactLocalDay.formatter().string(from: start), analyzeAmount: amount)
    }

    /// Each value of the measure over `span`, oldest first; nil when unreadable.
    func series(_ question: RecordQuestion, _ span: RecordDays) async -> [AnalyzeDataPoint]? {
        guard let metric = question.measure.metric, let source = AnalyzeDataSource.analyzeDataSource(forMetric: metric) else { return nil }
        if source == .workout { return await workouts(question, span)?.compactMap { Self.point($0, metric) } }
        guard let found = await nights(source, span), let recordings = await rows("session.recent(\(span.period))") else { return nil }
        let lengths = CompactToolRouter.analyzeDataNights(.list(recordings.map(FactValue.record)))
        let items = AnalyzeDataReport.analyzeDataOnePerDay(found.compactMap { AnalyzeDataReport.analyzeDataItem($0, nights: lengths) })
        return AnalyzeDataReport.analyzeDataFilled(AnalyzeDataSeries(analyzeSourceKey: ""), items: items, metric: metric, recordedDays: []).analyzePoints
    }

    /// `analyze_data`'s summary or trend of the measure over `span`.
    func analyze(_ question: RecordQuestion, _ span: RecordDays, op: String) async -> FactValue {
        guard let points = await series(question, span) else { return .missing(reason: .unreadable, detail: "the records could not be read") }
        return Self.statistics(points, question, op: op)
    }

    static func statistics(_ points: [AnalyzeDataPoint], _ question: RecordQuestion, op: String = "summary") -> FactValue {
        guard !points.isEmpty else { return .missing(reason: .notRecorded, detail: "no values") }
        var series = AnalyzeDataSeries(analyzeSourceKey: "")
        series.analyzePoints = points
        if op == "trend" { return .record(AnalyzeDataReport.analyzeDataTrendFields(series)) }
        let range = CompactToolRouter.analyzeDataNormalRange(series, metric: question.measure.metric ?? "")
        return .record(AnalyzeDataReport.analyzeDataSummaryFields(series).merging(range) { current, _ in current })
    }
}

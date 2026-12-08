import Foundation

// Workout answers beyond one measure: zones, splits, weekly counts and tags.

extension RecordAnswerer {
    /// A pace with no sport named is the runs', when there are any: a ride's or a row's can't be averaged with them.
    func withPaceSport(_ question: RecordQuestion, days: [RecordDays]) async -> RecordQuestion {
        guard question.measure == .pace, question.activity == .any else { return question }
        var runs = question
        runs.activity = .run
        guard case .record = await analyze(runs, days.first ?? lastDays(90), op: "summary") else { return question }
        return runs
    }

    private func name(_ workout: Fields) -> String {
        let day = Self.date(workout["date"]).map { " on \(Self.longDay(FactLocalDay.formatter().string(from: $0)))" } ?? ""
        return "\(workout["sport"].flatMap(Self.string)?.replacingOccurrences(of: "_", with: " ").lowercased() ?? "workout")\(day)"
    }

    private func none(_ question: RecordQuestion, _ span: RecordDays, of what: String) -> String {
        "No \(question.activity.noun) with \(what) is recorded \(span.isOneDay ? "on \(Self.longDay(span.first))" : spanPhrase(span))."
    }

    /// Time in each heart-rate zone: one workout's, or the total over several days.
    func zones(_ question: RecordQuestion, days: RecordDays?) async -> String? {
        let isLatest = days == nil && question.work == .one
        let span = days ?? lastDays(isLatest ? 90 : 30)
        guard let recorded = await workouts(question, span) else { return nil }
        let zoned = recorded.compactMap { workout -> (workout: Fields, seconds: [Double])? in
            guard case let .list(items)? = workout["hr_zone_seconds"] else { return nil }
            let seconds = items.compactMap { Self.number($0) }
            return seconds.reduce(0, +) > 0 ? (workout, seconds) : nil
        }
        guard let last = zoned.last else { return none(question, span, of: "heart rate zones") }
        let counted = isLatest ? [last] : zoned
        let totals = (0 ..< (counted.map(\.seconds.count).max() ?? 0)).map { zone in counted.reduce(0) { $0 + ($1.seconds.indices.contains(zone) ? $1.seconds[zone] : 0) } }
        let all = totals.reduce(0, +)
        let parts = totals.enumerated().filter { $0.element >= 30 }.map { "zone \($0.offset + 1) \(RecordQuestion.Measure.minutesText($0.element / 60)) (\(Int(($0.element / all * 100).rounded()))%)" }
        let title = counted.count == 1 ? "Your \(name(counted[0].workout))" : "Your \(counted.count) \(question.activity.noun)s with heart rate zones \(spanPhrase(span))"
        return "\(title): \(parts.joined(separator: ", "))."
    }

    /// Each split of the latest workout asked about, and the fastest and slowest.
    func splits(_ question: RecordQuestion, days: RecordDays?) async -> String? {
        let span = days ?? lastDays(90)
        guard let recorded = await workouts(question, span) else { return nil }
        for workout in recorded.reversed() {
            guard let id = workout["id"].flatMap(Self.string), case let .record(full) = await registry.resolveAsync("workout.by_id(\(id))") else { continue }
            if let sentence = splitSentence(workout, splits: AnalyzeDataReport.analyzeDataRecords(full["splits"] ?? .list([])), count: Self.number(full["split_count"])) { return sentence }
        }
        return none(question, span, of: "splits")
    }

    /// A long workout's record lists only its first splits, which the sentence then says.
    private func splitSentence(_ workout: Fields, splits: [Fields], count: Double?) -> String? {
        let paces = splits.enumerated().compactMap { index, split in Self.number(split["pace_sec_per_km"]).map { (number: index + 1, pace: $0) } }
        guard let fastest = paces.min(by: { $0.pace < $1.pace }), let slowest = paces.max(by: { $0.pace < $1.pace }) else { return nil }
        let names = { (activity: RecordQuestion.Activity) in activity.sportNames?.contains(workout["sport"].flatMap(Self.string) ?? "") ?? false }
        let pace = RecordQuestion(measure: .pace, work: .one, activity: names(.ride) ? .ride : names(.row) ? .row : .run)
        let part = count.map { Int($0) > splits.count ? " Of its first \(splits.count) splits (it has \(Int($0))):" : "" } ?? ""
        let ends = "Fastest was number \(fastest.number) at \(text(fastest.pace, pace)), slowest number \(slowest.number) at \(text(slowest.pace, pace))."
        return "Your \(name(workout)).\(part) \(ends)\n" + paces.map { "\($0.number): \(text($0.pace, pace))" }.joined(separator: "\n")
    }

    /// HRV from the workout's own beats, which is far lower than a night's.
    func workoutHRV(_ question: RecordQuestion, days: RecordDays?) async -> String? {
        let span = days ?? lastDays(90)
        guard let recorded = await workouts(question, span) else { return nil }
        let key = question.measure == .rmssd ? "hrv_rmssd_ms" : "hrv_sdnn_ms"
        guard let workout = recorded.last(where: { (Self.number($0[key]) ?? 0) > 0 }), let value = Self.number(workout[key]) else { return none(question, span, of: "HRV") }
        return "Your \(question.measure.phrase) was \(text(value, question)) during your \(name(workout)). It drops with effort, so it can't be compared with a night's."
    }

    /// The hottest, coldest or average temperature worked out in.
    func workoutTemperature(_ question: RecordQuestion, days: RecordDays?) async -> String? {
        let span = days ?? lastDays(90)
        guard let recorded = await workouts(question, span) else { return nil }
        let warm = recorded.compactMap { workout in Self.number(workout["weather_temperature_c"]).map { (workout: workout, degrees: $0) } }
        func text(_ degrees: Double) -> String { UnitDisplay.unitDisplayText("weather_temperature_c", degrees, units: units) ?? "" }
        guard let hottest = warm.max(by: { $0.degrees < $1.degrees }), let coldest = warm.min(by: { $0.degrees < $1.degrees }) else { return none(question, span, of: "weather") }
        switch question.work {
        case .highest: return "The hottest was your \(name(hottest.workout)), at \(text(hottest.degrees))."
        case .lowest: return "The coldest was your \(name(coldest.workout)), at \(text(coldest.degrees))."
        default: return "It averaged \(text(warm.map(\.degrees).reduce(0, +) / Double(warm.count))) over \(warm.count) \(question.activity.noun)\(warm.count == 1 ? "" : "s") \(spanPhrase(span)), from \(text(coldest.degrees)) to \(text(hottest.degrees))."
        }
    }

    /// Workouts a week over the days asked about, against the same length of time before.
    func weeklyCount(_ question: RecordQuestion, days: RecordDays?) async -> String? {
        let span = days ?? lastDays(28)
        guard let length = AnalyzeDataMath.analyzeDataDayOffsets([span.first, span.last])?.last.map({ $0 + 1 }), length >= 1 else { return nil }
        let before = RecordDays(first: RecordTimes.shifted(span.first, by: -Int(length)), last: RecordTimes.shifted(span.first, by: -1))
        guard let now = await workouts(question, span)?.count, let then = await workouts(question, before)?.count else { return nil }
        let noun = question.activity.noun
        let weekly = length >= 14 ? ", about \((Double(now) / length * 7).formatted(.number.precision(.fractionLength(0 ... 1)).locale(Locale(identifier: "en_US_POSIX")))) a week" : ""
        return "You have \(now) \(noun)\(now == 1 ? "" : "s") recorded \(spanPhrase(span))\(weekly). The \(Int(length)) days before had \(then)."
    }

    /// Everything tagged over the days asked about, when no one tag is named.
    func allTags(_ days: RecordDays?) async -> String? {
        let span = days ?? lastDays(30)
        guard let found = await rows("tags.list(\(span.period))") else { return nil }
        let lines = found.reversed().compactMap { item -> String? in
            guard let day = item["date"].flatMap(Self.string), case let .list(tags)? = item["tags"] else { return nil }
            return "\(Self.shortDay(day)): \(tags.compactMap(Self.string).joined(separator: ", "))"
        }
        let when = span.isOneDay ? "on \(Self.longDay(span.first))" : spanPhrase(span)
        return lines.isEmpty ? "Nothing is tagged \(when)." : "Your tags \(when):\n" + lines.suffix(31).joined(separator: "\n")
    }
}

import Foundation

/// Answers a question about the user's records without a model: the lookups
/// and sums are `analyze_data`'s and the catalog's own, and the sentence
/// always names the days it is about. Nil when the records can't answer it
/// this way; the question then goes to the model.
@MainActor
struct RecordAnswerer {
    let registry: FactResolverRegistry
    let units: UnitDisplay.Units
    /// The app's analysis of the latest readings, when the turn has one.
    var context: AssistantContext?

    typealias Fields = [String: FactValue]
    /// Whether dates are written with their year.
    @TaskLocal static var showsYears = false
    var today: String { FactLocalDay.formatter().string(from: registry.now()) }

    func answer(_ question: RecordQuestion, days: [RecordDays]) async -> String? {
        guard days.count <= (question.work == .compare ? 2 : 1) else { return nil }
        if let refusal = notRecorded(question) { return refusal }
        if [.rmssd, .sdnn].contains(question.measure), isDuringAWorkout(question) { return await workoutHRV(question, days: days.first) }
        if question.work == .usual || (question.work == .compare && days.isEmpty), let usual = await RecordInsights(records: self, context: context).against(question, on: days.first) { return usual }
        // "Compare this month to last month" reads as sleep or workouts as a whole: both are in the overview.
        if question.work == .compare, question.activity == .any, [.sleepSummary, .workoutSummary].contains(question.measure) {
            if days.isEmpty, question.measure == .workoutSummary { return await weeklyCount(question, days: nil) }
            return await answer(RecordQuestion(measure: .overview, work: .compare), days: days)
        }
        switch question.measure {
        case .bedtime, .wakeTime: return await clockAnswer(question, days: days)
        case .nap: return await napAnswer(question, days: days.first)
        case .sleepSummary: return await sleepSummary(question, days: days.first)
        case .weather, .workoutSummary: return await workoutAnswer(question, days: days.first)
        case .tags: return await tagAnswer(question, days: days.first)
        case .lowestTime, .heartRateAt, .hrvDetail, .shortReading, .zones, .splits: return await detail(question, days: days.first)
        case .streak, .race, .fresh, .activity, .profile, .device, .heartRateNow: return await RecordStatus(records: self).answer(question, days: days.first)
        case .load, .vo2max, .why, .advice, .overview, .usual, .untracked: return await RecordInsights(records: self, context: context).answer(question, days: days)
        default: return await metricAnswer(question, days: days)
        }
    }

    private func detail(_ question: RecordQuestion, days: RecordDays?) async -> String? {
        switch question.measure {
        case .lowestTime: return await lowestTime(question, days: days)
        case .heartRateAt: return await heartRate(at: question, days: days)
        case .hrvDetail: return await hrvDetail(days)
        case .shortReading: return await shortReadings(days)
        case .zones: return await zones(question, days: days)
        case .splits: return await splits(question, days: days)
        default: return nil
        }
    }

    /// A sport the app has no workouts for, or a night's measure asked of a
    /// workout. "How did I sleep after the race" only mentions one.
    func notRecorded(_ question: RecordQuestion) -> String? {
        if question.measure.isWorkout, question.activity == .swim { return "Emuqu doesn't record swims." }
        guard [.spo2, .respiratory, .wristTemp].contains(question.measure), isDuringAWorkout(question) else { return nil }
        return "Your \(question.measure.phrase) is only recorded overnight, not during a workout."
    }

    private func isDuringAWorkout(_ question: RecordQuestion) -> Bool { question.words.lowercased().contains(#/\b(during|while)\b.*\b(run|running|ride|riding|bike|walk|walking|hike|hiking|row|rowing|race|workout|training|lifting|crossfit)\b/#) }

    // MARK: - One measure

    private func metricAnswer(_ asked: RecordQuestion, days: [RecordDays]) async -> String? {
        let question = await withPaceSport(asked, days: days)
        // "How many nights did I drink and what were my scores" is about those nights, whatever the sum.
        if [.tagged, .count, .list].contains(question.work), question.logged != .none, !question.measure.isWorkout { return await taggedAnswer(question, days: days.first) }
        switch question.work {
        case .compare where !days.isEmpty: return await comparison(question, days: days)
        case .count: return await counted(question, days: days.first)
        default: break
        }
        guard let span = await span(for: question, named: days.first) else { return nothingRecorded(question) }
        let result = await analyze(question, span, op: question.work == .trend ? "trend" : "summary")
        guard case let .record(fields) = result else { return absent(result, question, span) }
        return sentence(question, span, fields)
    }

    private func sentence(_ question: RecordQuestion, _ span: RecordDays, _ fields: Fields) -> String? {
        let points = Self.points(fields)
        if let single = singleDay(question, span, points) { return single }
        guard let mean = Self.number(fields["mean"]) else { return nil }
        let over = "\(spanPhrase(span)) (\(count(Self.number(fields["n"]) ?? 0, question)))"
        switch question.work {
        case .lowest, .highest: return extreme(question, fields, over: over)
        case .list where points.isEmpty: return "Your \(subject(question)) averaged \(text(mean, question)) \(over). Ask for a month or less to see each one."
        case .list: return "Your \(subject(question)) \(over):\n" + points.map { "\(Self.shortDay($0.day)): \(text($0.amount, question))" }.joined(separator: "\n")
        case .trend:
            guard let slope = Self.number(fields["slope_per_week"]) else { return nil }
            let (more, less) = question.measure == .pace ? ("slowing by", "getting faster by") : ("up", "down")
            let way = slope == 0 ? "flat" : "\(slope > 0 ? more : less) about \(change(slope, question)) a week"
            return "Your \(subject(question)) is \(way) \(over), averaging \(text(mean, question))."
        case .total where Self.summable.contains(question.measure): return total(question, fields, over: over)
        default: return "Your \(subject(question)) averaged \(text(mean, question)) \(over)."
        }
    }

    /// The one value there is, or each workout of the one day asked about.
    private func singleDay(_ question: RecordQuestion, _ span: RecordDays, _ points: [(day: String, amount: Double)]) -> String? {
        if points.count == 1, let only = points.first { return "Your \(subject(question)) was \(text(only.amount, question)) \(dayPhrase(only.day, question.measure))." }
        guard span.isOneDay, question.measure.isWorkout, question.work == .one, !points.isEmpty else { return nil }
        return "Your \(subject(question)) on \(Self.longDay(span.first)): \(points.map { text($0.amount, question) }.joined(separator: ", then "))."
    }

    /// A pace is seconds per kilometre, so the fastest is the smallest; the best recording has the fewest noisy beats.
    private func extreme(_ question: RecordQuestion, _ fields: Fields, over: String) -> String? {
        let side = (question.work == .lowest) == ![.pace, .signal].contains(question.measure) ? "min" : "max"
        guard let amount = Self.number(fields[side]), case let .string(day)? = fields["\(side)_date"] else { return nil }
        return "Your \(question.measure.extremeWord(isLeast: side == "min")) \(subject(question)) \(over) was \(text(amount, question)) \(dayPhrase(day, question.measure))."
    }

    private func total(_ question: RecordQuestion, _ fields: Fields, over: String) -> String? {
        Self.number(fields["sum"]).map { sum in
            "Your total \(subject(question)) \(over) was \(text(sum, question))."
        }
    }

    /// What adds up over several days; a total of anything else is its average.
    private static let summable: Set<RecordQuestion.Measure> = [.distance, .duration, .elevation, .calories, .effort, .sleepTime, .inBed, .deep, .rem, .light, .awake, .wakeups]

    private func comparison(_ question: RecordQuestion, days: [RecordDays]) async -> String? {
        guard days.count == 2 || (days.count == 1 && days[0].last < today) else { return nil }
        // Against one day, last night; against a longer time, the last 30 days.
        let pair = days.count == 2 ? days : [days[0].isOneDay ? RecordDays(first: today, last: today) : lastDays(30)] + days
        var sides: [(phrase: String, amount: Double)] = []
        for span in pair {
            let result = await analyze(question, span, op: "summary")
            guard case let .record(fields) = result, let mean = Self.number(fields["mean"]) else { return absent(result, question, span) }
            let when = span.isOneDay ? dayPhrase(span.first, question.measure) : "on average \(spanPhrase(span))"
            sides.append(("\(text(mean, question)) \(when)", mean))
        }
        let gap = sides[0].amount - sides[1].amount
        let difference = gap == 0 ? "the same" : "a difference of \(change(gap, question))"
        return "Your \(subject(question)) was \(sides[0].phrase), and \(sides[1].phrase): \(difference)."
    }

    /// The measure on nights with something logged against the rest, and
    /// each tagged night when there are few enough to read.
    private func taggedAnswer(_ question: RecordQuestion, days: RecordDays?) async -> String? {
        guard let tag = question.logged.tagName else { return nil }
        let span = days ?? lastDays(365)
        guard let points = await series(question, span), let found = await rows("tags.tagged_in_period(\(tag),\(span.period))") else { return nil }
        let tagged = Set(found.compactMap { $0["date"].flatMap(Self.string) })
        let with = points.filter { tagged.contains($0.analyzeDay) }, without = points.filter { !tagged.contains($0.analyzeDay) }
        guard !with.isEmpty else { return "No night tagged \(tag) has \(question.measure.phrase) recorded \(spanPhrase(span))." }
        let rest = without.isEmpty ? "" : ", against \(text(Self.mean(without), question)) on your other nights"
        let each = with.count > 7 ? "" : with.map { "\n\(Self.shortDay($0.analyzeDay)): \(text($0.analyzeAmount, question))" }.joined()
        return "On the \(count(Double(with.count), question)) tagged \(tag) \(spanPhrase(span)), your \(question.measure.phrase) averaged \(text(Self.mean(with), question))\(rest).\(each)"
    }

    private static func mean(_ points: [AnalyzeDataPoint]) -> Double { points.map(\.analyzeAmount).reduce(0, +) / Double(max(points.count, 1)) }

    /// The days a question means when it names none: the latest night or
    /// workout for one value, else the last week to list and month to sum up.
    private func span(for question: RecordQuestion, named: RecordDays?) async -> RecordDays? {
        if let named { return named }
        switch question.work {
        case .one:
            let result = await analyze(question, lastDays(question.measure.isWorkout ? 90 : 14), op: "summary")
            guard case let .record(fields) = result, case let .string(day)? = fields["last_date"] else { return nil }
            return RecordDays(first: day, last: day)
        case .list: return lastDays(7)
        default: return lastDays(30)
        }
    }
}

// MARK: - Nights read whole

extension RecordAnswerer {
    private func sleepSummary(_ question: RecordQuestion, days: RecordDays?) async -> String? {
        guard question.work == .one, days?.isOneDay ?? true else {
            return await answer(RecordQuestion(measure: .sleepTime, work: question.work == .one ? .average : question.work, logged: question.logged), days: [days].compactMap { $0 })
        }
        guard let found = await nights(.sleep, days ?? lastDays(14)) else { return nil }
        guard let night = found.last, let day = night["woke_on"].flatMap(Self.string),
              let slept = Self.number(night["total_sleep_minutes"]) else { return "No sleep is recorded \(days.map { dayPhrase($0.first, .sleepTime) } ?? "in the last 14 days")." }
        let parts = [("deep sleep", "deep_minutes"), ("REM sleep", "rem_minutes"), ("awake", "awake_minutes")].compactMap { name, key in
            Self.number(night[key]).map { "\(RecordQuestion.Measure.minutesText($0)) \(name)" }
        }
        let efficiency = Self.number(night["efficiency_percent"]).map { " Sleep efficiency was \(Int($0.rounded()))%." } ?? ""
        return "You slept \(RecordQuestion.Measure.minutesText(slept)) \(dayPhrase(day, .sleepTime))\(parts.isEmpty ? "" : ", with " + parts.joined(separator: ", ")).\(efficiency)"
    }
}

// MARK: - Workouts and tags

extension RecordAnswerer {
    private func workoutAnswer(_ question: RecordQuestion, days: RecordDays?) async -> String? {
        if question.measure == .weather, ![.one, .list].contains(question.work) { return await workoutTemperature(question, days: days) }
        switch question.work {
        case .highest, .lowest: return await metricAnswer(RecordQuestion(measure: .effort, work: question.work, activity: question.activity), days: [days].compactMap { $0 })
        case .trend, .average: return await weeklyCount(question, days: days)
        default: break
        }
        let isCount = [.count, .total].contains(question.work)
        let span = days ?? lastDays(question.work == .one ? 90 : question.work == .list ? 7 : 30)
        guard let workouts = await workouts(question, span) else { return nil }
        let when = span.isOneDay ? "on \(Self.longDay(span.first))" : spanPhrase(span)
        guard let last = workouts.last else { return "No \(question.activity.noun) is recorded \(when)." }
        if question.work == .one, days == nil { return line(last, question.measure, dayText: Self.longDay) }
        let noun = question.activity.noun + (workouts.count == 1 ? "" : "s")
        if isCount { return "You have \(workouts.count) \(noun) recorded \(when)." }
        guard workouts.count <= 12 else { return "You have \(workouts.count) \(noun) recorded \(when)." }
        return workouts.compactMap { line($0, question.measure, dayText: Self.longDay) }.joined(separator: "\n")
    }

    private func line(_ workout: Fields, _ measure: RecordQuestion.Measure, dayText: (String) -> String) -> String? {
        guard let date = Self.date(workout["date"]) else { return nil }
        let name = workout["sport"].flatMap(Self.string) ?? "Workout"
        let clock = Calendar.current.dateComponents([.hour, .minute], from: date)
        let day = dayText(FactLocalDay.formatter().string(from: date)) + " at \(Self.clockText((clock.hour ?? 0) * 60 + (clock.minute ?? 0)))"
        if measure == .weather { return weather(workout, name: name, day: day) }
        let shown = [("distance_m", ""), ("duration_sec", ""), ("avg_pace_sec_per_km", ""), ("mean_hr_bpm", " average heart rate"), ("elevation_gain_m", " of climbing")]
        return "\(name) on \(day): \(shown.compactMap { key, after in part(workout, key).map { $0 + after } }.joined(separator: ", "))."
    }

    private func part(_ workout: Fields, _ key: String) -> String? {
        guard let amount = Self.number(workout[key]), let measure = RecordQuestion.Measure.allCases.first(where: { $0.metric == key }) else { return nil }
        return measure.text(amount, units: units)
    }

    private func weather(_ workout: Fields, name: String, day: String) -> String {
        func display(_ key: String) -> String? { Self.number(workout[key]).flatMap { UnitDisplay.unitDisplayText(key, $0, units: units) } }
        let parts = [workout["weather_conditions"].flatMap(Self.string), display("weather_temperature_c"), display("weather_wind_kmh").map { "wind \($0)" }].compactMap { $0 }
        return parts.isEmpty ? "No weather is recorded for your \(name.lowercased()) on \(day)." : "\(name) on \(day): \(parts.joined(separator: ", "))."
    }

    private func tagAnswer(_ question: RecordQuestion, days: RecordDays?) async -> String? {
        guard let tag = question.logged.tagName else { return await allTags(days) }
        let span = days ?? lastDays(question.work == .one ? 365 : 30)
        guard let found = await rows("tags.tagged_in_period(\(tag),\(span.period))") else { return nil }
        let tagged = Set(found.compactMap { $0["date"].flatMap(Self.string) }).sorted()
        let when = span.isOneDay ? "on \(Self.longDay(span.first))" : spanPhrase(span)
        guard let latest = tagged.last else { return "Nothing is tagged \(tag) \(when)." }
        if question.work == .one, days == nil { return "You last tagged \(tag) on \(Self.longDay(latest))." }
        guard tagged.count <= 31 else { return "\(tagged.count) days are tagged \(tag) \(when), the latest on \(Self.longDay(latest))." }
        return "\(tagged.count) \(tagged.count == 1 ? "day is" : "days are") tagged \(tag) \(when): \(tagged.map(Self.shortDay).joined(separator: ", "))."
    }
}

// MARK: - Words

extension RecordAnswerer {
    func lastDays(_ count: Int) -> RecordDays { RecordDays(first: RecordTimes.shifted(today, by: 1 - count), last: today) }

    func text(_ amount: Double, _ question: RecordQuestion) -> String {
        // A cyclist's pace is a speed, and a rower's is per 500 m.
        switch (question.measure, question.activity) {
        case (.pace, .ride) where amount > 0: return UnitDisplay.unitSpeedText(1000 / amount, length: units.length)
        case (.pace, .row):
            let split = Int((amount / 2).rounded())
            return "\(split / 60):\(String(format: "%02d", split % 60)) /500m"
        default: return question.measure.text(amount, units: units)
        }
    }

    func subject(_ question: RecordQuestion) -> String {
        if question.measure == .pace, question.activity == .ride { return "ride speed" }
        return question.measure.isWorkout && question.activity.noun != "workout" ? "\(question.activity.noun) \(question.measure.phrase.replacingOccurrences(of: "workout ", with: ""))" : question.measure.phrase
    }

    /// The size of a change. A pace change stays in seconds: formatted as a
    /// pace it would read as one.
    func change(_ amount: Double, _ question: RecordQuestion) -> String {
        let measure = question.measure
        guard measure == .pace else { return measure.text(abs(amount), units: units).replacingOccurrences(of: "+", with: "") }
        let perMile = RecordQuestion.Measure.pace.text(300, units: units).hasSuffix("/mi")
        return "\(Int((abs(amount) * (perMile ? 1.609344 : 1)).rounded())) seconds per \(perMile ? "mile" : "kilometre")"
    }

    func count(_ number: Double, _ question: RecordQuestion) -> String {
        let noun = question.measure.isWorkout ? question.activity.noun : "night"
        return "\(Int(number)) \(noun)\(number == 1 ? "" : "s")"
    }

    func dayPhrase(_ day: String, _ measure: RecordQuestion.Measure) -> String {
        if measure.isWorkout { return "on \(Self.longDay(day))" }
        if measure == .recovery { return day == today ? "this morning" : "on \(Self.longDay(day))" }
        return day == today ? "last night" : "the night you woke up on \(Self.longDay(day))"
    }

    func spanPhrase(_ span: RecordDays) -> String { span == .all(to: today) ? "in all your records" : "from \(Self.shortDay(span.first)) to \(Self.shortDay(span.last))" }

    func nothingRecorded(_ question: RecordQuestion) -> String { "There's no recent record of your \(subject(question))." }

    /// "Nothing recorded" when that is the finding; nil for any other failure.
    private func absent(_ value: FactValue, _ question: RecordQuestion, _ span: RecordDays) -> String? {
        guard case let .missing(reason, _) = value, reason == .notRecorded else { return nil }
        return "There's no record of your \(subject(question)) \(span.isOneDay ? dayPhrase(span.first, question.measure) : spanPhrase(span))."
    }

    static func points(_ fields: Fields) -> [(day: String, amount: Double)] {
        guard case let .list(values)? = fields["values"] else { return [] }
        return values.compactMap { value in
            guard case let .record(point) = value, let day = point["date"].flatMap(string), let amount = number(point["value"]) else { return nil }
            return (day, amount)
        }
    }

    static let number = AnalyzeDataReport.analyzeDataNumber

    /// The reply when an Apple Health read behind the answer failed or timed
    /// out (`isUnanswered`): it says nothing about whether there is data.
    static let healthUnanswered = "Apple Health couldn't be read just now. Try again in a moment."

    /// Whether `value` is a Health-backed lookup that went unanswered rather
    /// than one that found nothing: `.missing(.notYetComputed)`, the reason
    /// an unanswered read carries (`HealthFactAnswer.unanswered`,
    /// `UserProfileNamespace.profileFieldValue`). Any other missing reason
    /// (an unknown key, partial data) is not a Health read that failed.
    static func isUnanswered(_ value: FactValue) -> Bool {
        guard case let .missing(reason, _) = value else { return false }
        return reason == .notYetComputed
    }

    static func string(_ value: FactValue) -> String? {
        if case let .string(text) = value { return text }
        return nil
    }

    static func date(_ value: FactValue?) -> Date? {
        switch value {
        case let .date(date)?: date
        case let .string(text)?: attempt("RecordAnswerer.date") { try Date(text, strategy: .iso8601) }
        default: nil
        }
    }

    /// Minutes after noon as a clock time.
    static func clock(_ minutes: Double) -> String { clockText(((Int(minutes.rounded()) + 720) % 1440 + 1440) % 1440) }

    /// Minutes after midnight as a clock time.
    static func clockText(_ total: Int) -> String {
        "\((total / 60 + 11) % 12 + 1):\(String(format: "%02d", total % 60)) \(total < 720 ? "AM" : "PM")"
    }

    static func longDay(_ day: String) -> String { dayText(day, "EEEE, MMMM d") }
    static func shortDay(_ day: String) -> String { dayText(day, "EEE MMM d") }

    static func monthDay(_ day: String) -> String { dayText(day, "MMMM d") }

    static func dayText(_ day: String, _ format: String) -> String {
        guard let date = FactLocalDay.formatter().date(from: day) else { return day }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = showsYears ? format + ", yyyy" : format
        return formatter.string(from: date)
    }
}

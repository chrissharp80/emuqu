import Foundation

/// Answers that are the app's own judgement rather than one number: why a
/// score is what it is, whether to train, how the user is doing. The words
/// and the verdicts are the ones the app's screens show.
@MainActor
struct RecordInsights {
    let records: RecordAnswerer
    let context: AssistantContext?

    private static let shown: [RecordQuestion.Measure] = [.rmssd, .restingHR, .sleepTime]

    func answer(_ question: RecordQuestion, days named: [RecordDays]) async -> String? {
        if question.work == .compare, question.measure == .overview { return await comparison(named) }
        let days = named.first
        switch question.measure {
        case .untracked: return "Emuqu doesn't record that."
        case .load: return await load(days)
        case .vo2max: return await vo2max(question, days)
        case .why: return await isOneNight(days) ? why(on: days?.first) : overview(days)
        case .usual: return await isOneNight(days) ? usual(on: days?.first) : overview(days)
        case .advice: return days.map { $0.last == records.today } ?? true ? await advice() : await overview(days)
        case .overview: return await overview(days)
        default: return nil
        }
    }

    private func isOneNight(_ days: RecordDays?) -> Bool { days?.isOneDay ?? true }

    // MARK: - Today's judgement

    /// The stored 0–10 score as the 0–100 one shown, or "unavailable" for a
    /// non-finite score.
    private static func scoreSentence(_ score10: Double) -> String {
        guard let shown = ScoreVerdict.shownScore(score10 * 10) else { return "Your recovery score is unavailable" }
        return "Your recovery score is \(shown)"
    }

    /// The recovery card's advice, which the shared training rule
    /// (`TrainingAdviceGate`) has already held back where the load asks for it.
    private func advice() async -> String? {
        if let reading = readingFromToday, let message = reading.scoreMessage {
            return join([reading.recoveryScore.map(Self.scoreSentence), message])
        }
        let score = await latestNight(nil) == records.today ? await records.answer(RecordQuestion(measure: .recovery, work: .one), days: []) : "There's no reading from this morning yet"
        return join([score, await trajectory() ?? Self.noLoadYet])
    }

    private func overview(_ days: RecordDays?) async -> String? {
        if let days, !days.isOneDay { return await trend(over: days) }
        let day = days?.first
        let isLatest = day == nil || day == records.today
        let score = await records.answer(RecordQuestion(measure: .recovery, work: .one), days: [days].compactMap { $0 })
        return join([score, isLatest ? context?.analysisSummary?.analysisExplanation : nil, await usual(on: day)])
    }

    /// The factors stored when the night was scored, strongest pull first.
    private func why(on day: String?) async -> String? {
        guard let night = await latestNight(day) else { return "There's no scored night \(day.map { records.dayPhrase($0, .recovery) } ?? "yet")." }
        guard case let .record(fields) = await records.registry.resolveAsync("recovery.breakdown.by_date(\(night))"), let score = RecordAnswerer.number(fields["score"]) else {
            return await usual(on: night)
        }
        let factors = AnalyzeDataReport.analyzeDataRecords(fields["factors"] ?? .list([])).sorted { (RecordAnswerer.number($0["score"]) ?? 0) < (RecordAnswerer.number($1["score"]) ?? 0) }
        let reasons = factors.compactMap { factor -> String? in
            guard let label = factor["label"].flatMap(RecordAnswerer.string), let detail = factor["detail"].flatMap(RecordAnswerer.string), let part = RecordAnswerer.number(factor["score"]) else { return nil }
            return "\(label) \(Int(part.rounded())) out of 100: \(detail)"
        }
        let penalties = if case let .list(items)? = fields["penalties"] { items.compactMap(RecordAnswerer.string) } else { [String]() }
        let cause = night == records.today ? context?.analysisSummary?.probableCauses.first?.explanation : nil
        return join(["Your recovery score was \(Int(score.rounded())) \(records.dayPhrase(night, .recovery))."] + reasons + penalties + [cause])
    }

    // MARK: - Against the user's own normal

    /// One measure against the user's usual; nil for one that has no number.
    func against(_ asked: RecordQuestion, on days: RecordDays?) async -> String? {
        guard asked.measure.metric != nil, days?.isOneDay ?? true else { return nil }
        guard asked.measure.isWorkout else { return await usual(on: days?.first, measures: [asked.measure]) }
        var question = await records.withPaceSport(asked, days: [days].compactMap { $0 })
        question.work = .one
        let end = days?.first ?? records.today
        guard case let .record(past) = await records.analyze(question, RecordDays(first: RecordTimes.shifted(end, by: -89), last: end), op: "summary"),
              let day = past["last_date"].flatMap(RecordAnswerer.string), days == nil || day == end,
              let value = await mean(question, RecordDays(first: day, last: day)), let average = RecordAnswerer.number(past["mean"]) else { return nil }
        return "Your \(records.subject(question)) was \(records.text(value, question)) \(records.dayPhrase(day, question.measure)), against an average of \(records.text(average, question)) over the 90 days to then."
    }

    /// Each number of the night beside the user's usual range of the 30 days to it.
    func usual(on day: String?, measures: [RecordQuestion.Measure] = shown) async -> String? {
        guard let night = await latestNight(day) else { return nil }
        var lines: [String] = []
        for measure in measures {
            let question = RecordQuestion(measure: measure, work: .one)
            guard let value = await mean(question, RecordDays(first: night, last: night)),
                  case let .record(month) = await records.analyze(question, RecordDays(first: RecordTimes.shifted(night, by: -29), last: night), op: "summary") else { continue }
            lines.append("\(measure.phrase.prefix(1).uppercased() + measure.phrase.dropFirst()) was \(measure.text(value, units: records.units))\(standing(value, month, measure)).")
        }
        return lines.isEmpty ? nil : (["\(night == records.today ? "Last night" : "The night you woke up on \(RecordAnswerer.longDay(night))"):"] + lines).joined(separator: " ")
    }

    private func standing(_ value: Double, _ month: RecordAnswerer.Fields, _ measure: RecordQuestion.Measure) -> String {
        guard let low = RecordAnswerer.number(month["normal_range_low"]), let high = RecordAnswerer.number(month["normal_range_high"]) else { return "" }
        // Whole numbers where they are precise enough: 51 to 57 bpm, but 13.6 to 14.9 breaths.
        let (least, most) = high < 30 ? (low, high) : (low.rounded(), high.rounded())
        let range = "\(measure.text(least, units: records.units)) to \(measure.text(most, units: records.units))"
        return ", \(value < low ? "below" : value > high ? "above" : "within") your usual \(range)"
    }

    /// What changed between last night and the night before.
    func changes() async -> String? {
        let lines = await pairs(RecordDays(first: records.today, last: records.today), RecordDays(first: RecordTimes.shifted(records.today, by: -1), last: RecordTimes.shifted(records.today, by: -1)))
        return lines.isEmpty ? nil : join(["Last night against the night before:"] + lines)
    }

    /// One time against another, or last night against the one time named.
    private func comparison(_ days: [RecordDays]) async -> String? {
        guard let second = days.last else { return await changes() }
        let first = days.count > 1 ? days[0] : RecordDays(first: records.today, last: records.today)
        let lines = await pairs(first, second)
        return lines.isEmpty ? nil : join(["\(name(first)) against \(name(second)):"] + lines)
    }

    private func name(_ days: RecordDays) -> String {
        days.isOneDay ? (days.first == records.today ? "Last night" : "the night you woke up on \(RecordAnswerer.longDay(days.first))") : "your average \(records.spanPhrase(days))"
    }

    /// The days asked about against the 30 days to their end.
    func trend(over days: RecordDays) async -> String? {
        let lines = await pairs(days, RecordDays(first: RecordTimes.shifted(days.last, by: -29), last: days.last))
        return lines.isEmpty ? nil : join(["Your averages \(records.spanPhrase(days)), against the 30 days to then:"] + lines)
    }

    private func pairs(_ days: RecordDays, _ others: RecordDays) async -> [String] {
        var lines: [String] = []
        for measure in [.recovery] + Self.shown {
            let question = RecordQuestion(measure: measure, work: .one)
            guard let now = await mean(question, days), let then = await mean(question, others) else { continue }
            lines.append("\(measure.phrase.prefix(1).uppercased() + measure.phrase.dropFirst()) \(measure.text(now, units: records.units)), from \(measure.text(then, units: records.units)).")
        }
        return lines
    }

    // MARK: - Training load and VO2 max

    private func load(_ days: RecordDays?) async -> String? {
        if let days, !days.isOneDay { return await load(over: days) }
        let isNow = days == nil || days?.first == records.today
        let source = isNow ? "training.trajectory" : "training.load.by_date(\(days?.first ?? ""))"
        guard case let .record(fields) = await records.registry.resolveAsync(source) else { return Self.noLoadYet }
        let numbers = [("fitness (CTL)", "ctl"), ("fatigue (ATL)", "atl"), ("form (TSB)", "tsb")].compactMap { name, key in
            RecordAnswerer.number(fields[isNow ? "current_\(key)" : key]).map { "\(name) \(Int($0.rounded()))" }
        }
        guard !numbers.isEmpty else { return Self.noLoadYet }
        return join(["Your \(numbers.joined(separator: ", "))\(isNow ? "" : " on \(RecordAnswerer.longDay(days?.first ?? ""))").", isNow ? await trajectory() : nil])
    }

    /// Where fitness and fatigue started and ended, and the load in between.
    private func load(over days: RecordDays) async -> String? {
        guard let samples = await records.rows("training.load.recent(\(days.period))"), let last = samples.first, let first = samples.last else { return Self.noLoadYet }
        let total = samples.compactMap { RecordAnswerer.number($0["trimp_that_day"]) }.reduce(0, +)
        let moves = [("fitness (CTL)", "ctl"), ("fatigue (ATL)", "atl"), ("form (TSB)", "tsb")].compactMap { name, key -> String? in
            guard let then = RecordAnswerer.number(first[key]), let now = RecordAnswerer.number(last[key]) else { return nil }
            return "\(name) went from \(Int(then.rounded())) to \(Int(now.rounded()))"
        }
        return "Your training load \(records.spanPhrase(days)) was \(Int(total.rounded())) in all; \(moves.joined(separator: ", "))."
    }

    private static let noLoadYet = "Your training load isn't ready yet. It builds from the workouts you record."

    /// The Load & Trajectory screen's verdict.
    private func trajectory() async -> String? {
        guard case let .record(fields) = await records.registry.resolveAsync("training.trajectory"), let raw = fields["trajectory"].flatMap(RecordAnswerer.string) else { return nil }
        return TrajectoryVerdict.allCases.first { $0.rawValue == raw }?.localizedNarrative
    }

    private func vo2max(_ question: RecordQuestion, _ days: RecordDays?) async -> String? {
        if question.work != .one || days != nil, case let .record(found) = await records.registry.resolveAsync("user.profile.vo2_max_trend"),
           let latest = RecordAnswerer.number(found["latest"]), let change = RecordAnswerer.number(found["change_30_days"]) {
            let english = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0 ... 1)).locale(Locale(identifier: "en_US_POSIX"))
            return "Your VO2 max is \(latest.formatted(english)), \(abs(change) < 0.05 ? "unchanged" : "\(change > 0 ? "up" : "down") \(abs(change).formatted(english))") over the last 30 days."
        }
        guard let value = RecordAnswerer.number(await records.registry.resolveAsync("user.profile.vo2_max")) else { return "There's no VO2 max yet. You can enter one in Settings or let Emuqu read Apple Health's estimate." }
        return "Your VO2 max is \(value.formatted(.number.precision(.fractionLength(0 ... 1)).locale(Locale(identifier: "en_US_POSIX"))))."
    }

    // MARK: - Parts

    private var readingFromToday: AssistantContext.SessionSnapshot? {
        context?.today.flatMap { Calendar.current.isDate($0.endDate ?? $0.startDate, inSameDayAs: records.registry.now()) ? $0 : nil }
    }

    private func latestNight(_ day: String?) async -> String? {
        if let day { return day }
        guard case let .record(fields) = await records.analyze(RecordQuestion(measure: .rmssd, work: .one), records.lastDays(14), op: "summary") else { return nil }
        return fields["last_date"].flatMap(RecordAnswerer.string)
    }

    private func mean(_ question: RecordQuestion, _ days: RecordDays) async -> Double? {
        guard case let .record(fields) = await records.analyze(question, days, op: "summary") else { return nil }
        return RecordAnswerer.number(fields["mean"])
    }

    private func join(_ sentences: [String?]) -> String {
        sentences.compactMap { $0 }.filter { !$0.isEmpty }.map { [".", ":", "!", "?"].contains($0.suffix(1)) ? $0 : $0 + "." }.joined(separator: " ")
    }

    /// A suggestion chip's answer; its long prompt is written for a model.
    func answer(_ chip: PrefabQuestion) async -> String? {
        switch chip {
        case .howAmIDoing: return await overview(nil)
        case .whyIsScoreThis: return await why(on: nil)
        case .shouldITrainHard: return await advice()
        case .whatChanged: return await changes()
        case .howVsBaseline: return await usual(on: nil, measures: [.rmssd, .restingHR, .respiratory, .sleepTime, .deep, .rem])
        case .wasSleepGood: return await usual(on: nil, measures: [.sleepTime, .efficiency, .deep, .rem, .awake])
        case .isTrainingLoadOK: return await load(nil)
        case .focusThisWeek:
            let steps = context?.analysisSummary?.actionableSteps.prefix(3).map { Optional($0) } ?? []
            return steps.isEmpty ? await trend(over: records.lastDays(7)) : join(steps)
        case .trendingUpDown: return await trend(over: records.lastDays(7))
        case .whatDoesHRVTellYou: return join([await usual(on: nil, measures: [.rmssd, .sdnn]), context?.analysisSummary?.analysisExplanation])
        }
    }
}

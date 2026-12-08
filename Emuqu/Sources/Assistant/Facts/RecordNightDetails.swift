import Foundation

// Answers read from a night's clock, its heart-rate curve or its shorter
// readings, and counts against a limit the question names.

extension RecordAnswerer {
    typealias ClockTime = (day: String, minutes: Double)

    private static let afterNoon = AnalyzeDataClock.analyzeClockAfterNoon

    private func clockTimes(_ measure: RecordQuestion.Measure, _ span: RecordDays) async -> [ClockTime]? {
        guard let found = await nights(.sleep, span) else { return nil }
        return Self.aroundTheirMiddle(found.compactMap { night in
            guard let day = night["woke_on"].flatMap(Self.string), let time = Self.date(night[measure == .bedtime ? "in_bed_start_iso" : "sleep_end_iso"]) else { return nil }
            return (day, Self.afterNoon(time))
        })
    }

    private static func aroundTheirMiddle(_ times: [ClockTime]) -> [ClockTime] {
        zip(times, AnalyzeDataClock.analyzeClockAroundMiddle(times.map(\.minutes))).map { ($0.day, $1) }
    }

    private static func average(_ times: [ClockTime]) -> Double { times.map(\.minutes).reduce(0, +) / Double(max(times.count, 1)) }

    func clockAnswer(_ question: RecordQuestion, days: [RecordDays]) async -> String? {
        if [.compare, .usual].contains(question.work), let answer = await clockComparison(question, days: days) { return answer }
        let named = days.first
        let span = named ?? lastDays(question.work == .one ? 14 : question.work == .list ? 7 : 30)
        guard let times = await clockTimes(question.measure, span) else { return nil }
        guard let last = times.last else { return "No \(question.measure.phrase) is recorded \(span.isOneDay ? dayPhrase(span.first, question.measure) : spanPhrase(span))." }
        if times.count == 1 || (question.work == .one && named == nil) { return "Your \(question.measure.phrase) was \(Self.clock(last.minutes)) \(dayPhrase(last.day, question.measure))." }
        return clockSentence(question, times, over: "\(spanPhrase(span)) (\(times.count) nights)")
    }

    private func clockSentence(_ question: RecordQuestion, _ times: [ClockTime], over: String) -> String? {
        let phrase = question.measure.phrase
        let mean = "Your \(phrase) averaged \(Self.clock(Self.average(times))) \(over)."
        switch question.work {
        case .list: return "Your \(phrase) \(over):\n" + times.map { "\(Self.shortDay($0.day)): \(Self.clock($0.minutes))" }.joined(separator: "\n")
        case .lowest, .highest:
            let isEarly = question.work == .lowest
            guard let found = isEarly ? times.min(by: { $0.minutes < $1.minutes }) : times.max(by: { $0.minutes < $1.minutes }) else { return nil }
            return "Your \(isEarly ? "earliest" : "latest") \(phrase) \(over) was \(Self.clock(found.minutes)) \(dayPhrase(found.day, question.measure))."
        case .trend:
            guard let days = AnalyzeDataMath.analyzeDataDayOffsets(times.map(\.day)), let slope = AnalyzeDataMath.analyzeDataLeastSquaresSlope(xs: days, ys: times.map(\.minutes)) else { return mean }
            let weekly = Int((slope * 7).rounded())
            return weekly == 0 ? "\(mean) It's holding steady." : "\(mean) It's getting about \(abs(weekly)) min \(weekly > 0 ? "later" : "earlier") a week."
        case .count:
            guard let clock = RecordWords.clock(in: question.words, isMorning: question.measure == .wakeTime) else { return mean }
            let middle = Self.average(times), limit = AnalyzeDataClock.analyzeClockNear(middle, Double((clock + 720) % 1440)), isBefore = RecordWords.isBefore(question.words)
            let matching = times.filter { isBefore ? $0.minutes < limit : $0.minutes >= limit }.count
            return "Your \(phrase) was \(isBefore ? "before" : "at or after") \(Self.clockText(clock)) on \(matching) of \(times.count) nights \(over.prefix { $0 != "(" }.trimmingCharacters(in: .whitespaces))."
        default: return mean
        }
    }

    private func clockComparison(_ question: RecordQuestion, days: [RecordDays]) async -> String? {
        let last = RecordDays(first: today, last: today)
        let pair = days.count == 2 ? days : question.work == .compare && days.first.map { $0 != last } ?? false ? [last, days[0]] : [days.first ?? last, lastDays(30)]
        var sides: [String] = []
        for span in pair {
            guard let times = await clockTimes(question.measure, span), !times.isEmpty else { return nil }
            sides.append("\(Self.clock(Self.average(times))) \(span.isOneDay ? dayPhrase(span.first, question.measure) : "on average \(spanPhrase(span))")")
        }
        return "Your \(question.measure.phrase) was \(sides[0]), and \(sides[1])."
    }

    // MARK: - The night's heart rate

    private static let askForOneNight = "That takes one night at a time. Try last night, or a date like March 3."

    private func oneNight(_ days: RecordDays?) async -> String? {
        if let days { return days.isOneDay ? days.first : nil }
        guard case let .record(fields) = await analyze(RecordQuestion(measure: .lowestHR, work: .one), lastDays(14), op: "summary") else { return nil }
        return fields["last_date"].flatMap(Self.string)
    }

    /// "When was it lowest in March" asks for the night, and then its time.
    private func lowestNight(_ question: RecordQuestion, _ days: RecordDays) async -> String? {
        guard let points = await series(RecordQuestion(measure: .lowestHR, work: .one), days) else { return nil }
        guard let night = points.min(by: { $0.analyzeAmount < $1.analyzeAmount }) else { return "There's no overnight heart rate recorded \(spanPhrase(days))." }
        return await lowestTime(question, days: RecordDays(first: night.analyzeDay, last: night.analyzeDay)).map { "\($0) That's the lowest \(spanPhrase(days))." }
    }

    /// The clock time is only in a single night's lookup, so several nights take one lookup each.
    func lowestTime(_ question: RecordQuestion, days: RecordDays?) async -> String? {
        if let days, !days.isOneDay, [.one, .lowest, .highest].contains(question.work) { return await lowestNight(question, days) }
        let isSeveral = days.map { !$0.isOneDay } ?? ![.one, .usual].contains(question.work)
        // Each night's beats are read for this, so a long stretch gives its last two weeks.
        let named = days ?? lastDays(7)
        let span = named.isLonger(than: 14) ? RecordDays(first: RecordTimes.shifted(named.last, by: -13), last: named.last) : named
        var wanted: [String] = []
        if isSeveral {
            guard case let .record(fields) = await analyze(RecordQuestion(measure: .lowestHR, work: .list), span, op: "summary") else { return nil }
            wanted = Self.points(fields).map(\.day)
        } else if let night = await oneNight(days) { wanted = [night] }
        var found: [(day: String, minutes: Double, bpm: Double?)] = []
        for day in wanted {
            guard case let .record(fields) = await registry.resolveAsync("hrv.by_date(\(day))"), let time = Self.date(fields["overnight_nadir_at_iso"]) else { continue }
            found.append((day, Self.afterNoon(time), Self.number(fields["overnight_nadir_hr_bpm"])))
        }
        guard let last = found.last else { return "There's no record of when your heart rate was lowest\(days.map { " \($0.isOneDay ? dayPhrase($0.first, .lowestHR) : spanPhrase($0))" } ?? "")." }
        if found.count == 1 { return "Your heart rate was lowest at \(Self.clock(last.minutes)) \(dayPhrase(last.day, .lowestHR))\(last.bpm.map { ": \(Int($0.rounded())) bpm" } ?? "")." }
        let lines = found.map { "\(Self.shortDay($0.day)): \(Self.clock($0.minutes))" }.joined(separator: "\n")
        return "Your heart rate was lowest at \(Self.clock(Self.average(Self.aroundTheirMiddle(found.map { ($0.day, $0.minutes) })))) on average \(spanPhrase(span)):\n\(lines)"
    }

    /// "My heart rate at 3am": the five minutes of the night's curve that hold it.
    func heartRate(at question: RecordQuestion, days: RecordDays?) async -> String? {
        guard let night = await oneNight(days) else { return Self.askForOneNight }
        guard case let .record(fields) = await registry.resolveAsync("hrv.timeline.by_date(\(night))") else { return "There's no heart-rate curve \(dayPhrase(night, .lowestHR))." }
        let curve = AnalyzeDataReport.analyzeDataRecords(fields["buckets"] ?? .list([])).compactMap { bucket -> (at: Date, bpm: Double)? in
            guard let at = Self.date(bucket["time_iso"]), let bpm = Self.number(bucket["hr_bpm"]) else { return nil }
            return (at, bpm)
        }
        guard let clock = RecordWords.clock(in: question.words) else { return thirds(of: curve, night: night) }
        return heartRate(at: clock, curve, minutes: Int(Self.number(fields["bucket_minutes"]) ?? 5), night: night)
    }

    private typealias Curve = [(at: Date, bpm: Double)]

    private func heartRate(at clock: Int, _ curve: Curve, minutes: Int, night: String) -> String? {
        guard let first = curve.first, let last = curve.last else { return nil }
        let wanted = curve.first { bucket in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: bucket.at)
            return (clock - (parts.hour ?? 0) * 60 - (parts.minute ?? 0) + 1440) % 1440 < minutes
        }
        guard let wanted else {
            return "Nothing was recorded at \(Self.clockText(clock)) \(dayPhrase(night, .lowestHR)). The recording ran from \(Self.clock(Self.afterNoon(first.at))) to \(Self.clock(Self.afterNoon(last.at)))."
        }
        return "Your heart rate was about \(Int(wanted.bpm.rounded())) bpm at \(Self.clockText(clock)) \(dayPhrase(night, .lowestHR))."
    }

    /// With no clock time named, how the night went from start to end.
    private func thirds(of curve: Curve, night: String) -> String? {
        guard curve.count >= 3 else { return nil }
        let means = (0 ..< 3).map { part in
            let third = curve[(curve.count * part / 3) ..< (curve.count * (part + 1) / 3)].map(\.bpm)
            return "\(Int((third.reduce(0, +) / Double(third.count)).rounded())) bpm"
        }
        return "Your heart rate averaged \(means[0]) in the first third of the night, \(means[1]) in the middle and \(means[2]) in the last third, \(dayPhrase(night, .lowestHR))."
    }

    func hrvDetail(_ days: RecordDays?) async -> String? {
        guard let night = await oneNight(days) else { return Self.askForOneNight }
        guard let fields = await nights(.hrv, RecordDays(first: night, last: night))?.last else { return "There's no overnight reading \(dayPhrase(night, .lowestHR))." }
        let names = [
            ("RMSSD", "rmssd_ms", " ms"), ("SDNN", "sdnn_ms", " ms"), ("pNN50", "pnn50_percent", "%"), ("LF/HF ratio", "lf_hf_ratio", ""),
            ("total power", "total_power_ms2", " ms²"), ("SD1", "sd1_ms", " ms"), ("SD2", "sd2_ms", " ms"), ("DFA alpha 1", "dfa_alpha1", ""), ("stress index", "stress_index", "")
        ]
        let parts = names.compactMap { name, key, unit in
            Self.number(fields[key]).map { "\(name) \($0.formatted(.number.precision(.fractionLength(0 ... ($0 < 10 ? 2 : 1))).grouping(.never).locale(Locale(identifier: "en_US_POSIX"))))\(unit)" }
        }
        return parts.isEmpty ? nil : "\(night == today ? "Last night" : "The night you woke up on \(Self.longDay(night))"): \(parts.joined(separator: ", "))."
    }

    // MARK: - Naps and quick readings

    private struct ShortReading {
        let kind: String
        let start: Date
        let minutes: Double?
        let fields: Fields
    }

    private static func shortReading(_ fields: Fields, kind: SessionType) -> ShortReading? {
        guard let start = date(fields["startDate"]) else { return nil }
        return ShortReading(kind: kind == .nap ? "nap" : "quick reading", start: start, minutes: date(fields["endDate"]).map { $0.timeIntervalSince(start) / 60 }, fields: fields)
    }

    private func stored(_ kinds: [SessionType], _ span: RecordDays) async -> [ShortReading]? {
        var found: [ShortReading] = []
        for kind in kinds {
            guard let records = await rows("stored.in_period(\(span.period),\(kind.rawValue))") else { return nil }
            found += records.compactMap { Self.shortReading($0, kind: kind) }
        }
        return found.sorted { $0.start < $1.start }
    }

    /// When a reading was taken, for "your nap on Friday, January 23 at 2:10 PM".
    private static func when(_ start: Date) -> String { "\(longDay(FactLocalDay.formatter().string(from: start))) at \(clock(afterNoon(start)))" }

    /// A nap is as long as its recording.
    func napAnswer(_ question: RecordQuestion, days: RecordDays?) async -> String? {
        let span = days ?? lastDays(question.work == .one ? 90 : 30)
        guard let naps = await stored([.nap], span) else { return nil }
        let when = span.isOneDay ? "on \(Self.longDay(span.first))" : spanPhrase(span)
        guard let last = naps.last else { return await napsInSleep(question, span) ?? "No nap is recorded \(when)." }
        let lengths = naps.compactMap(\.minutes)
        let counted = "You have \(naps.count) \(naps.count == 1 ? "nap" : "naps") recorded \(when)"
        guard lengths.count == naps.count, question.work != .count else { return counted + "." }
        let text = RecordQuestion.Measure.minutesText
        switch question.work {
        case .one where naps.count == 1 || days == nil: return "Your nap on \(Self.when(last.start)) was \(text(lengths[lengths.count - 1])) long."
        case .average, .trend, .usual: return "\(counted), averaging \(text(lengths.reduce(0, +) / Double(lengths.count)))."
        case .total: return "\(counted), \(text(lengths.reduce(0, +))) in all."
        case .highest, .lowest:
            let byLength = zip(naps, lengths).sorted { $0.1 < $1.1 }
            return (question.work == .highest ? byLength.last : byLength.first).map { "\(counted). The \(question.work == .highest ? "longest" : "shortest") was \(text($0.1)), on \(Self.when($0.0.start))." }
        default: return "\(counted):\n" + zip(naps, lengths).map { "\(Self.when($0.start)): \(text($1))" }.joined(separator: "\n")
        }
    }

    /// Naps Apple Health counted toward a day's sleep, with no recording of their own.
    private func napsInSleep(_ question: RecordQuestion, _ span: RecordDays) async -> String? {
        let found = await nights(.sleep, span)?.compactMap { night -> (day: String, minutes: Double)? in
            guard let minutes = Self.number(night["nap_minutes"]), minutes > 0, let day = night["day"].flatMap(Self.string) else { return nil }
            return (day, minutes)
        }
        guard let found, let most = found.max(by: { $0.minutes < $1.minutes }), let least = found.min(by: { $0.minutes < $1.minutes }) else { return nil }
        func text(_ nap: (day: String, minutes: Double)) -> String { "\(Self.longDay(nap.day)): \(RecordQuestion.Measure.minutesText(nap.minutes))" }
        if question.work == .lowest { return "The least nap time in your sleep records was on \(text(least))." }
        if question.work == .highest || found.count > 31 { return "Your sleep records include nap time on \(found.count) \(found.count == 1 ? "day" : "days"), the most on \(text(most))." }
        return "Your sleep records include nap time:\n" + found.map(text).joined(separator: "\n")
    }

    func shortReadings(_ days: RecordDays?) async -> String? {
        let span = days ?? lastDays(30)
        guard let readings = await stored([.nap, .quick], span) else { return nil }
        let lines = readings.compactMap { reading -> String? in
            guard case let .record(analysis)? = reading.fields["analysisResult"], case let .record(time)? = analysis["timeDomain"] else { return nil }
            let parts = [Self.number(time["rmssd"]).map { "HRV (RMSSD) \(RecordQuestion.Measure.rmssd.text($0, units: units))" }, Self.number(time["meanHR"]).map { "heart rate \(Int($0.rounded())) bpm" }].compactMap { $0 }
            return parts.isEmpty ? nil : "\(reading.kind) on \(Self.when(reading.start)): \(parts.joined(separator: ", "))."
        }
        guard let last = lines.last else { return "No nap or quick reading is recorded \(span.isOneDay ? "on \(Self.longDay(span.first))" : spanPhrase(span))." }
        return days == nil ? "Your last \(last)" : lines.suffix(12).map { "Your \($0)" }.joined(separator: "\n")
    }

    // MARK: - Counting against a limit

    /// "How many nights over eight hours."
    func counted(_ question: RecordQuestion, days: RecordDays?) async -> String? {
        let span = days ?? lastDays(30)
        guard let amounts = await series(question, span)?.map(\.analyzeAmount) else { return nil }
        guard let limit = RecordWords.limit(in: question.words, for: question.measure) else {
            return "Your \(subject(question)) is recorded for \(count(Double(amounts.count), question)) \(spanPhrase(span))."
        }
        // A limit is spoken in round numbers, so a value that rounds to it meets it.
        let slack = question.measure == .distance ? limit.amount / 100 : limit.amount >= 20 ? 0.5 : 0
        let matching = amounts.filter { limit.isBelow ? $0 < limit.amount : $0 >= limit.amount - slack }.count
        return "Your \(subject(question)) was \(limit.isBelow ? "under" : "at least") \(text(limit.amount, question)) on \(matching) of \(count(Double(amounts.count), question)) \(spanPhrase(span))."
    }
}

extension RecordDays {
    @MainActor func isLonger(than days: Int) -> Bool { RecordTimes.shifted(first, by: days) <= last }
}

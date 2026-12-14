import Foundation

/// What an English question asks of the user's records, as the sorter reads it.
struct RecordQuestion: Equatable, Sendable {
    /// The raw values are the sorter's labels.
    enum Measure: String, CaseIterable, Sendable {
        case rmssd, sdnn, recovery, restingHR = "resting_hr", lowestHR = "lowest_hr", respiratory, spo2, wristTemp = "wrist_temp"
        case sleepTime = "sleep_time", inBed = "in_bed", deep, rem, awake, efficiency, bedtime, wakeTime = "wake_time", nap, sleepSummary = "sleep_summary"
        case pace, distance, duration, workoutHR = "workout_hr", maxHR = "max_hr", elevation, power, calories, weather, workoutSummary = "workout_summary"
        case load, vo2max, tags
        case light, latency, wakeups, nightHR = "night_hr", lowestTime = "lowest_time", heartRateAt = "hr_at", signal, feeling, shortReading = "short_reading", hrvDetail = "hrv_detail"
        case heartRateRecovery = "hrr", zones, splits, effort
        case streak, race, fresh, activity, profile, device, heartRateNow = "hr_now"
        /// Answered from the app's own analysis (`RecordInsights`).
        case why, advice, overview, usual
        /// The user's own, but nothing the app records: blood pressure, food.
        case untracked
    }

    enum Work: String, CaseIterable, Sendable {
        case one, list, average, lowest, highest, total, count, trend, compare, tagged, usual
    }

    enum Activity: String, CaseIterable, Sendable {
        case any, run, ride, walk, hike, swim, strength, row

        /// The sport as the workout lookups take it; nil for any.
        var lookupName: String? {
            switch self {
            case .any: nil
            case .ride: "bike"
            case .strength: "crossfit"
            default: rawValue
            }
        }

        var noun: String {
            switch self {
            case .any: "workout"
            case .strength: "CrossFit workout"
            default: rawValue
            }
        }
    }

    enum Logged: String, CaseIterable, Sendable {
        case none, alcohol, lateMeal = "late_meal", travel, sick, stress, caffeine

        /// The app's own tag.
        var tagName: String? {
            switch self {
            case .none: nil
            case .alcohol: ReadingTag.alcohol.name
            case .lateMeal: ReadingTag.lateMeal.name
            case .travel: ReadingTag.travel.name
            case .sick: ReadingTag.illness.name
            case .stress: ReadingTag.stressed.name
            case .caffeine: ReadingTag.caffeine.name
            }
        }
    }

    var measure: Measure
    var work: Work
    var activity: Activity = .any
    var logged: Logged = .none
    /// What was said, for a clock time or a limit only some answers need.
    var words = ""
}

/// What the sorter makes of a message.
enum RecordSorting: Equatable, Sendable {
    case asks(RecordQuestion)
    /// About the user's records, but one of these two.
    case either(RecordQuestion.Measure, RecordQuestion.Measure)
    /// About the user's records, with no likely reading.
    case unclear
    /// Anything else, which is the model's to answer.
    case notRecords

    /// How sure the sorter has to be of each part it reads.
    static let certainty: Float = 0.5
    private static let denialCertainty: Float = 0.8

    init(_ probabilities: [Float]) {
        self = .notRecords
        guard let parts = Self.parts(of: probabilities), parts[1].suffix(2).reduce(0, +) < Self.certainty else { return }
        let measures = zip(RecordQuestion.Measure.allCases, parts[1]).sorted { $0.1 > $1.1 }
        guard let best = measures.first else { return }
        let question = Self.question(best.0, work: parts[2], activity: parts[3], logged: parts[4])
        // Wrongly saying the app doesn't record something is worse than asking the model.
        let needed = best.0 == .untracked ? Self.denialCertainty : Self.certainty
        if let question, Self.share(of: best, among: measures, work: question.work) >= needed {
            self = .asks(question)
            return
        }
        // "How does last night compare with Feb 20" names no one thing: the whole night is compared.
        let compares = zip(RecordQuestion.Work.allCases, parts[2]).contains { $0.0 == .compare && $0.1 >= Self.certainty }
        if compares {
            self = .asks(RecordQuestion(measure: .overview, work: .compare))
        } else if best.0 != .untracked {
            // Two weak guesses seldom hold the right one.
            self = best.1 + measures[1].1 >= Self.certainty ? .either(best.0, measures[1].0) : .unclear
        }
    }

    /// The sorter's outputs: the subjects, then the measures with "an open
    /// question" and "anything else" after them, the work, the sport and the tag.
    private static func parts(of probabilities: [Float]) -> [[Float]]? {
        typealias Question = RecordQuestion
        let counts = [QuestionSubject.allCases.count, Question.Measure.allCases.count + 2, Question.Work.allCases.count, Question.Activity.allCases.count, Question.Logged.allCases.count]
        guard probabilities.count == counts.reduce(0, +) else { return nil }
        var rest = probabilities[...]
        return counts.map { count in
            defer { rest = rest.dropFirst(count) }
            return Array(rest.prefix(count))
        }
    }

    /// "Sleep" over several nights is answered as "how did I sleep" is, so a
    /// vote for either counts for both.
    private static func share(of best: (RecordQuestion.Measure, Float), among measures: [(RecordQuestion.Measure, Float)], work: RecordQuestion.Work) -> Float {
        let sleeps: Set<RecordQuestion.Measure> = [.sleepTime, .sleepSummary]
        guard sleeps.contains(best.0), work != .one else { return best.1 }
        return measures.filter { sleeps.contains($0.0) }.map(\.1).reduce(0, +)
    }

    /// Only the measure decides whether to ask back. A sum the sorter is
    /// unsure of is read as "one", which over several days is their average,
    /// and a sport it is unsure of as any; the answer says which it gives.
    private static func question(_ measure: RecordQuestion.Measure, work: [Float], activity: [Float], logged: [Float]) -> RecordQuestion? {
        let works = zip(RecordQuestion.Work.allCases, work), sports = zip(RecordQuestion.Activity.allCases, activity)
        guard let bestWork = works.max(by: { $0.1 < $1.1 }), let sport = sports.max(by: { $0.1 < $1.1 }), let tag = zip(RecordQuestion.Logged.allCases, logged).max(by: { $0.1 < $1.1 }) else { return nil }
        if measure.isInsight { return RecordQuestion(measure: measure, work: .one, activity: measure == .race && sport.1 >= certainty ? sport.0 : .any) }
        return RecordQuestion(measure: measure, work: bestWork.1 < certainty ? .one : bestWork.0, activity: sport.1 < certainty ? .any : sport.0, logged: tag.1 < certainty ? .none : tag.0)
    }
}

extension RecordQuestion.Measure {
    /// The `analyze_data` metric that holds it; nil for what is read another way.
    var metric: String? { Self.metrics[self] }

    private static let metrics: [Self: String] = [
        .rmssd: "rmssd_ms", .sdnn: "sdnn_ms", .recovery: "score", .restingHR: "resting_heart_rate_bpm", .lowestHR: "overnight_nadir_hr_bpm",
        .respiratory: "respiratory_rate_bpm", .spo2: "oxygen_saturation_percent", .wristTemp: "wrist_temperature_deviation_c",
        .sleepTime: "total_sleep_minutes", .inBed: "in_bed_minutes", .deep: "deep_minutes", .rem: "rem_minutes", .awake: "awake_minutes",
        .efficiency: "efficiency_percent", .pace: "avg_pace_sec_per_km", .distance: "distance_m", .duration: "duration_sec",
        .workoutHR: "mean_hr_bpm", .maxHR: "max_hr_bpm", .elevation: "elevation_gain_m", .power: "average_power_w",
        .calories: "estimated_total_calories",
        .light: "core_minutes", .latency: "latency_minutes", .wakeups: "awakening_count", .nightHR: "overnight_mean_hr_bpm", .signal: "artifact_percent", .feeling: "morning_feeling",
        .heartRateRecovery: "hrr_1min_drop_bpm", .effort: "load"
    ]

    var isWorkout: Bool {
        switch self {
        case .pace, .distance, .duration, .workoutHR, .maxHR, .elevation, .power, .calories, .weather, .workoutSummary, .heartRateRecovery, .zones, .splits, .effort: true
        default: false
        }
    }

    /// Whether, asked during a workout, it can mean the workout under way:
    /// its measures, the heart rate now, the strap's signal, the lowest
    /// heart rate, and "how am I doing" or "should I push". Nights, recovery
    /// and the like can't.
    var mayMeanThisWorkout: Bool {
        isWorkout || [.heartRateNow, .signal, .lowestHR, .advice, .overview, .activity, .usual].contains(self)
    }

    /// The app's judgement rather than a number, so there is nothing to average or count.
    var isInsight: Bool {
        switch self {
        case .why, .advice, .overview, .usual, .untracked, .heartRateAt, .hrvDetail, .shortReading, .streak, .race, .fresh, .activity, .profile, .device, .heartRateNow: true
        default: false
        }
    }

    /// The measure in a sentence that starts "Your".
    var phrase: String { Self.phrases[self] ?? rawValue }

    private static let phrases: [Self: String] = [
        .rmssd: "HRV (RMSSD)", .sdnn: "SDNN", .recovery: "recovery score", .restingHR: "resting heart rate", .lowestHR: "lowest overnight heart rate",
        .respiratory: "breathing rate", .spo2: "overnight blood oxygen", .wristTemp: "wrist temperature against your baseline", .sleepTime: "sleep",
        .sleepSummary: "sleep", .inBed: "time in bed", .deep: "deep sleep", .rem: "REM sleep", .awake: "time awake in the night",
        .efficiency: "sleep efficiency", .bedtime: "bedtime", .wakeTime: "wake time", .nap: "nap", .pace: "pace", .distance: "distance",
        .duration: "workout time", .workoutHR: "average workout heart rate", .maxHR: "highest workout heart rate", .elevation: "climbing",
        .power: "power", .calories: "estimated workout calories", .weather: "workout weather", .workoutSummary: "workout",
        .load: "training load", .vo2max: "VO2 max", .tags: "tags",
        .light: "light sleep", .latency: "time to fall asleep", .wakeups: "number of wake-ups", .nightHR: "average overnight heart rate", .lowestTime: "time of lowest heart rate", .heartRateAt: "heart rate through the night",
        .signal: "share of heartbeats too noisy to use", .feeling: "morning feeling", .shortReading: "naps and quick readings", .hrvDetail: "detailed HRV numbers",
        .heartRateRecovery: "one-minute heart rate recovery", .zones: "heart rate zones", .splits: "splits", .effort: "workout training load",
        .streak: "workout streak", .race: "race predictions", .fresh: "recovery time", .activity: "steps", .profile: "profile", .device: "strap", .heartRateNow: "heart rate now",
        .why: "reasons for your score", .advice: "training advice", .overview: "summary", .usual: "usual ranges"
    ]

    /// The word for the smallest or largest value. A pace is seconds per
    /// kilometre, so the smallest is the fastest.
    func extremeWord(isLeast: Bool) -> String {
        switch self {
        case .pace: isLeast ? "fastest" : "slowest"
        case .sleepTime, .inBed, .deep, .rem, .light, .latency, .awake, .distance, .duration: isLeast ? "shortest" : "longest"
        default: isLeast ? "lowest" : "highest"
        }
    }

    /// `amount` of the metric in the user's units.
    func text(_ amount: Double, units: UnitDisplay.Units) -> String {
        guard let metric else { return amount.formatted(.number.precision(.fractionLength(0 ... 1)).locale(Self.english)) }
        if let display = UnitDisplay.unitDisplayText(metric, amount, units: units) { return display.hasPrefix("-0.0") ? String(display.dropFirst()) : display }
        if metric.hasSuffix("_minutes") { return Self.minutesText(amount) }
        if metric.hasSuffix("_sec") { return Self.minutesText(amount / 60) }
        let number = amount.formatted(.number.precision(.fractionLength(0 ... 1)).grouping(.never).locale(Self.english))
        switch self {
        case .recovery: return "\(Int(amount.rounded()))"
        case .rmssd, .sdnn: return "\(number) ms"
        case .restingHR, .lowestHR, .nightHR, .workoutHR, .maxHR, .heartRateRecovery: return "\(number) bpm"
        case .respiratory: return "\(number) breaths per minute"
        case .spo2, .efficiency, .signal: return "\(number)%"
        case .feeling: return "\(number) out of 5"
        case .effort: return "\(Int(amount.rounded()))"
        case .power: return "\(number) W"
        case .calories: return "\(number) kcal"
        default: return number
        }
    }

    static func minutesText(_ minutes: Double) -> String {
        let whole = Int(minutes.rounded())
        return whole < 60 ? "\(whole) min" : "\(whole / 60) h \(whole % 60) min"
    }

    private static let english = Locale(identifier: "en_US_POSIX")
}

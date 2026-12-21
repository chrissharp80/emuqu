import Foundation

/// A workout's identity and coverage, for choosing among duplicates.
struct VO2WorkoutSummary: Codable, Equatable, Sendable {
    var id: String
    var start: Date
    var end: Date
    var profile: VO2RecordingProfile
    var validHeartRateBlocks: Int
}

/// Section 4.1: two workouts match when they overlap by more than half of the
/// shorter one. Workouts linked by matches, directly or through another, form
/// one group, and one is kept: native first, then the most valid heart-rate
/// blocks, then the earliest start, then the lowest identifier.
enum VO2Duplicates {
    static func kept(_ workouts: [VO2WorkoutSummary]) -> Set<String> {
        let sorted = workouts.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        var groups: [[VO2WorkoutSummary]] = []
        for workout in sorted {
            let linked = groups.indices.filter { isLinked(groups[$0], workout) }
            let merged = linked.flatMap { groups[$0] } + [workout]
            groups = groups.indices.filter { !linked.contains($0) }.map { groups[$0] } + [merged]
        }
        return Set(groups.compactMap { $0.min(by: isPreferred)?.id })
    }

    static func isLinked(_ group: [VO2WorkoutSummary], _ workout: VO2WorkoutSummary) -> Bool {
        group.contains { matches($0, workout) }
    }

    static func matches(_ lhs: VO2WorkoutSummary, _ rhs: VO2WorkoutSummary) -> Bool {
        let overlap = min(lhs.end, rhs.end).timeIntervalSince(max(lhs.start, rhs.start))
        let shorter = min(lhs.end.timeIntervalSince(lhs.start), rhs.end.timeIntervalSince(rhs.start))
        return overlap > shorter / 2
    }

    /// True when `lhs` is kept over `rhs`.
    static func isPreferred(_ lhs: VO2WorkoutSummary, _ rhs: VO2WorkoutSummary) -> Bool {
        if lhs.profile != rhs.profile { return lhs.profile == .native }
        if lhs.validHeartRateBlocks != rhs.validHeartRateBlocks { return lhs.validHeartRateBlocks > rhs.validHeartRateBlocks }
        if lhs.start != rhs.start { return lhs.start < rhs.start }
        return lhs.id < rhs.id
    }
}

/// A dated value (a weight, a resting heart rate).
struct VO2DatedValue: Codable, Equatable, Sendable {
    var date: Date
    var value: Double
}

/// Section 7.4: one weight in use. Stable weight is the median of the last
/// 14 days of readings, or the latest earlier reading when there are none.
/// The weight in use changes only when the two differ by more than 1 percent,
/// checked once a day.
enum VO2WeightSchedule {
    static let windowDays = 14.0
    static let threshold = 0.01

    static func stableWeight(_ readings: [VO2DatedValue], on day: Date) -> Double? {
        let inEffect = readingsInEffect(readings, on: day, dated: \.date)
        return inEffect.isEmpty ? nil : VO2Statistics.median(inEffect.map(\.value))
    }

    /// The readings the stable weight on `day` is taken from: those of the
    /// 14 days up to it, else the latest earlier one; none when no reading
    /// is that old.
    static func readingsInEffect<Reading>(_ readings: [Reading], on day: Date, dated date: (Reading) -> Date) -> [Reading] {
        let start = day.addingTimeInterval(-windowDays * VO2State.secondsPerDay)
        let recent = readings.filter { date($0) > start && date($0) <= day }
        if !recent.isEmpty { return recent }
        return readings.filter { date($0) <= day }.max { date($0) < date($1) }.map { [$0] } ?? []
    }

    /// The days on which the weight in use changes, with the new weight.
    static func changes(_ readings: [VO2DatedValue], from first: Date, through last: Date, calendar: Calendar, startingWeight: Double) -> [VO2DatedValue] {
        var inUse = startingWeight
        var result: [VO2DatedValue] = []
        var day = calendar.startOfDay(for: first)
        while day <= last {
            if let stable = stableWeight(readings, on: day), abs(stable - inUse) / inUse > threshold {
                result.append(VO2DatedValue(date: day, value: stable))
                inUse = stable
            }
            day = calendar.date(byAdding: .day, value: 1, to: day) ?? last.addingTimeInterval(1)
        }
        return result
    }
}

/// Section 4.5: the resting heart rate for a workout's date, from one source
/// throughout. A quiet source's last value is used for up to 90 days.
enum VO2RestingResolver {
    static let medianDays = 28.0
    static let quietLimitDays = 90.0
    static let overnightAllowance = 5.0

    static func value(_ readings: [VO2DatedValue], source: VO2RestingSource, on day: Date) -> Double? {
        let earlier = readings.filter { $0.date <= day }
        guard let latest = earlier.max(by: { $0.date < $1.date }),
              day.timeIntervalSince(latest.date) <= quietLimitDays * VO2State.secondsPerDay else { return nil }
        let start = day.addingTimeInterval(-medianDays * VO2State.secondsPerDay)
        let window = earlier.filter { $0.date > start }.map(\.value)
        let base = window.isEmpty ? latest.value : VO2Statistics.median(window)
        return source == .overnightLow ? base + overnightAllowance : base
    }
}

/// Medication that limits heart rate, with its dates (section 2).
struct VO2MedicationPeriod: Codable, Equatable, Sendable {
    var start: Date
    var stop: Date?

    static let washoutDays = 14.0

    /// Workouts from the start date until two weeks after the stop are not used.
    func excludes(_ day: Date) -> Bool {
        guard day >= start else { return false }
        guard let stop else { return true }
        return day <= stop.addingTimeInterval(Self.washoutDays * VO2State.secondsPerDay)
    }

    func isCurrent(on day: Date) -> Bool { day >= start && (stop.map { day <= $0 } ?? true) }
}

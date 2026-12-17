import Foundation

/// Where a workout comes from, so it can be loaded when its batch runs.
enum VO2WorkoutSource: Codable, Equatable, Hashable, Sendable {
    case archive(UUID)
    case health(UUID)
}

/// Where an app workout's heights came from (section 18.3), for the height
/// map: a barometer trace adds to it; a stored GPS track may take from it.
enum VO2HeightSource: Codable, Equatable, Sendable {
    case barometer
    case watchRoute
    /// `mapKey` is the map's key when the track was read, so it is read
    /// again when the map grows; `digest` the heights it took, if any.
    case storedTrack(mapKey: String, digest: String?)

    var digest: String? {
        if case let .storedTrack(_, digest) = self { return digest }
        return nil
    }
}

/// One candidate workout: its summary for the duplicate rule and event
/// order, its source, and a fingerprint that changes when it is edited.
struct VO2CatalogEntry: Codable, Equatable, Sendable {
    var summary: VO2WorkoutSummary
    var source: VO2WorkoutSource
    var fingerprint: String
    /// Why a workout read once is not used (indoors, no altitude), so it is
    /// not read again until it changes and the card can say why. Nil when
    /// usable. A read that failed is never cached this way; it is retried.
    var notUsedReason: VO2NotUsedReason?
    /// The Apple Watch workout whose route an older app workout uses
    /// (section 18.3); nil for every other workout.
    var watchRoute: UUID?
    /// The sport as recorded, for the detail view's list; nil in an entry
    /// stored before it was kept, until the workout is read again.
    var sport: Sport?
    /// The day (`dayNumber`) a workout not read in full was last read: one
    /// found unusable, or one whose Apple Watch route had not loaded. It is
    /// read again on a later day. Nil for a workout read in full. It is not
    /// part of `changeKey`: a re-check that finds the workout as it was
    /// changes nothing, so it starts no replay (section 11).
    var checkedDay: Int?
    /// Nil for an Apple Health workout, an app workout that is not on foot,
    /// and an entry stored before format 7 (which is read again).
    var heightSource: VO2HeightSource?

    var isUsable: Bool { notUsedReason == nil }

    /// What a change to this entry is compared by: a route that arrives,
    /// changes or goes changes it too (section 11).
    var changeKey: String {
        fingerprint + "|" + (notUsedReason?.rawValue ?? "") + "|" + (watchRoute?.uuidString ?? "") + "|" + (heightSource?.digest ?? "")
    }

    /// Whether a stored GPS track was read against an older height map.
    func needsHeightsRead(mapKey: String) -> Bool {
        guard case let .storedTrack(readKey, _) = heightSource else { return false }
        return readKey != mapKey
    }

    var isAppWorkout: Bool {
        if case .archive = source { return true }
        return false
    }

    func with(_ heightSource: VO2HeightSource?) -> VO2CatalogEntry {
        var copy = self
        copy.heightSource = heightSource
        return copy
    }

    /// Kept, but read again on the next refresh: `checkedDay` 0 is never
    /// today. A read that finds the same workout starts no replay.
    func dueForReading() -> VO2CatalogEntry {
        var copy = self
        copy.checkedDay = 0
        return copy
    }

    /// An app workout left out for its stored track or its altitude.
    var isAppTrackLeftOut: Bool {
        guard case .archive = source else { return false }
        return notUsedReason == .noTimedTrack || notUsedReason == .noAltitude
    }

    /// Whether the entry still stands on `day`: read in full, or last read
    /// that day.
    func isCurrent(on day: Int) -> Bool {
        checkedDay.map { $0 == day } ?? true
    }

    /// Whole days since 1970 in UTC, the unit `checkedDay` is kept in.
    static func dayNumber(_ date: Date) -> Int {
        Int(date.timeIntervalSince1970 / VO2State.secondsPerDay)
    }

    /// An entry stored before format 4, whose fingerprint carried the day it
    /// was last read when it was not read in full, split into the
    /// fingerprint and `checkedDay`. An Apple Health workout's fingerprint
    /// is its end time, with one `|day` added; an archived workout's is its
    /// file hash and Apple Watch workout, with a second `|day` added.
    func splittingCheckedDay() -> VO2CatalogEntry {
        let parts = fingerprint.split(separator: "|", omittingEmptySubsequences: false)
        let plainParts: Int
        switch source {
        case .health: plainParts = 1
        case .archive: plainParts = 2
        }
        guard parts.count == plainParts + 1, let day = parts.last.flatMap({ Int($0) }) else { return self }
        var copy = self
        copy.fingerprint = parts.dropLast().joined(separator: "|")
        copy.checkedDay = day
        return copy
    }
}

/// What the estimate is built from, gathered on each refresh.
struct VO2Gathered: Sendable {
    var person: VO2Person
    var anchors: [VO2Anchor]
    var catalog: [VO2CatalogEntry]
    var waitingWorkoutIDs: Set<String>
    /// Night readings for the overnight HRV flag (section 7.3): date, lnRMSSD.
    var nightlyLnRMSSD: [VO2DatedValue]
    var nightLows: [String: VO2NightLow]
    /// A value the estimate cannot start without, found before any workout
    /// is read, so a person who must fix it is not made to wait for history.
    var startProblem: VO2InputField?
    /// The height map app workouts saved before the barometer trace take
    /// their heights from (section 18.3); nil when none was built.
    var streetHeights: VO2StreetHeights?

    var history: VO2History {
        VO2History(person: person, workouts: catalog.filter(\.isUsable).map(\.summary), anchors: anchors, waitingWorkoutIDs: waitingWorkoutIDs)
    }
}

/// Section 11: the earliest date a stored run's inputs and today's differ,
/// which is where replay has to start.
enum VO2InputChange {
    /// Nil when nothing processed changed; `.distantPast` when the start
    /// itself changed and the run is rebuilt from the beginning.
    static func earliest(stored: VO2StoredEstimate, gathered: VO2Gathered) -> Date? {
        if startInputsDiffer(stored, gathered) { return .distantPast }
        let candidates = [
            earliestDifference(stored.person.weights, gathered.person.weights),
            earliestDifference(stored.person.appleResting, gathered.person.appleResting),
            earliestDifference(stored.person.overnightLows, gathered.person.overnightLows),
            earliestWorkoutChange(stored.catalog, gathered.catalog)
        ]
        return candidates.compactMap { $0 }.filter { $0 <= stored.processedThrough }.min()
    }

    /// Everything but the dated series: birthday, sex, setup answers,
    /// maximum heart rate, medication, tests and waiting workouts; and the
    /// first resting heart rate of each source, which every earlier workout
    /// and a start with none by its date use (section 11).
    static func startInputsDiffer(_ stored: VO2StoredEstimate, _ gathered: VO2Gathered) -> Bool {
        withoutSeries(stored.person) != withoutSeries(gathered.person)
            || stored.anchors != gathered.anchors
            || Set(stored.waitingWorkoutIDs) != gathered.waitingWorkoutIDs
            || firstReading(stored.person.appleResting) != firstReading(gathered.person.appleResting)
            || firstReading(stored.person.overnightLows) != firstReading(gathered.person.overnightLows)
    }

    static func firstReading(_ readings: [VO2DatedValue]) -> ReadingKey? {
        readings.min { $0.date < $1.date }.map { ReadingKey(date: $0.date, value: $0.value) }
    }

    static func withoutSeries(_ person: VO2Person) -> VO2Person {
        var copy = person
        copy.weights = []
        copy.appleResting = []
        copy.overnightLows = []
        return copy
    }

    /// The earliest date of a reading added, removed or changed.
    static func earliestDifference(_ old: [VO2DatedValue], _ new: [VO2DatedValue]) -> Date? {
        let before = Set(old.map { ReadingKey(date: $0.date, value: $0.value) })
        let after = Set(new.map { ReadingKey(date: $0.date, value: $0.value) })
        return before.symmetricDifference(after).map(\.date).min()
    }

    /// The earliest start of a workout added, removed, edited, or newly found
    /// usable or not.
    static func earliestWorkoutChange(_ old: [VO2CatalogEntry], _ new: [VO2CatalogEntry]) -> Date? {
        let before = Set(old.map(\.changeKey))
        let after = Set(new.map(\.changeKey))
        let added = new.filter { !before.contains($0.changeKey) }
        let removed = old.filter { !after.contains($0.changeKey) }
        return (added + removed).map(\.summary.start).min()
    }

    struct ReadingKey: Hashable {
        var date: Date
        var value: Double
    }
}

/// Section 7.3: n is 4.5 when the overnight lnRMSSD before a workout is more
/// than one SD below its 28-day mean.
enum VO2OvernightHRV {
    static let windowDays = 28.0
    static let minimumNights = 7

    static func isLow(on day: Date, nights: [VO2DatedValue]) -> Bool {
        let earlier = nights.filter { $0.date <= day }.sorted { $0.date < $1.date }
        guard let latest = earlier.last, day.timeIntervalSince(latest.date) < VO2State.secondsPerDay else { return false }
        let start = latest.date.addingTimeInterval(-windowDays * VO2State.secondsPerDay)
        let window = earlier.dropLast().filter { $0.date >= start }.map(\.value)
        guard window.count >= minimumNights, let mean = VO2Statistics.mean(window) else { return false }
        return latest.value < mean - VO2Statistics.standardDeviation(window)
    }
}

/// Section 2: the values the estimate needs before it can start, checked
/// from settings and Apple Health alone. A treadmill lab test can start it
/// with no resting heart rate yet (section 11).
enum VO2StartCheck {
    static func missing(_ person: VO2Person, anchors: [VO2Anchor], on day: Date, calendar: Calendar) -> VO2InputField? {
        guard let age = person.age(on: day, calendar: calendar), VO2InputLimits.age.contains(age) else { return .age }
        guard let weight = person.weights.last?.value, VO2InputLimits.weight.contains(weight) else { return .weight }
        let resting = person.appleResting.last?.value ?? person.overnightLows.last.map { $0.value + VO2RestingResolver.overnightAllowance }
        guard let maximum = VO2MaxHeartRatePolicy.value(person.maxHeartRate, birthday: person.birthday, on: day, calendar: calendar),
              VO2InputLimits.maxHeartRate.contains(maximum) else { return .maxHeartRate }
        guard let resting else { return hasTreadmillLab(anchors) ? nil : .restingHeartRate }
        guard VO2InputLimits.restingHeartRate.contains(resting) else { return .restingHeartRate }
        return maximum >= resting + VO2InputLimits.minimumReserve ? nil : .maxHeartRate
    }

    static func hasTreadmillLab(_ anchors: [VO2Anchor]) -> Bool {
        anchors.contains { anchor in
            if case .labTreadmill = anchor.kind { return true }
            return false
        }
    }
}

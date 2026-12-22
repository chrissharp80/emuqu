import Foundation

/// A maximum heart rate question waiting for an answer (section 9.4).
struct VO2PendingMaxHeartRateQuestion: Codable, Equatable, Sendable {
    /// The reading offered, whole beats.
    var reading: Int
    /// When the reading was recorded.
    var recordedAt: Date
    /// Workouts that wait until the question is answered.
    var waitingWorkoutIDs: [String]
}

/// What the person typed or answered for the VO2max estimate. Kept with the
/// app's settings, never only in the estimate's own file (section 18.4).
struct VO2MaxEstimateSettings: Codable, Equatable, Sendable {
    var setup = VO2SetupAnswers()
    /// The day the feature was first used.
    var featureStartDate: Date?
    /// The medication question is required before a number is shown.
    var medicationAnswered = false
    var medications: [VO2MedicationPeriod] = []
    var anchors: [VO2Anchor] = []
    /// Where the maximum heart rate setting came from, and when it was set.
    var maxHeartRateSource: VO2MaxHeartRateSource = .typedOrAccepted
    var maxHeartRateSetOn: Date?
    /// The setting value the date above belongs to, so a hand edit is noticed.
    var maxHeartRateDatedValue: Int?
    var highestRefusedReading: Double?
    var pendingQuestion: VO2PendingMaxHeartRateQuestion?
    /// The 12-month look back on first launch asks at most once.
    var askedFirstLaunchQuestion = false
    /// The body weight Settings held, typed or filled from Apple Health,
    /// dated when it was noticed, so it wins over an older Apple Health
    /// reading from its date on.
    var typedWeights: [VO2SettingsWeight] = []

    private enum CodingKeys: String, CodingKey {
        case setup, featureStartDate, medicationAnswered, medications, anchors, maxHeartRateSource
        case maxHeartRateSetOn, maxHeartRateDatedValue, highestRefusedReading, pendingQuestion, askedFirstLaunchQuestion, typedWeights
    }

    init() {}

    /// Every key falls back to its default, so a field a newer build added
    /// never drops the rest.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        setup = container.value(VO2SetupAnswers.self, .setup, or: VO2SetupAnswers())
        featureStartDate = container.optionalValue(Date.self, .featureStartDate)
        medicationAnswered = container.value(Bool.self, .medicationAnswered, or: false)
        medications = container.value([VO2MedicationPeriod].self, .medications, or: [])
        anchors = container.value([VO2Anchor].self, .anchors, or: [])
        maxHeartRateSource = container.value(VO2MaxHeartRateSource.self, .maxHeartRateSource, or: .typedOrAccepted)
        maxHeartRateSetOn = container.optionalValue(Date.self, .maxHeartRateSetOn)
        maxHeartRateDatedValue = container.optionalValue(Int.self, .maxHeartRateDatedValue)
        highestRefusedReading = container.optionalValue(Double.self, .highestRefusedReading)
        pendingQuestion = container.optionalValue(VO2PendingMaxHeartRateQuestion.self, .pendingQuestion)
        askedFirstLaunchQuestion = container.value(Bool.self, .askedFirstLaunchQuestion, or: false)
        typedWeights = container.value([VO2SettingsWeight].self, .typedWeights, or: [])
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(setup, forKey: .setup)
        try container.encodeIfPresent(featureStartDate, forKey: .featureStartDate)
        try container.encode(medicationAnswered, forKey: .medicationAnswered)
        try container.encode(medications, forKey: .medications)
        try container.encode(anchors, forKey: .anchors)
        try container.encode(maxHeartRateSource, forKey: .maxHeartRateSource)
        try container.encodeIfPresent(maxHeartRateSetOn, forKey: .maxHeartRateSetOn)
        try container.encodeIfPresent(maxHeartRateDatedValue, forKey: .maxHeartRateDatedValue)
        try container.encodeIfPresent(highestRefusedReading, forKey: .highestRefusedReading)
        try container.encodeIfPresent(pendingQuestion, forKey: .pendingQuestion)
        try container.encode(askedFirstLaunchQuestion, forKey: .askedFirstLaunchQuestion)
        try container.encode(typedWeights, forKey: .typedWeights)
    }
}

/// A body weight Settings held, dated as the VO2max estimate dates it
/// (`VO2MaxCoordinator.dateTypedWeight`), and whether Settings filled it from
/// Apple Health: true or false, nil on one dated before that was recorded.
struct VO2SettingsWeight: Codable, Equatable, Sendable {
    var date: Date
    var value: Double
    var filledFromAppleHealth: Bool?

    /// Whether the weight may be Apple Health's: filled from it, or dated
    /// before that was recorded. It then stays off iCloud
    /// (`UserSettings.withoutHealthFilledProfile`), and energy worked out at
    /// it is marked as resting on Apple Health (`WorkoutEnergyWriteBack`).
    var mayBeFromAppleHealth: Bool {
        filledFromAppleHealth != false
    }

    var dated: VO2DatedValue {
        VO2DatedValue(date: date, value: value)
    }
}

extension VO2SetupAnswers {
    static let waistRange = 40.0 ... 200.0

    /// A typed waist read in the app's locale, digits and decimal separator
    /// included; outside 40–200 cm it is treated as not answered.
    static func waist(from text: String) -> Double? {
        let style = FloatingPointFormatStyle<Double>(locale: LanguageManager.appLocale)
        let parsed = attempt("vo2Setup.parseWaist") { try style.parseStrategy.parse(text.trimmingCharacters(in: .whitespaces)) }
        return parsed.flatMap { waistRange.contains($0) ? $0 : nil }
    }

    /// The waist as it was answered, to the tenth, in the app's locale, so
    /// reopening and saving the sheet changes nothing.
    static func waistText(_ waist: Double) -> String {
        waist.formatted(.number.precision(.fractionLength(0 ... 1)).grouping(.never).locale(LanguageManager.appLocale))
    }

    /// The answers with new values, dated when anything changed.
    func updated(waist: Double?, frequency: Int?, intensity: Int?, duration: Double?, now: Date) -> VO2SetupAnswers {
        var answers = VO2SetupAnswers(
            waistCm: waist, exerciseFrequency: frequency, exerciseIntensity: intensity, exerciseDuration: duration, answeredAt: answeredAt
        )
        if answers != self { answers.answeredAt = now }
        return answers
    }
}

extension VO2MedicationPeriod {
    /// A new period from the start of that day, still being taken.
    static func starting(on day: Date, calendar: Calendar = .current) -> VO2MedicationPeriod {
        VO2MedicationPeriod(start: calendar.startOfDay(for: day), stop: nil)
    }

    /// Dates are whole days: a workout earlier on the first day is excluded too.
    func withStart(_ day: Date, calendar: Calendar = .current) -> VO2MedicationPeriod {
        let start = calendar.startOfDay(for: day)
        return VO2MedicationPeriod(start: start, stop: stop.map { max($0, start) })
    }

    func withStop(_ day: Date, calendar: Calendar = .current) -> VO2MedicationPeriod {
        VO2MedicationPeriod(start: start, stop: max(calendar.startOfDay(for: day), start))
    }

    /// Still taking it, or stopped today.
    func ongoing(_ isOngoing: Bool, today: Date, calendar: Calendar = .current) -> VO2MedicationPeriod {
        isOngoing ? VO2MedicationPeriod(start: start, stop: nil) : withStop(today, calendar: calendar)
    }
}

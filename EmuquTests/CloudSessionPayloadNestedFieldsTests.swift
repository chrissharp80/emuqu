@testable import Emuqu
import XCTest

/// Every stored field of every type inside an uploaded session is classified:
/// stripped by `CloudSessionPayload.uploadable` because it can hold an Apple
/// Health or motion reading, or a figure worked out from a profile value
/// Apple Health filled in, or carried as it is. A field added to a nested type
/// (`WorkoutMetadata`, `HRVAnalysisResult`, `TrainingContext`, a score
/// breakdown row...) fails here until someone decides which it is.
/// `CloudSessionPayloadHealthReadingsTests` classifies `HRVSession`'s own fields.
@MainActor
final class CloudSessionPayloadNestedFieldsTests: XCTestCase {
    private let earlier = Date(timeIntervalSince1970: 1_800_000_000)
    private let later = Date(timeIntervalSince1970: 1_800_028_800)

    /// Fields `uploadable` clears, wholly or where an Apple Health or motion
    /// reading, or a figure worked out from a profile value Apple Health
    /// filled in, fills them, by the name of the type that stores them.
    private static let stripped: [String: Set<String>] = [
        "HRVAnalysisResult": ["analysisSegmentLabel"],
        "ANSMetrics": ["daytimeRestingHR"],
        "TrainingContext": ["vo2Max", "recentWorkouts"],
        "ScoreBreakdown": ["penalties", "spo2PenaltyApplied"],
        "NightScoringSettings": ["userAge"],
        "ScoreFactor": ["detail", "facts"],
        "WorkoutMetadata": [
            "hrrSamples", "distanceMeters", "gpsPolyline", "gpsFixTimes", "gpsSegmentStarts", "splits",
            "elevationGainMeters", "elevationLossMeters", "activeKilocalories", "recognizedRouteName", "extrapolationRouteName"
        ],
        "WorkoutSample": ["heartRate", "distanceMeters", "paceSecPerKm", "cadenceStepsPerMin", "mets"],
        "WorkoutSensorTrace": ["barometer"],
        "Split": ["averageHR"],
        "Lap": ["averageHR", "maxHR"],
        "WorkoutAnalysisSnapshot": [
            "firstAT1CrossingHR", "heroNarrative", "narrativeLanguage", "fastestSplitIndex", "fastestSplitPaceSecPerKm",
            "slowestSplitIndex", "slowestSplitPaceSecPerKm", "vamMetersPerHour", "strideLengthMeters", "gradeAdjustedPaceSecPerKm",
            "howYouDidNarrative", "hrZoneSeconds", "dominantHRZone", "dominantHRZonePercent", "calorieRatePerHour",
            "estimatedTotalCalories"
        ]
    ]

    /// Fields that travel as they are: what the app measured, computed or the
    /// user entered. A field holding a nested type travels with that type's
    /// own stripped fields cleared. `refreshedFactorShift` is not encoded.
    /// `WorkoutSnapshot` sits only in `recentWorkouts`, which stays behind.
    private static let travels: [String: Set<String>] = [
        "RRSeries": ["points", "sessionId", "startDate"],
        "RRPoint": ["t_ms", "rr_ms", "wallClockMs", "hr", "followsRemovedBeat"],
        "ArtifactFlags": ["isArtifact", "type", "confidence", "corrected", "holdsUnknownType"],
        "HRVAnalysisResult": [
            "windowStart", "windowEnd", "timeDomain", "frequencyDomain", "nonlinear", "ansMetrics", "artifactPercentage",
            "cleanBeatCount", "analysisDate", "windowStartMs", "windowEndMs", "windowMeanHR", "windowHRStability",
            "windowSelectionReason", "windowSelection", "windowRelativePosition", "isConsolidated", "isOrganizedRecovery", "windowClassification",
            "organizedRecoveryZones", "peakCapacity", "trainingContext", "isReanalysis", "overnightNadirHR",
            "overnightNadirTimeMs", "overnightMinHR", "overnightMaxHR", "overnightMeanHR", "estimatedMetrics"
        ],
        "TimeDomainMetrics": ["meanRR", "sdnn", "rmssd", "pnn50", "sdsd", "meanHR", "sdHR", "minHR", "maxHR", "triangularIndex", "hrRangeIsApproximate"],
        "FrequencyDomainMetrics": ["vlf", "lf", "hf", "lfHfRatio", "totalPower"],
        "NonlinearMetrics": ["sd1", "sd2", "sd1Sd2Ratio", "sampleEntropy", "approxEntropy", "dfaAlpha1", "dfaAlpha2", "dfaAlpha1R2"],
        "ANSMetrics": ["stressIndex", "pnsIndex", "snsIndex", "readinessScore", "respirationRate", "nocturnalHRDip", "nocturnalMedianHR"],
        "TimeRange": ["startMs", "endMs"],
        "WindowSelection": ["method", "valueMs", "alpha1", "hrCVPercent", "positionPercent"],
        "PeakCapacity": ["peakRMSSD", "peakSDNN", "peakTotalPower", "windowDurationMinutes", "windowRelativePosition", "windowMeanHR"],
        "TrainingContext": ["recordedATL", "recordedCTL", "recordedTSB", "recordedYesterdayLoad", "daysSinceHardWorkout", "loadScale"],
        "WorkoutSnapshot": ["date", "type", "durationMinutes", "trimp"],
        "ScoreBreakdown": ["compositeScore", "tier", "factors", "scoringVersion", "refreshedFactorShift", "scoredWith"],
        "NightScoringSettings": ["isComebackModeActive"],
        "ScoreFactor": ["id", "label", "score", "weight", "impact"],
        "ScoreFactorFacts": ["hrv", "sleep", "vitals", "note"],
        "HRV": ["rmssd", "z", "baseScore", "adjustments"],
        "StoredAdjustment": ["kind", "points", "days"],
        "Sleep": ["score", "hours", "creditedHours", "efficiency", "target"],
        "Vitals": [
            "sleepHR", "sleepHRDelta", "sleepHRScore", "respiratoryDeviation", "respiratoryRate", "respiratoryScore",
            "temperatureDeviationCelsius", "temperatureScore", "average"
        ],
        "ReadingTag": ["id", "name", "colorHex", "isSystem"],
        "ImportedMetrics": ["rmssd", "rmssdRaw", "artifactPercent", "source", "sdnn"],
        "DeviceProvenance": ["deviceId", "deviceModel", "firmwareVersion", "recordingMode", "appVersion", "osVersion", "capturedAt", "deviceType"],
        "StoredDeviceType": ["type"],
        "DataSourceSummary": ["selectedSource", "streamingBeats", "deviceBeats", "totalBeats", "beatDifferencePercent", "reconnectCount", "deviceModel"],
        "WorkoutMetadata": [
            "sport", "unrecognizedSportRawValue", "distanceSource", "routeFromAppleHealth", "elevationFromAppleHealth",
            "laps", "liveMarkers", "pauseSpans", "activeSeconds",
            "samples", "healthKitHROffsets", "pedometerOffsets", "decouplingPercent", "efficiencyFactor", "luciaTRIMP", "hrTSS", "metLoad",
            "analysisSnapshot", "partialDataReason", "recoveredAt", "extrapolatedTRIMP", "extrapolationConfidence",
            "extrapolationRouteFromAppleHealth", "recognizedRouteFromAppleHealth", "maxHeartRateFromAppleHealth",
            "bodyWeightFromAppleHealth", "weatherSnapshot", "workoutFeeling", "workoutFeelingNote",
            "averagePowerWatts", "normalizedPowerWatts", "peakPowerWatts", "powerTSS", "intensityFactor", "variabilityIndex",
            "ftpAtTimeOfSession", "strokeCount", "averageSplitSecPer500m", "dragFactor", "sensorTrace", "effortTags"
        ],
        "WorkoutSensorTrace": ["fixes"],
        "Barometer": ["seconds", "meters"],
        "Fix": ["seconds", "latitude", "longitude", "horizontalAccuracy", "speed", "speedAccuracy"],
        "WorkoutEffortTags": ["surface", "packKg", "usedPoles"],
        "Split": ["index", "distanceMeters", "durationSeconds", "averagePaceSecPerKm", "elevationGainMeters", "averageAlpha1"],
        "Lap": ["index", "startOffsetSec", "endOffsetSec", "distanceMeters", "averagePaceSecPerKm"],
        "LiveMarker": ["kind", "offsetSec", "note"],
        "WorkoutPauseSpan": ["atElapsed", "seconds"],
        "WorkoutSample": ["offsetSec", "altitudeMeters", "alpha1", "powerWatts"],
        "HRRSample": ["offsetSec", "hr", "drop", "peakHR", "provenance", "sessionPeakHR", "shownFrom"],
        "WorkoutAnalysisSnapshot": [
            "schemaVersion", "alpha1Mean", "alpha1Max", "alpha1Min", "secondsBelowAT1", "secondsBetweenAT1AT2", "secondsAboveAT2",
            "firstAT1CrossingOffsetSec", "dominantAlpha1BandRaw", "movingTimeSec", "movingTimePercent", "powerHRRatio",
            "relativeEffortLabel"
        ],
        "WorkoutWeatherSnapshot": ["temperatureC", "apparentTemperatureC", "relativeHumidityPercent", "windKMH", "conditions", "observedAt", "backfilled"]
    ]

    /// A field added to any type stored inside an uploaded session field is
    /// uploaded unless `uploadable` strips it, so every one must be listed.
    func testEveryNestedStoredFieldIsClassifiedForUpload() {
        let walk = walkOfTheUploadedFields(of: makeEverything())
        let unclassified = walk.fields.flatMap { owner, fields in
            fields.subtracting(Self.stripped[owner, default: []]).subtracting(Self.travels[owner, default: []]).map { "\(owner).\($0)" }
        }
        XCTAssertEqual(
            unclassified.sorted(), [],
            "Classify each new field: stripped in CloudSessionPayload.uploadable if it can hold an Apple Health reading, else travels."
        )
        XCTAssertEqual(walk.unfilled.subtracting(walk.filled).sorted(), [], "Fill these in makeEverything() so the walk reaches their fields.")
    }

    func testEveryListedNestedFieldExistsAndIsListedOnce() {
        let walk = walkOfTheUploadedFields(of: makeEverything())
        for owner in Set(Self.stripped.keys).union(Self.travels.keys) {
            let stripped = Self.stripped[owner, default: []]
            let travels = Self.travels[owner, default: []]
            XCTAssertEqual(stripped.intersection(travels), [], "\(owner): a field is listed twice")
            XCTAssertEqual(stripped.union(travels).subtracting(walk.fields[owner, default: []]).sorted(), [], "\(owner): a listed field is gone")
        }
    }

    /// Every stripped nested field is empty in the upload of a session that
    /// fills all of them from Apple Health.
    func testEveryStrippedNestedFieldIsEmptyInThePayload() {
        let walk = walkOfTheUploadedFields(of: CloudSessionPayload.uploadable(makeEverything()))
        let held = walk.values.filter { Self.stripped[$0.type]?.contains($0.field) == true && !Self.isEmpty($0.value) }
        XCTAssertEqual(held.map { "\($0.type).\($0.field)" }, [], "uploaded although stripped")
        let reached = Set(walk.values.map(\.type))
        // The splits are measured along the route read from Apple Health, so
        // none is uploaded (`CloudSessionPayloadHealthReadingsTests` checks a
        // split's heart rate).
        XCTAssertTrue(reached.isSuperset(of: ["ScoreFactor", "WorkoutSample", "Lap", "WorkoutAnalysisSnapshot", "ANSMetrics"]))
    }

    /// The night's Comeback status travels, so a device that restores the
    /// night re-scores it with the weights it was scored with; the age does
    /// not, and is read there from the birthday as of the night.
    func testTheComebackStatusTravelsWithoutTheAge() {
        let uploaded = CloudSessionPayload.uploadable(makeEverything())
        XCTAssertEqual(uploaded.scoreBreakdown?.scoredWith, .init(isComebackModeActive: true, userAge: nil))
    }

    // MARK: - Walk

    private func walkOfTheUploadedFields(of session: HRVSession) -> StoredFieldWalk {
        let walk = StoredFieldWalk()
        for child in Mirror(reflecting: session).children {
            guard let label = child.label, !CloudSessionPayloadHealthReadingsTests.droppedForUpload.contains(label) else { continue }
            walk.visit(child.value, at: "HRVSession." + label)
        }
        return walk
    }

    /// Nil, an empty list or text, or false.
    private static func isEmpty(_ value: Any) -> Bool {
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional || mirror.displayStyle == .collection { return mirror.children.isEmpty }
        if let text = value as? String { return text.isEmpty }
        return (value as? Bool) == false
    }

    // MARK: - Fixture

    /// A session from an Apple Watch workout that also holds a scored night:
    /// every nested type filled, every Apple Health reading present.
    private func makeEverything() -> HRVSession {
        var session = HRVSession(
            id: UUID(), startDate: earlier, endDate: later, state: .complete, rrSeries: SnapshotFixtures.rrSeries(beats: 4),
            analysisResult: makeAnalysis(), artifactFlags: [ArtifactFlags(isArtifact: true, type: .ectopic, confidence: 0.9, corrected: true)]
        )
        session.tags = [ReadingTag(name: "Race", colorHex: "#00FF00")]
        session.importedMetrics = HRVSession.ImportedMetrics(rmssd: 45, rmssdRaw: 46, artifactPercent: 1, source: "Test")
        session.deviceProvenance = DeviceProvenance(
            deviceId: CloudSessionPayload.appleWatchDeviceId, deviceModel: "Test", firmwareVersion: "1",
            recordingMode: .streaming, appVersion: "1", osVersion: "1", capturedAt: earlier, deviceType: StoredDeviceType(.h10)
        )
        session.dataSourceSummary = HRVSession.DataSourceSummary(
            selectedSource: "streaming", streamingBeats: 4, deviceBeats: 4, totalBeats: 4, beatDifferencePercent: 0, reconnectCount: 0
        )
        session.trainingSnapshot = makeTraining()
        session.scoreBreakdown = makeBreakdown()
        session.workoutMetadata = makeWorkout()
        return session
    }

    private func makeAnalysis() -> HRVAnalysisResult {
        var result = SnapshotFixtures.analysisResult()
        result.organizedRecoveryZones = [.init(startMs: 1_000, endMs: 301_000)]
        result.windowSelection = WindowSelection(method: .organizedRecovery, valueMs: 48, alpha1: 0.9, hrCVPercent: 4, positionPercent: 50)
        result.peakCapacity = PeakCapacity(
            peakRMSSD: 60, peakSDNN: 70, peakTotalPower: 2_500, windowDurationMinutes: 5, windowRelativePosition: 0.4, windowMeanHR: 55
        )
        result.trainingContext = makeTraining()
        result.analysisSegmentLabel = "Segment 2 (6:30–9:00 AM)"
        return result
    }

    private func makeTraining() -> TrainingContext {
        TrainingContext(
            atl: 40, ctl: 50, tsb: 10, yesterdayTrimp: 80, vo2Max: 52, daysSinceHardWorkout: 2,
            recentWorkouts: [WorkoutSnapshot(date: earlier, type: "Run", durationMinutes: 45, trimp: 80)]
        )
    }

    /// Only the rows and penalty line that quote Apple Health readings, so
    /// each stripped field is empty in the upload. The night's age (from a
    /// birthday Apple Health may hold) stays on the device too.
    private func makeBreakdown() -> RecoveryScoreCalculator.ScoreBreakdown {
        var facts = ScoreFactorFacts(hrv: .init(rmssd: 45, z: 0.5, baseScore: 70, adjustments: [.restingHR(points: 3)]))
        facts.sleep = .init(score: 70, hours: 7, creditedHours: 7, efficiency: 91, target: 8)
        facts.vitals = .init(sleepHR: 52, respiratoryRate: 14, average: 55)
        return RecoveryScoreCalculator.ScoreBreakdown(
            compositeScore: 62, tier: 3,
            factors: [
                .init(label: "Vitals", detail: "SpO₂ 93%", score: 55, weight: 0.15, impact: .negative, facts: facts),
                .init(label: "Sleep", detail: "7.0 h asleep", score: 70, weight: 0.25, impact: .neutral, facts: facts)
            ],
            penalties: ["Low blood oxygen (−10)"], spo2PenaltyApplied: true,
            scoredWith: .init(isComebackModeActive: true, userAge: 40)
        )
    }

    private func makeWorkout() -> WorkoutMetadata {
        var workout = WorkoutMetadata(sport: .run)
        workout.distanceMeters = 4_800
        workout.distanceSource = .appleHealth
        workout.gpsPolyline = Data([1, 2, 3])
        workout.gpsFixTimes = Data([4, 5, 6])
        workout.gpsSegmentStarts = [1]
        workout.routeFromAppleHealth = true
        workout.elevationGainMeters = 42
        workout.elevationLossMeters = 40
        workout.elevationFromAppleHealth = true
        workout.samples = [WorkoutSample(offsetSec: 0, heartRate: 140), WorkoutSample(offsetSec: 1, heartRate: 150)]
        workout.healthKitHROffsets = [0, 1]
        workout.splits = [Split(
            index: 1, distanceMeters: 1_000, durationSeconds: 300, averageHR: 145, averagePaceSecPerKm: 300, elevationGainMeters: 4
        )]
        workout.laps = [Lap(index: 1, startOffsetSec: 0, endOffsetSec: 1, distanceMeters: 10, averageHR: 145, maxHR: 150, averagePaceSecPerKm: 300)]
        workout.liveMarkers = [LiveMarker(kind: .userFlag, offsetSec: 1, note: "flag")]
        workout.pauseSpans = [WorkoutPauseSpan(atElapsed: 1, seconds: 10)]
        workout.hrrSamples = [HRRSample(offsetSec: 60, hr: 130, drop: 28, peakHR: 158, provenance: .watchSamples)]
        workout.analysisSnapshot = WorkoutAnalysisSnapshot(
            firstAT1CrossingOffsetSec: 0, firstAT1CrossingHR: 140, fastestSplitIndex: 1, fastestSplitPaceSecPerKm: 290,
            slowestSplitIndex: 2, slowestSplitPaceSecPerKm: 310, vamMetersPerHour: 300, strideLengthMeters: 1.1,
            gradeAdjustedPaceSecPerKm: 295, howYouDidNarrative: "Climbed 42 m.", heroNarrative: "Crossed at 140 bpm"
        )
        workout.weatherSnapshot = WorkoutWeatherSnapshot(
            temperatureC: 24, apparentTemperatureC: 26, relativeHumidityPercent: 60, windKMH: 12, conditions: "Clear", observedAt: earlier, backfilled: false
        )
        workout.sensorTrace = WorkoutSensorTrace(
            barometer: [.init(seconds: 1, meters: 2)],
            fixes: [.init(seconds: 1, latitude: 47.6, longitude: -122.3, horizontalAccuracy: 5, speed: 1.3, speedAccuracy: 0.2)]
        )
        workout.effortTags = WorkoutEffortTags(surface: .trail, packKg: 5, usedPoles: false)
        workout.recognizedRouteName = "Lake loop"
        workout.extrapolationRouteName = "Lake loop"
        return workout
    }
}

/// The stored fields reachable from a value: for each struct, its fields by
/// its type name, walking into optionals, lists and dictionaries and
/// stopping at numbers, text, dates, ids, data and raw-value enums.
private final class StoredFieldWalk {
    /// Field names seen on each stored type, by type name.
    var fields: [String: Set<String>] = [:]
    /// Every field reached, with the type that stores it and its value.
    var values: [(type: String, field: String, value: Any)] = []
    /// "Type.field" of each optional or list of a stored type found empty,
    /// and of each found filled.
    var unfilled: Set<String> = []
    var filled: Set<String> = []

    func visit(_ value: Any, at place: String) {
        guard !Self.isLeaf(type(of: value)) else { return }
        let mirror = Mirror(reflecting: value)
        switch mirror.displayStyle {
        case .struct, .class, .enum: visitFields(of: value, mirror: mirror)
        default: visitElements(of: mirror, at: place)
        }
    }

    private func visitFields(of value: Any, mirror: Mirror) {
        let owner = String(describing: type(of: value))
        for child in mirror.children {
            guard let label = child.label else { continue }
            fields[owner, default: []].insert(label)
            values.append((owner, label, child.value))
            visit(child.value, at: owner + "." + label)
        }
    }

    private func visitElements(of mirror: Mirror, at place: String) {
        guard !mirror.children.isEmpty else {
            unfilled.insert(place)
            return
        }
        filled.insert(place)
        for child in mirror.children {
            visit(child.value, at: place)
        }
    }

    private static func isLeaf(_ type: Any.Type) -> Bool {
        if let wrapper = type as? WrapsStoredValues.Type { return wrapper.wrappedTypes.allSatisfy(isLeaf) }
        let plain: [Any.Type] = [String.self, Bool.self, Date.self, UUID.self, Data.self]
        return plain.contains { $0 == type } || type is any BinaryInteger.Type || type is any BinaryFloatingPoint.Type
            || type is any RawRepresentable.Type
    }
}

/// A container whose stored values are of the types it names.
private protocol WrapsStoredValues {
    static var wrappedTypes: [Any.Type] { get }
}

extension Optional: WrapsStoredValues {
    fileprivate static var wrappedTypes: [Any.Type] { [Wrapped.self] }
}

extension Array: WrapsStoredValues {
    fileprivate static var wrappedTypes: [Any.Type] { [Element.self] }
}

extension Set: WrapsStoredValues {
    fileprivate static var wrappedTypes: [Any.Type] { [Element.self] }
}

extension Dictionary: WrapsStoredValues {
    fileprivate static var wrappedTypes: [Any.Type] { [Key.self, Value.self] }
}

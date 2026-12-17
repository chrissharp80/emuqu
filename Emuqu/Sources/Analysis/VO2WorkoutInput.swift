import Foundation

/// How a workout was moved through, as the estimate treats it (section 18.2).
enum VO2Activity: String, Codable, Sendable {
    case walk
    case hike
    case run
    case trailRun
    case ride

    var isFoot: Bool { self != .ride }
    var isWalkOrHike: Bool { self == .walk || self == .hike }

    /// The equation a doubtful step falls back to.
    var recordedGait: VO2Gait { (self == .run || self == .trailRun) ? .run : .walk }

    /// Untagged hikes and trail runs are assumed to be on trail (section 5.3).
    var untaggedSurface: VO2Surface { (self == .hike || self == .trailRun) ? .assumedTrail : .unknown }
}

/// Who recorded the workout (section 4.1).
enum VO2RecordingProfile: String, Codable, Sendable {
    case native
    case imported

    var gradeWindowMeters: Double { self == .native ? 50 : 60 }
    var gradeFloor: Double { self == .native ? 0.5 : 1.0 }
    var strapNoise: Double { self == .native ? 3 : 5 }
    var costOffsetSD: Double { self == .native ? 0.03 : 0.06 }
}

/// One GPS fix. Times are clock seconds from the workout start, with pauses
/// included. Negative accuracies or speeds are the platform's "invalid".
struct VO2Fix: Codable, Equatable, Sendable {
    var time: Double
    var latitude: Double
    var longitude: Double
    var horizontalAccuracy: Double
    var chipSpeed: Double?
    var speedAccuracy: Double?
}

/// One altitude reading, metres. Native workouts carry the barometer trace
/// (height change only); imported ones carry the route's altitude.
struct VO2AltitudeSample: Codable, Equatable, Sendable {
    var time: Double
    var meters: Double
}

/// One heart-rate value. A per-second strap sample has `end == start`; an
/// imported value that covers a span keeps its start and end.
struct VO2HeartRateReading: Codable, Equatable, Sendable {
    var start: Double
    var end: Double
    var bpm: Double
    var isWrist: Bool
    /// Share of corrected beats over the surrounding 2 minutes, when known.
    var correctedBeatShare: Double?

    var midpoint: Double { (start + end) / 2 }
    var isSpan: Bool { end > start }
}

/// A value at a time (cadence in steps/min, power in watts).
struct VO2TimedValue: Codable, Equatable, Sendable {
    var time: Double
    var value: Double
}

/// A pause, manual or automatic, in clock seconds.
struct VO2Pause: Codable, Equatable, Sendable {
    var start: Double
    var end: Double

    func contains(_ time: Double) -> Bool { time >= start && time < end }
}

/// Everything the engine needs about one workout, gathered by the coordinator.
/// No Apple Health or storage types reach the engine.
struct VO2WorkoutInput: Codable, Equatable, Sendable {
    var id: String
    var start: Date
    var clockDuration: Double
    var activity: VO2Activity
    var profile: VO2RecordingProfile
    var fixes: [VO2Fix]
    var altitudes: [VO2AltitudeSample]
    /// Median location altitude above sea level, for the altitude factor.
    var medianAltitude: Double?
    var heartRates: [VO2HeartRateReading]
    var cadence: [VO2TimedValue]
    var power: [VO2TimedValue]
    var pauses: [VO2Pause]
    var temperatureCelsius: Double?
    var surfaceTag: VO2Surface?
    var packKg: Double
    var usedPoles: Bool
    var isIndoor: Bool
    /// Overnight lnRMSSD more than one SD below its 28-day mean.
    var lowOvernightHRV: Bool
    /// Grade uncertainty, percent, that the workout's altitude carries as a
    /// whole: for a stored GPS track, how far its climb is from the saved
    /// barometer climb, over the distance (section 18.3). Added to every
    /// step's grade SD. Zero for a barometer trace or a watch route.
    var altitudeGradeSD = 0.0
    /// For a stored GPS track that took its heights from the person's own
    /// barometer walks (section 18.3), a digest of those heights, so the
    /// catalog notices when they change. Nil otherwise.
    var streetHeightsDigest: String?

    var surface: VO2Surface { surfaceTag ?? activity.untaggedSurface }
    var stepCount: Int { Int((clockDuration / VO2Units.stepSeconds).rounded(.up)) }
    var hasChipSpeed: Bool { fixes.contains { ($0.chipSpeed ?? -1) >= 0 } }
}

/// The person-level values that apply on a workout's date (sections 4.5, 7.4, 9.4).
struct VO2WorkoutContext: Codable, Equatable, Sendable {
    var bodyMassKg: Double
    var restingHeartRate: Double
    var maxHeartRate: Double
    /// The highest refused reading above the maximum, if any (section 9.4).
    var highestRefusedReading: Double?
}

extension VO2WorkoutInput {
    /// Blocks with valid heart rate before any other rule, for choosing among
    /// duplicates (section 4.1).
    var validHeartRateBlockCount: Int {
        let blockSeconds = VO2Units.stepSeconds * Double(VO2Units.stepsPerBlock)
        let grouped = Dictionary(grouping: heartRates) { Int(($0.midpoint / blockSeconds).rounded(.down)) }
        let minimum = profile == .native ? VO2BlockSelector.nativeMinimumSeconds : 1
        return grouped.values.filter { Set($0.map { Int($0.start.rounded(.down)) }).count >= minimum }.count
    }

    /// The summary the duplicate rule and the event order read.
    var summary: VO2WorkoutSummary {
        VO2WorkoutSummary(
            id: id, start: start, end: start.addingTimeInterval(clockDuration), profile: profile,
            validHeartRateBlocks: validHeartRateBlockCount
        )
    }
}

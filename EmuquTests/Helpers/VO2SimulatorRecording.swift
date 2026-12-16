@testable import Emuqu
import Foundation

/// Ways the simulated speed sensor goes wrong, for the behavior tests.
enum VO2SimSpeedFault: Sendable, Equatable {
    case none
    /// Chip speed wobbles 0.1 m/s per 5 s step, with six false jumps of up to 8 m/s.
    case wobbleAndJumps
    /// No chip speed; positions wobble along the track by this many meters over 60 s.
    case positionsOnly(wobbleMeters: Double)
    /// One minute of chip speed at twice the true speed, mid-workout.
    case doubledMinute
}

/// The sensor errors of a simulated recording.
struct VO2SimSensors: Sendable, Equatable {
    /// SD of the barometer's own noise in each altitude reading, meters.
    var altitudeNoiseSD = Self.barometerNoise / Self.pressurePerMeter
    /// SD of the weather's pressure change during a workout, as meters of
    /// false height per hour.
    var weatherDriftSD = Self.weatherChangeAt99Percent / Self.pressurePerMeter / Self.twoSided99PercentZ
    /// SD of the correlated chip-speed error, as a share of speed.
    var speedNoiseSD = 0.02
    /// Grade read high or low throughout.
    var gradeScale = 1.0
    /// Amplitude of a slowly wandering grade error, points.
    var slowGradeError = 0.0
    /// Grade read this many points high throughout.
    var gradeOffset = 0.0
    var speedFault = VO2SimSpeedFault.none
    var profile = VO2RecordingProfile.native
    /// One heart-rate sample per 15 s block, as some imported recordings hold.
    var thinHeartRate = false
    /// Power read high or low throughout.
    var powerScale = 1.0

    /// No sensor error at all, for fixtures whose numbers are worked by hand.
    static let exact = VO2SimSensors(altitudeNoiseSD: 0, weatherDriftSD: 0, speedNoiseSD: 0)

    static let slowErrorPeriod = 1200.0
    /// Pressure falls 0.12 hPa for each meter climbed (Yi et al. 2019,
    /// Sensors 19:3622, section 2).
    static let pressurePerMeter = 0.12
    /// SD of one barometer reading at rest, hPa: the noisier of the two phones
    /// in Yi et al. 2019, Table 1. The table states no unit; the paper's other
    /// pressure tables are in hPa.
    static let barometerNoise = 0.034
    /// Weather changes pressure by less than 100 Pa an hour 99 percent of the
    /// time (Manivannan et al. 2020, Sensors 20:6786, section 4.1), hPa/h.
    static let weatherChangeAt99Percent = 1.0
    /// Standard normal value that 99 percent of draws stay within.
    static let twoSided99PercentZ = 2.576
    static let secondsPerHour = 3600.0
}

/// Turns per-second truth into what the phone records: GPS fixes along a
/// straight bearing with chip speed, a barometer trace from 0, cadence,
/// strap heart rate and power. Each sensor draws from its own stream, so a
/// faulty recording differs from the clean one only by its fault.
struct VO2SimRecorder: Sendable {
    let sensors: VO2SimSensors
    let seed: UInt64

    /// Meters per degree of latitude on the sphere the engine's haversine uses,
    /// so distance along a meridian comes back exactly.
    static let metersPerDegree = 6_371_000.0 * Double.pi / 180
    static let startLatitude = 45.0
    static let longitude = 7.0

    func input(id: String, start: Date, plan: VO2SimWorkoutPlan, motion: VO2SimMotion, heartRates: [Double], temperature: Double?) -> VO2WorkoutInput {
        let isRide = plan.activity == .ride
        let fixes = isRide ? [] : self.fixes(motion)
        let altitudes = isRide ? [] : self.altitudes(motion)
        let cadence = isRide ? [] : self.cadence(motion)
        let power = motion.power.indices.map { VO2TimedValue(time: Double($0), value: motion.power[$0] * sensors.powerScale) }
        return VO2WorkoutInput(
            id: id, start: start, clockDuration: Double(motion.seconds), activity: plan.engineActivity, profile: sensors.profile,
            fixes: fixes, altitudes: altitudes, medianAltitude: nil, heartRates: readings(heartRates), cadence: cadence, power: power,
            pauses: [], temperatureCelsius: temperature, surfaceTag: plan.surfaceTag, packKg: 0, usedPoles: false, isIndoor: false,
            lowOvernightHRV: false
        )
    }

    func fixes(_ motion: VO2SimMotion) -> [VO2Fix] {
        var random = VO2SimRandom(seed: VO2SimRandom.childSeed(seed, 11))
        var error = VO2SimAR1(sd: sensors.speedNoiseSD, correlation: 0.9, random: &random)
        let fault = VO2SimSpeedFaultPlan(sensors.speedFault, seconds: motion.seconds, seed: VO2SimRandom.childSeed(seed, 12))
        var distance = 0.0
        var result: [VO2Fix] = []
        result.reserveCapacity(motion.seconds)
        for second in 0 ..< motion.seconds {
            let speed = motion.speeds[second]
            let chip = fault.chipSpeed(speed, second: second, error: error.advance(&random))
            let along = distance + fault.positionOffset(second)
            result.append(VO2Fix(
                time: Double(second), latitude: Self.startLatitude + along / Self.metersPerDegree, longitude: Self.longitude,
                horizontalAccuracy: 5, chipSpeed: chip, speedAccuracy: chip == nil ? nil : 0.3
            ))
            distance += speed
        }
        return result
    }

    /// Barometer heights from 0, sampled half a second after each fix so a
    /// step's mean sits at the step's middle, as its distance does. The
    /// barometer errs in height, not in grade: each reading carries its own
    /// noise, and the weather moves the whole trace at a steady rate.
    func altitudes(_ motion: VO2SimMotion) -> [VO2AltitudeSample] {
        var random = VO2SimRandom(seed: VO2SimRandom.childSeed(seed, 21))
        let phase = random.uniform(0 ... 2 * Double.pi)
        let drift = random.normal(mean: 0, sd: sensors.weatherDriftSD) / VO2SimSensors.secondsPerHour
        var altitude = 0.0
        var result: [VO2AltitudeSample] = []
        result.reserveCapacity(motion.seconds)
        for second in 0 ..< motion.seconds {
            let slow = sensors.slowGradeError * sin(2 * Double.pi * Double(second) / VO2SimSensors.slowErrorPeriod + phase)
            let measured = motion.grades[second] * sensors.gradeScale + sensors.gradeOffset + slow
            let rise = measured / 100 * motion.speeds[second]
            let time = Double(second) + 0.5
            let noise = random.normal(mean: 0, sd: sensors.altitudeNoiseSD)
            result.append(VO2AltitudeSample(time: time, meters: altitude + rise / 2 + drift * time + noise))
            altitude += rise
        }
        return result
    }

    func cadence(_ motion: VO2SimMotion) -> [VO2TimedValue] {
        motion.speeds.indices.compactMap { second in
            let speed = motion.speeds[second]
            guard speed >= VO2Units.standingSpeed else { return nil }
            let value = motion.gaits[second] == .run ? 165 + 5 * (speed - 3) : 100 + 12 * speed
            return VO2TimedValue(time: Double(second), value: value)
        }
    }

    /// Strap readings each second, rounded as a strap reports them; or one
    /// point reading per block for a thin imported recording.
    func readings(_ rates: [Double]) -> [VO2HeartRateReading] {
        guard sensors.thinHeartRate else {
            return rates.indices.map { VO2HeartRateReading(start: Double($0), end: Double($0), bpm: rates[$0].rounded(), isWrist: false, correctedBeatShare: nil) }
        }
        var random = VO2SimRandom(seed: VO2SimRandom.childSeed(seed, 31))
        return stride(from: 0, to: rates.count, by: 15).compactMap { block in
            let second = block + random.integer(0 ... 14)
            guard second < rates.count else { return nil }
            return VO2HeartRateReading(start: Double(second), end: Double(second), bpm: rates[second].rounded(), isWrist: false, correctedBeatShare: nil)
        }
    }
}

/// Where and how a speed fault strikes in one recording.
struct VO2SimSpeedFaultPlan: Sendable {
    let fault: VO2SimSpeedFault
    /// False chip speeds by 5 s step.
    var jumps: [Int: Double] = [:]
    /// Wobble added to chip speed by 5 s step.
    var wobble: [Int: Double] = [:]
    var doubled: Range<Int> = 0 ..< 0
    var wobbleMeters = 0.0

    init(_ fault: VO2SimSpeedFault, seconds: Int, seed: UInt64) {
        self.fault = fault
        var random = VO2SimRandom(seed: seed)
        switch fault {
        case .none: break
        case .wobbleAndJumps:
            let steps = seconds / Int(VO2Units.stepSeconds)
            for step in 0 ..< steps { wobble[step] = random.normal(mean: 0, sd: 0.1) }
            for _ in 0 ..< 6 { jumps[random.integer(40 ... max(41, steps - 2))] = random.uniform(3 ... 8) }
        case let .positionsOnly(meters):
            wobbleMeters = meters
        case .doubledMinute:
            let start = seconds / 2
            doubled = start ..< start + 60
        }
    }

    func chipSpeed(_ speed: Double, second: Int, error: Double) -> Double? {
        if case .positionsOnly = fault { return nil }
        guard speed > 0 else { return 0 }
        let step = second / Int(VO2Units.stepSeconds)
        if let jump = jumps[step] { return jump }
        let factor = doubled.contains(second) ? 2.0 : 1.0
        return max(0, speed * factor * (1 + error) + (wobble[step] ?? 0))
    }

    /// Position error along the track, meters, with a 60 s period.
    func positionOffset(_ second: Int) -> Double {
        wobbleMeters * sin(2 * Double.pi * Double(second) / 60)
    }
}

import Foundation

/// Horizontal speed per step after section 4.2 and the removals of 4.6.
struct VO2PreparedSpeeds: Equatable, Sendable {
    /// Smoothed horizontal speed; 0 while standing; nil where missing or removed.
    var smoothed: [Double?]
    var standing: [Bool]
    /// Removed as a jump or as a speed that cannot be walking: doubtful demand.
    var removed: [Bool]
}

extension VO2StepBuilder {
    func preparedSpeeds(track: VO2FixTrack, paused: [Bool], cadence: [Double?]) -> VO2PreparedSpeeds {
        input.hasChipSpeed
            ? chipSpeeds(track: track, paused: paused, cadence: cadence)
            : positionSpeeds(track: track, paused: paused)
    }

    // MARK: Chip speed

    private func chipSpeeds(track: VO2FixTrack, paused: [Bool], cadence: [Double?]) -> VO2PreparedSpeeds {
        let raw = track.stepChipSpeeds(stepCount: stepCount)
        var states: [VO2SpeedState] = (0 ..< stepCount).map { index in
            if paused[index] { return .standing }
            guard let speed = raw[index] else { return .missing }
            return speed < VO2Units.standingSpeed ? .standing : .moving(speed)
        }
        states = Self.removingJumps(states, halfWidth: Self.chipSmoothingHalfWidth)
        states = removingImpossibleWalking(states, cadence: cadence)
        let smoothed = Self.centredMeans(states, halfWidth: Self.chipSmoothingHalfWidth)
        return VO2PreparedSpeeds(
            smoothed: smoothed,
            standing: states.map { $0 == .standing },
            removed: states.map { $0 == .removed }
        )
    }

    /// Hampel filter: a moving step whose speed is more than 3 scaled MADs
    /// from the median of the moving steps in its centred window is removed.
    static func removingJumps(_ states: [VO2SpeedState], halfWidth: Int) -> [VO2SpeedState] {
        states.indices.map { index -> VO2SpeedState in
            guard let speed = states[index].movingValue else { return states[index] }
            let window = movingValues(states, around: index, halfWidth: halfWidth)
            let median = VO2Statistics.median(window)
            let mad = VO2Statistics.median(window.map { abs($0 - median) })
            return abs(speed - median) > 3 * 1.4826 * mad && window.count > 2 ? .removed : states[index]
        }
    }

    static func movingValues(_ states: [VO2SpeedState], around index: Int, halfWidth: Int) -> [Double] {
        let lower = max(0, index - halfWidth)
        let upper = min(states.count - 1, index + halfWidth)
        return (lower ... upper).compactMap { states[$0].movingValue }
    }

    /// On a walk or hike, a 5 s speed above 1.96 m/s that does not count as
    /// running cannot be walking and is removed before smoothing.
    private func removingImpossibleWalking(_ states: [VO2SpeedState], cadence: [Double?]) -> [VO2SpeedState] {
        guard input.activity.isWalkOrHike else { return states }
        let gaits = VO2GaitClassifier(activity: input.activity).classify(speeds: states.map(\.movingValue), cadence: cadence)
        return states.indices.map { index -> VO2SpeedState in
            guard let speed = states[index].movingValue, speed > Self.walkingSpeedLimit else { return states[index] }
            return gaits[index].gait == .run ? states[index] : .removed
        }
    }

    /// Centred mean over the moving steps in the window; standing steps read 0.
    static func centredMeans(_ states: [VO2SpeedState], halfWidth: Int) -> [Double?] {
        states.indices.map { index -> Double? in
            switch states[index] {
            case .standing: return 0
            case .missing, .removed: return nil
            case .moving: return VO2Statistics.mean(movingValues(states, around: index, halfWidth: halfWidth))
            }
        }
    }

    // MARK: Positions only

    /// Distance over time with a centred 120 s average. Standing comes only
    /// from the saved pauses, because positions wander while standing still.
    /// A step right after a pause has no speed of its own: its distance runs
    /// from inside the pause, so it would read as part walking, part standing.
    private func positionSpeeds(track: VO2FixTrack, paused: [Bool]) -> VO2PreparedSpeeds {
        let distances = track.stepDistances(stepCount: stepCount)
        let states: [VO2SpeedState] = (0 ..< stepCount).map { index in
            if paused[index] { return .standing }
            guard index > 0, !paused[index - 1], let current = distances[index], let earlier = distances[index - 1],
                  current.segment == earlier.segment else { return .missing }
            return .moving(max(0, current.meters - earlier.meters) / VO2Units.stepSeconds)
        }
        return VO2PreparedSpeeds(
            smoothed: Self.centredMeans(states, halfWidth: Self.positionSmoothingHalfWidth),
            standing: paused,
            removed: Array(repeating: false, count: stepCount)
        )
    }
}

/// Median and mean of plain arrays.
enum VO2Statistics {
    static func mean(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    static func standardDeviation(_ values: [Double]) -> Double {
        guard values.count > 1, let average = mean(values) else { return 0 }
        let squares = values.reduce(0) { $0 + ($1 - average) * ($1 - average) }
        return (squares / Double(values.count - 1)).squareRoot()
    }
}

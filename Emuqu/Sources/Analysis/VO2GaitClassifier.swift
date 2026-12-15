import Foundation

/// A step's gait and whether it was doubtful (section 4.4).
struct VO2GaitDecision: Equatable, Sendable {
    var gait: VO2Gait
    var isDoubtful: Bool
}

/// Section 4.4: walking or running from cadence and speed. Cadence alone does
/// not decide; a change must last 10 s (two steps) to count, and then applies
/// from its first step.
struct VO2GaitClassifier: Sendable {
    let activity: VO2Activity

    private enum Kind: Equatable {
        case walk
        case run
        case doubtful
    }

    static let minimumRunSteps = 2

    func classify(speeds: [Double?], cadence: [Double?]) -> [VO2GaitDecision] {
        var kinds: [Kind] = []
        for index in speeds.indices {
            let previous = kinds.last ?? defaultKind
            kinds.append(speeds[index].map { kind(speed: $0, cadence: cadence[index]) } ?? previous)
        }
        return Self.persisting(kinds).map(decision)
    }

    private var defaultKind: Kind { activity.recordedGait == .run ? .run : .walk }

    private func kind(speed: Double, cadence: Double?) -> Kind {
        let isWalkOrHike = activity.isWalkOrHike
        guard let cadence else { return isWalkOrHike ? walkNoCadence(speed) : runNoCadence(speed) }
        return isWalkOrHike ? walkWithCadence(speed, cadence) : runWithCadence(speed, cadence)
    }

    private func walkWithCadence(_ speed: Double, _ cadence: Double) -> Kind {
        if cadence < 130 || speed < 1.4 { return .walk }
        if cadence >= 150, speed >= 1.8 { return .run }
        return .doubtful
    }

    private func runWithCadence(_ speed: Double, _ cadence: Double) -> Kind {
        if cadence < 130, speed <= 2.2 { return .walk }
        if cadence >= 140 { return .run }
        return .doubtful
    }

    private func walkNoCadence(_ speed: Double) -> Kind {
        speed <= VO2StepBuilder.walkingSpeedLimit ? .walk : .doubtful
    }

    private func runNoCadence(_ speed: Double) -> Kind {
        if speed < 1.8 { return .walk }
        return speed > 2.2 ? .run : .doubtful
    }

    /// A run of a new kind shorter than two steps keeps the kind before it.
    private static func persisting(_ kinds: [Kind]) -> [Kind] {
        var result = kinds
        var start = 0
        while start < kinds.count {
            let end = runEnd(kinds, from: start)
            let isShort = end - start + 1 < minimumRunSteps
            if isShort, start > 0 { result.replaceSubrange(start ... end, with: repeatElement(result[start - 1], count: end - start + 1)) }
            start = end + 1
        }
        return result
    }

    /// Last index of the run of equal kinds that starts at `start`.
    private static func runEnd(_ kinds: [Kind], from start: Int) -> Int {
        var end = start
        while end + 1 < kinds.count, kinds[end + 1] == kinds[start] { end += 1 }
        return end
    }

    private func decision(_ kind: Kind) -> VO2GaitDecision {
        switch kind {
        case .walk: VO2GaitDecision(gait: .walk, isDoubtful: false)
        case .run: VO2GaitDecision(gait: .run, isDoubtful: false)
        case .doubtful: VO2GaitDecision(gait: activity.recordedGait, isDoubtful: true)
        }
    }
}

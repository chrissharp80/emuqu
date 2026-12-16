import Foundation

/// The GPS fixes of a workout after bad readings are removed (section 4.6):
/// a fix with invalid accuracy, accuracy worse than 20 m, or an implied speed
/// above 8 m/s on foot is dropped together with the distance on both sides of
/// it, so the track breaks into segments that grade windows never cross.
struct VO2FixTrack: Sendable {
    struct Point: Equatable, Sendable {
        var time: Double
        var distance: Double
        var segment: Int
        var chipSpeed: Double?
    }

    let points: [Point]

    /// Distance is not drawn across a dropout longer than this: the speed in
    /// between is unknown, and the gap rules of section 4.6 apply instead.
    static let longestInterpolation = 10.0

    init(fixes: [VO2Fix], maximumSpeed: Double, worstAccuracy: Double) {
        points = Self.clean(fixes.sorted { $0.time < $1.time }, maximumSpeed: maximumSpeed, worstAccuracy: worstAccuracy)
    }

    private static func clean(_ fixes: [VO2Fix], maximumSpeed: Double, worstAccuracy: Double) -> [Point] {
        var result: [Point] = []
        var previous: VO2Fix?
        var segment = 0
        for fix in fixes {
            guard isUsable(fix, after: previous, maximumSpeed: maximumSpeed, worstAccuracy: worstAccuracy) else {
                segment += 1
                previous = nil
                continue
            }
            let step = previous.map { metersBetween($0, fix) } ?? 0
            result.append(Point(time: fix.time, distance: (result.last?.distance ?? 0) + step, segment: segment, chipSpeed: validChipSpeed(fix)))
            previous = fix
        }
        return result
    }

    private static func isUsable(_ fix: VO2Fix, after previous: VO2Fix?, maximumSpeed: Double, worstAccuracy: Double) -> Bool {
        guard fix.horizontalAccuracy >= 0, fix.horizontalAccuracy <= worstAccuracy else { return false }
        guard let previous, fix.time > previous.time else { return true }
        return metersBetween(previous, fix) / (fix.time - previous.time) <= maximumSpeed
    }

    /// Core Location marks an invalid speed with a negative speed or accuracy.
    static func validChipSpeed(_ fix: VO2Fix) -> Double? {
        guard let speed = fix.chipSpeed, speed >= 0 else { return nil }
        if let accuracy = fix.speedAccuracy, accuracy < 0 { return nil }
        return speed
    }

    /// Haversine distance, metres.
    static func metersBetween(_ lhs: VO2Fix, _ rhs: VO2Fix) -> Double {
        let radius = 6_371_000.0
        let lat1 = lhs.latitude * .pi / 180
        let lat2 = rhs.latitude * .pi / 180
        let dLat = lat2 - lat1
        let dLon = (rhs.longitude - lhs.longitude) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * radius * atan2(a.squareRoot(), (1 - a).squareRoot())
    }

    /// Mean valid chip speed of the fixes in each step.
    func stepChipSpeeds(stepCount: Int) -> [Double?] {
        var sums = Array(repeating: 0.0, count: stepCount)
        var counts = Array(repeating: 0, count: stepCount)
        for point in points {
            let index = Int((point.time / VO2Units.stepSeconds).rounded(.down))
            guard index >= 0, index < stepCount, let speed = point.chipSpeed else { continue }
            sums[index] += speed
            counts[index] += 1
        }
        return (0 ..< stepCount).map { counts[$0] > 0 ? sums[$0] / Double(counts[$0]) : nil }
    }

    /// Distance and segment at the middle of each step, interpolated between
    /// the fixes on either side within one segment; nil where none exist.
    func stepDistances(stepCount: Int) -> [VO2StepDistance?] {
        (0 ..< stepCount).map { index in
            distance(at: (Double(index) + 0.5) * VO2Units.stepSeconds)
        }
    }

    /// Index of the first point at or after the time, by binary search.
    private func firstIndex(atOrAfter time: Double) -> Int? {
        var low = 0
        var high = points.count
        while low < high {
            let middle = (low + high) / 2
            if points[middle].time < time { low = middle + 1 } else { high = middle }
        }
        return low < points.count ? low : nil
    }

    func distance(at time: Double) -> VO2StepDistance? {
        guard let after = firstIndex(atOrAfter: time) else {
            return points.last.flatMap { time - $0.time <= VO2Units.stepSeconds ? VO2StepDistance(meters: $0.distance, segment: $0.segment) : nil }
        }
        let upper = points[after]
        guard after > 0, points[after - 1].segment == upper.segment else {
            return upper.time - time <= VO2Units.stepSeconds ? VO2StepDistance(meters: upper.distance, segment: upper.segment) : nil
        }
        let lower = points[after - 1]
        let span = upper.time - lower.time
        guard span <= Self.longestInterpolation else { return nil }
        let share = span > 0 ? (time - lower.time) / span : 0
        return VO2StepDistance(meters: lower.distance + share * (upper.distance - lower.distance), segment: upper.segment)
    }
}

/// Horizontal distance along the track at a step, and its unbroken segment.
struct VO2StepDistance: Equatable, Sendable {
    var meters: Double
    var segment: Int
}

import Foundation

/// Section 18.3, "Heights from the person's own barometer walks": a map of
/// ground heights built from workouts with a saved barometer trace, so a
/// workout saved before the trace existed can take its grade from the
/// barometer instead of its location altitude.
struct VO2StreetHeights: Codable, Equatable, Sendable {
    /// One filled 5 m square: its height in its patch's frame.
    struct Square: Codable, Equatable, Sendable {
        var meters: Double
        var patch: Int
    }

    /// A point with a barometer height, from one workout.
    struct Point: Equatable, Sendable {
        var latitude: Double
        var longitude: Double
        var meters: Double
    }

    static let squareMeters = 5.0
    static let lookupMeters = 10.0
    static let worstFixAccuracy = 10.0
    static let minimumSharedSquares = 10
    static let metersPerDegree = 111_320.0

    /// Squares by "x,y" index on the local east and north grid.
    private(set) var squares: [String: Square] = [:]
    /// The workouts already in the map, by archive session.
    private(set) var workouts: Set<UUID> = []
    private(set) var patchCount = 0

    /// Changes whenever a square is filled, so workouts that could use the
    /// map are read again.
    var key: String { "\(squares.count)" }

    /// The map with one workout's points added: empty squares only, shifted
    /// onto the patch it shares most squares with.
    func adding(_ points: [Point], from workout: UUID) -> VO2StreetHeights {
        var copy = self
        copy.workouts.insert(workout)
        guard !points.isEmpty else { return copy }
        let placement = copy.placement(of: points)
        for point in points {
            let index = Self.index(point.latitude, point.longitude)
            guard copy.squares[Self.name(index)] == nil else { continue }
            copy.squares[Self.name(index)] = Square(meters: point.meters + placement.shift, patch: placement.patch)
        }
        return copy
    }

    /// The patch a new workout joins and the shift onto its heights, or a new
    /// patch when it shares fewer than `minimumSharedSquares`.
    private mutating func placement(of points: [Point]) -> (patch: Int, shift: Double) {
        var differences: [Int: [Double]] = [:]
        for point in points {
            guard let square = squares[Self.name(Self.index(point.latitude, point.longitude))] else { continue }
            differences[square.patch, default: []].append(square.meters - point.meters)
        }
        if let best = differences.max(by: { $0.value.count < $1.value.count }), best.value.count >= Self.minimumSharedSquares {
            return (best.key, VO2Statistics.median(best.value))
        }
        patchCount += 1
        return (patchCount - 1, 0)
    }
}

// MARK: - Lookup

extension VO2StreetHeights {
    /// Heights for a track, or nil when the patch covering most of it covers
    /// less than half its points. A point it does not cover gets nil.
    func heights(latitudes: [Double], longitudes: [Double]) -> [Double?]? {
        let found = zip(latitudes, longitudes).map { nearest($0, $1) }
        var counts: [Int: Int] = [:]
        for square in found.compactMap({ $0 }) { counts[square.patch, default: 0] += 1 }
        guard let best = counts.max(by: { $0.value < $1.value }), best.value * 2 >= max(found.count, 1) else { return nil }
        return found.map { $0?.patch == best.key ? $0?.meters : nil }
    }

    /// The nearest filled square within `lookupMeters` of a point.
    func nearest(_ latitude: Double, _ longitude: Double) -> Square? {
        let center = Self.index(latitude, longitude)
        return Self.offsetsByDistance.lazy.compactMap { self.squares[Self.name((center.x + $0.x, center.y + $0.y))] }.first
    }

    /// Square offsets within `lookupMeters`, nearest first.
    static let offsetsByDistance: [(x: Int, y: Int)] = {
        let reach = Int((lookupMeters / squareMeters).rounded(.up))
        let all = (-reach ... reach).flatMap { dx in (-reach ... reach).map { dy in (x: dx, y: dy) } }
        let distance = { (offset: (x: Int, y: Int)) in Double(offset.x * offset.x + offset.y * offset.y).squareRoot() * squareMeters }
        return all.filter { distance($0) <= lookupMeters }.sorted { distance($0) < distance($1) }
    }()

    static func index(_ latitude: Double, _ longitude: Double) -> (x: Int, y: Int) {
        let north = latitude * metersPerDegree
        let east = longitude * metersPerDegree * cos(latitude * .pi / 180)
        return (Int((east / squareMeters).rounded(.down)), Int((north / squareMeters).rounded(.down)))
    }

    static func name(_ index: (x: Int, y: Int)) -> String {
        "\(index.x),\(index.y)"
    }

    /// A stable digest of the heights a track took (FNV-1a over centimetres),
    /// the same on every launch.
    static func digest(_ heights: [Double?]) -> String {
        let bytes = heights.flatMap { height in
            withUnsafeBytes(of: (height.map { Int64(($0 * 100).rounded()) } ?? Int64.min).littleEndian, Array.init)
        }
        let hash = bytes.reduce(UInt64(0xCBF2_9CE4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
        return String(hash, radix: 16)
    }
}

// MARK: - Points from a barometer trace

extension VO2StreetHeights {
    /// Each fix good to `worstFixAccuracy` with the barometer height at its
    /// time, linear between readings; a fix outside the readings is left out.
    static func points(_ trace: WorkoutSensorTrace) -> [Point] {
        let readings = trace.barometer.sorted { $0.seconds < $1.seconds }
        guard readings.count >= 2 else { return [] }
        return trace.fixes.compactMap { fix in
            guard fix.horizontalAccuracy >= 0, fix.horizontalAccuracy <= worstFixAccuracy, let meters = height(at: fix.seconds, in: readings) else { return nil }
            return Point(latitude: fix.latitude, longitude: fix.longitude, meters: meters)
        }
    }

    static func height(at seconds: Double, in readings: [WorkoutSensorTrace.Barometer]) -> Double? {
        guard let first = readings.first, let last = readings.last, seconds >= first.seconds, seconds <= last.seconds else { return nil }
        guard let upper = readings.firstIndex(where: { $0.seconds >= seconds }) else { return nil }
        guard upper > 0 else { return readings[upper].meters }
        let low = readings[upper - 1], high = readings[upper]
        let span = high.seconds - low.seconds
        guard span > 0 else { return high.meters }
        return low.meters + (high.meters - low.meters) * (seconds - low.seconds) / span
    }
}

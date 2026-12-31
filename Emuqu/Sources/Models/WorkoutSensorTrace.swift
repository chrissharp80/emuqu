import Foundation

/// Raw sensor readings the VO2max estimate needs, saved with a workout.
struct WorkoutSensorTrace: Codable, Equatable, Sendable {
    struct Barometer: Codable, Equatable, Sendable {
        /// Seconds from the workout start on the wall clock, pauses included.
        let seconds: Double
        /// Relative altitude, metres, with any change made during a pause kept.
        let meters: Double
    }
    struct Fix: Codable, Equatable, Sendable {
        let seconds: Double
        let latitude: Double
        let longitude: Double
        let horizontalAccuracy: Double
        /// Chip speed, m/s; negative means invalid (Core Location's convention).
        let speed: Double
        /// Negative means invalid.
        let speedAccuracy: Double
    }
    var barometer: [Barometer]
    var fixes: [Fix]
}

// MARK: - Building from a recording

extension WorkoutSensorTrace {
    /// The trace of a recording: every delivered fix and every barometer
    /// reading taken from `start` to `end`, timed from `start`. A cached fix
    /// from before the workout (where the phone was earlier) is left out. A reading whose time,
    /// position or altitude is not a finite number is left out (the archive
    /// cannot encode it, and it places nothing); an accuracy or speed that is
    /// not finite is stored as invalid (-1). Nil when nothing is left.
    static func recorded(
        fixes: [WorkoutTrackBackup.PersistedFix],
        barometer: [WorkoutTrackBackup.PersistedBaro],
        start: Date,
        end: Date
    ) -> WorkoutSensorTrace? {
        let trace = WorkoutSensorTrace(
            barometer: barometer.filter { $0.timestamp >= start && $0.timestamp <= end }.compactMap { Barometer($0, start: start) },
            fixes: fixes.filter { $0.timestamp >= start && $0.timestamp <= end }.compactMap { Fix($0, start: start) }
        )
        return trace.isEmpty ? nil : trace
    }

    var isEmpty: Bool { barometer.isEmpty && fixes.isEmpty }

    /// The readings taken by `seconds` into the workout: what a trim to that
    /// end keeps. Nil when none are.
    func through(seconds limit: Double) -> WorkoutSensorTrace? {
        let kept = WorkoutSensorTrace(
            barometer: barometer.filter { $0.seconds <= limit },
            fixes: fixes.filter { $0.seconds <= limit }
        )
        return kept.isEmpty ? nil : kept
    }
}

extension WorkoutSensorTrace.Barometer {
    /// Nil when the reading's altitude is not a finite number.
    init?(_ reading: WorkoutTrackBackup.PersistedBaro, start: Date) {
        let seconds = reading.timestamp.timeIntervalSince(start)
        guard seconds.isFinite, reading.altitudeMeters.isFinite else { return nil }
        self.init(seconds: seconds, meters: reading.altitudeMeters)
    }
}

extension WorkoutSensorTrace.Fix {
    /// Nil when the fix's position is not a finite number. A missing or
    /// non-finite speed accuracy (a backup line written without one) reads
    /// as invalid, as do a non-finite accuracy and speed.
    init?(_ fix: WorkoutTrackBackup.PersistedFix, start: Date) {
        let seconds = fix.timestamp.timeIntervalSince(start)
        guard seconds.isFinite, fix.latitude.isFinite, fix.longitude.isFinite else { return nil }
        self.init(
            seconds: seconds, latitude: fix.latitude, longitude: fix.longitude,
            horizontalAccuracy: Self.validOrInvalid(fix.horizontalAccuracy),
            speed: Self.validOrInvalid(fix.speed),
            speedAccuracy: Self.validOrInvalid(fix.speedAccuracy ?? -1)
        )
    }

    private static func validOrInvalid(_ value: Double) -> Double {
        value.isFinite ? value : -1
    }
}

// MARK: - Compact storage

/// A workout of a few hours holds over ten thousand fixes, so the trace is
/// stored as one column per field rather than one object per reading, each
/// value rounded to what the sensor resolves (1e-6 degree, 0.01 s, m and
/// m/s) and kept as an integer. Time, position and altitude change little
/// from one reading to the next, so those columns hold the change from the
/// previous value. The Swift shape stays the plain arrays above.
extension WorkoutSensorTrace {
    private enum PackedKeys: String, CodingKey {
        case format = "v", barometer = "b", fixes = "f"
    }

    /// The layout `encode(to:)` writes. A trace in a layout this build does
    /// not know fails to decode; the workout that holds it reads it as absent.
    static let packedFormat = 1

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: PackedKeys.self)
        let format = try c.decode(Int.self, forKey: .format)
        guard format == Self.packedFormat else {
            throw DecodingError.dataCorruptedError(forKey: .format, in: c, debugDescription: "Unknown sensor trace format \(format)")
        }
        let barometer = try c.decode(PackedBarometer.self, forKey: .barometer)
        let fixes = try c.decode(PackedFixes.self, forKey: .fixes)
        self.init(barometer: try barometer.readings(), fixes: try fixes.readings())
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: PackedKeys.self)
        try c.encode(Self.packedFormat, forKey: .format)
        try c.encode(PackedBarometer(barometer), forKey: .barometer)
        try c.encode(PackedFixes(fixes), forKey: .fixes)
    }
}

/// The barometer readings as columns: time and altitude, each as the change
/// from the previous reading.
private struct PackedBarometer: Codable {
    let t: [Int]
    let m: [Int]

    init(_ readings: [WorkoutSensorTrace.Barometer]) {
        let kept = readings.filter { PackedColumn.fits($0.seconds) && PackedColumn.fits($0.meters, scale: PackedColumn.centi) }
        t = PackedColumn.deltas(kept.map(\.seconds), scale: PackedColumn.centi)
        m = PackedColumn.deltas(kept.map(\.meters), scale: PackedColumn.centi)
    }

    func readings() throws -> [WorkoutSensorTrace.Barometer] {
        try PackedColumn.requireCounts([t.count, m.count])
        let seconds = PackedColumn.sums(t, scale: PackedColumn.centi)
        let meters = PackedColumn.sums(m, scale: PackedColumn.centi)
        return zip(seconds, meters).map { WorkoutSensorTrace.Barometer(seconds: $0, meters: $1) }
    }
}

/// The fixes as columns: time and position as the change from the previous
/// fix, accuracy and speeds as they are (negative for invalid).
private struct PackedFixes: Codable {
    let t: [Int]
    let la: [Int]
    let lo: [Int]
    let h: [Int]
    let s: [Int]
    let sa: [Int]

    init(_ fixes: [WorkoutSensorTrace.Fix]) {
        let kept = fixes.filter(Self.isStorable)
        t = PackedColumn.deltas(kept.map(\.seconds), scale: PackedColumn.centi)
        la = PackedColumn.deltas(kept.map(\.latitude), scale: PackedColumn.micro)
        lo = PackedColumn.deltas(kept.map(\.longitude), scale: PackedColumn.micro)
        h = kept.map { PackedColumn.invalidIfUnfit($0.horizontalAccuracy) }
        s = kept.map { PackedColumn.invalidIfUnfit($0.speed) }
        sa = kept.map { PackedColumn.invalidIfUnfit($0.speedAccuracy) }
    }

    /// A fix whose time or position cannot be stored places nothing.
    private static func isStorable(_ fix: WorkoutSensorTrace.Fix) -> Bool {
        PackedColumn.fits(fix.seconds) && PackedColumn.fits(fix.latitude, scale: PackedColumn.micro)
            && PackedColumn.fits(fix.longitude, scale: PackedColumn.micro)
    }

    func readings() throws -> [WorkoutSensorTrace.Fix] {
        try PackedColumn.requireCounts([t.count, la.count, lo.count, h.count, s.count, sa.count])
        let seconds = PackedColumn.sums(t, scale: PackedColumn.centi)
        let latitudes = PackedColumn.sums(la, scale: PackedColumn.micro)
        let longitudes = PackedColumn.sums(lo, scale: PackedColumn.micro)
        return seconds.indices.map { i in
            WorkoutSensorTrace.Fix(
                seconds: seconds[i], latitude: latitudes[i], longitude: longitudes[i],
                horizontalAccuracy: PackedColumn.value(h[i]), speed: PackedColumn.value(s[i]),
                speedAccuracy: PackedColumn.value(sa[i])
            )
        }
    }
}

/// Rounding to integers, and the change-from-previous coding of a column.
enum PackedColumn {
    static let centi = 100.0
    static let micro = 1_000_000.0
    /// Larger scaled values are not stored: well past any real reading, and
    /// small enough that a difference of two never overflows.
    private static let largestScaled = 1e15

    /// Whether `value` rounds to a storable integer at `scale`.
    static func fits(_ value: Double, scale: Double = PackedColumn.centi) -> Bool {
        let scaled = (value * scale).rounded()
        return scaled.isFinite && abs(scaled) < largestScaled
    }

    /// `value` at 0.01, or -1 (invalid) when it cannot be stored.
    static func invalidIfUnfit(_ value: Double) -> Int {
        fits(value) ? Int((value * centi).rounded()) : -Int(centi)
    }

    /// A value stored by `invalidIfUnfit`.
    static func value(_ stored: Int) -> Double {
        Double(stored) / centi
    }

    /// Each value rounded at `scale`, as the change from the previous one.
    /// Every value must `fits`.
    static func deltas(_ values: [Double], scale: Double) -> [Int] {
        var previous = 0
        return values.map { value in
            let current = Int((value * scale).rounded())
            defer { previous = current }
            return current - previous
        }
    }

    /// The values `deltas` coded, back at `scale`. A sum past `Int`'s range
    /// (bytes no build wrote) wraps rather than traps.
    static func sums(_ deltas: [Int], scale: Double) -> [Double] {
        var running = 0
        return deltas.map { delta in
            running = running &+ delta
            return Double(running) / scale
        }
    }

    /// Columns of one table must all be as long.
    static func requireCounts(_ counts: [Int]) throws {
        guard Set(counts).count <= 1 else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Sensor trace columns differ in length: \(counts)"))
        }
    }
}

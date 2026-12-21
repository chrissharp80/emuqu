// A dataset night's beats, for the clock-time lookups.

@testable import Emuqu
import Foundation

/// A night's beats, so the clock-time lookups (the nadir's time, the night's
/// heart-rate curve) have a series to read. One beat every six seconds of
/// the recording: heart rate falls in a straight line to the dataset's nadir
/// at its nadir time and rises after it, steep enough that the curve's mean
/// is the night's mean heart rate; successive intervals alternate by the
/// night's RMSSD, so each stretch's RMSSD is the night's.
enum FloEvalBeats {
    static let stepMs: Int64 = 6000

    struct Shape {
        let durationMs: Int64
        let nadirMs: Int64
        let nadirHR: Double
        let peakHR: Double
        let halfSwingMs: Int
    }

    static func series(for night: FloEvalDataset.Overnight, start: Date, end: Date, sessionId: UUID) throws -> RRSeries {
        let shape = try self.shape(for: night, start: start, end: end)
        let points = stride(from: Int64(0), to: shape.durationMs, by: Int(stepMs)).enumerated().map { index, tMs in
            RRPoint(t_ms: tMs, rr_ms: interval(at: tMs, index: index, shape: shape))
        }
        return RRSeries(points: points, sessionId: sessionId, startDate: start)
    }

    /// The peak that makes the V's mean the night's mean: over a recording of
    /// length L with the nadir a from its start and b from its end, the V's
    /// mean sits (a² + b²) / (2 L max(a, b)) of the way from nadir to peak.
    private static func shape(for night: FloEvalDataset.Overnight, start: Date, end: Date) throws -> Shape {
        let durationMs = MillisecondOffset.between(end, and: start, fallback: 0)
        let nadirAt = try FloEvalSeeder.instant(night.nadirTimeLocal)
        let nadirMs = MillisecondOffset.between(nadirAt, and: start, fallback: 0)
        let before = Double(max(nadirMs, 1))
        let after = Double(max(durationMs - nadirMs, 1))
        let fraction = (before * before + after * after) / (2 * Double(max(durationMs, 1)) * max(before, after))
        let peak = night.nadirHrBpm + (night.meanHrBpm - night.nadirHrBpm) / max(fraction, 0.01)
        return Shape(durationMs: durationMs, nadirMs: nadirMs, nadirHR: night.nadirHrBpm, peakHR: peak, halfSwingMs: Int((night.rmssdMs / 2).rounded()))
    }

    private static func interval(at tMs: Int64, index: Int, shape: Shape) -> Int {
        let reach = Double(max(shape.nadirMs, shape.durationMs - shape.nadirMs, 1))
        let distance = Double(abs(tMs - shape.nadirMs))
        let heartRate = distance < 150_000 ? shape.nadirHR : shape.nadirHR + (shape.peakHR - shape.nadirHR) * distance / reach
        let base = Int((60000 / heartRate).rounded())
        return base + (index.isMultiple(of: 2) ? -shape.halfSwingMs : shape.halfSwingMs)
    }
}

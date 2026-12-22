import Foundation

// MARK: - Workout-start latency tracker
//
// Stamps the Start tap and logs tap → recording screen on screen: the one
// start-latency number. The work a start would build on the tap is built on
// the preflight screen instead (`WorkoutRecorder.prepareStart`), so this
// gap is what the user waits for.
//
// A tap belongs to the next start only: a start that throws clears it
// (`recordStartAbandoned`), and a tap older than `tapMatchWindowSeconds`
// when the recording screen shows (a preflight that never started, then a
// Watch start much later) is not measured.
@MainActor
final class WorkoutStartLatencyTracker {
    static let shared = WorkoutStartLatencyTracker()
    private var tapAt: Date?

    /// Longest tap → screen gap still taken as one start.
    private static let tapMatchWindowSeconds: TimeInterval = 60
    /// A gap above this is logged as a warning.
    private static let slowStartMs = 500

    init() {}

    func recordTap(at now: Date = Date()) {
        tapAt = now
        debugLog("[StartLatency] tap")
    }

    /// `start()` threw: this tap is not measured against a later start (a
    /// Watch start records no tap).
    func recordStartAbandoned() {
        tapAt = nil
    }

    /// The recording screen appeared. Logs tap → screen once per tap, and
    /// returns the gap in milliseconds; nil when no tap in the window
    /// preceded it.
    @discardableResult
    func recordRecordingScreenShown(at now: Date = Date()) -> Int? {
        guard let tapAt else { return nil }
        self.tapAt = nil
        guard now.timeIntervalSince(tapAt) <= Self.tapMatchWindowSeconds else { return nil }
        let ms = Int(now.timeIntervalSince(tapAt) * 1000)
        debugLog("[StartLatency] tap → recording screen: \(ms) ms", level: ms > Self.slowStartMs ? .warning : .info)
        return ms
    }
}

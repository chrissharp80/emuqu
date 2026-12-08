import CryptoKit
import Foundation

/// Tells a cache built from the archived workouts when they changed.
///
/// Both such caches (`TrainingMetricsCache`, `HeatAcclimationCache`) follow
/// the same two rules through it: an archive write that touched no workout
/// changes nothing, and a compute that a workout change overtook is run
/// again once it lands.
struct ArchivedWorkoutChanges {
    /// Fingerprint of the workouts the cache's result reflects, or of the
    /// last change it reacted to. Nil when there is no result to compare.
    private(set) var reflected: String?

    init(reflected: String? = nil) {
        self.reflected = reflected
    }

    /// Whether `current` differs from what the cache last reflected, which
    /// it now does.
    mutating func noteChange(to current: String) -> Bool {
        guard current != reflected else { return false }
        reflected = current
        return true
    }

    /// Records a finished compute that started from `start`. True when the
    /// workouts are `current` by now, so the result is already out of date.
    mutating func landed(startedFrom start: String, current: String) -> Bool {
        reflected = start
        return start != current
    }

    /// Fingerprint of the archived workouts among `entries`: each one's id and
    /// `fileHash`, which changes whenever its file is rewritten. It catches
    /// adds, deletes and edits and is blind to HRV nights. Reads the
    /// in-memory index only.
    ///
    /// A SHA-256 over a fixed order, not `Hasher`: `Hasher` is seeded per
    /// process, and this value is persisted and compared on the next launch.
    static func fingerprint(of entries: [SessionArchiveEntry]) -> String {
        var digest = SHA256()
        let workouts = entries
            .filter { $0.sessionType == .workout }
            .sorted { $0.sessionId.uuidString < $1.sessionId.uuidString }
        for entry in workouts {
            digest.update(data: Data("\(entry.sessionId.uuidString):\(entry.fileHash)\n".utf8))
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

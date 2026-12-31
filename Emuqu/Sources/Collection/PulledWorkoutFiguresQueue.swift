import Foundation

/// Workouts pulled from iCloud whose zones, max heart rate or energy are
/// still to be worked out on this device
/// (`SessionReanalysisCoordinator.restoreFiguresOfPulledWorkouts`). Kept in
/// `defaults` (the app's own in the app, a suite of its own in a test) so the
/// work, which takes a few per pass, can finish over later launches.
///
/// An id leaves the queue only once its figures are in place or no longer
/// needed. One still waiting goes to the back and is never dropped: it waits
/// for this device's profile (a max heart rate or a birthday), which the user
/// may enter any time, or for Apple Health to answer, which it does not while
/// the phone is locked.
struct PulledWorkoutFiguresQueue {
    private static let key = "cloudkit.pendingWorkoutFigures"
    let defaults: UserDefaults

    /// The queue after adding `ids`, oldest first.
    @discardableResult
    func adding(_ ids: [UUID]) -> [UUID] {
        var queue = stored()
        let present = Set(queue)
        queue.append(contentsOf: ids.filter { !present.contains($0) })
        save(queue)
        return queue
    }

    /// Drop ids whose figures are settled.
    func removing(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        save(stored().filter { !ids.contains($0) })
    }

    /// Move ids still waiting to the back. Only ids still queued are moved:
    /// one removed while the pass was suspended (Delete All My Data sweeping
    /// UserDefaults) must not be written back.
    func deferring(_ ids: [UUID]) {
        let queue = stored()
        let deferred = Set(ids).intersection(queue)
        guard !deferred.isEmpty else { return }
        save(queue.filter { !deferred.contains($0) } + ids.filter { deferred.contains($0) })
    }

    private func stored() -> [UUID] {
        (defaults.stringArray(forKey: Self.key) ?? []).compactMap(UUID.init(uuidString:))
    }

    private func save(_ queue: [UUID]) {
        defaults.set(queue.map(\.uuidString), forKey: Self.key)
    }
}

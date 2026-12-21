import Foundation
import os

/// The interrupted workout launch auto-recovery is working on. The launch
/// alert's Save and Resume wait for it rather than rebuild the same workout
/// alongside it from the phone's copy alone.
enum InterruptedWorkoutAutoRecovery {
    /// A caller of `waitUntilDone`, parked until its session's recovery ends,
    /// its limit passes, or its task is cancelled; whichever comes first
    /// removes it and resumes it, so it is resumed exactly once.
    private struct Waiter: Sendable {
        let sessionId: UUID
        let continuation: CheckedContinuation<Void, Never>
        /// The task that releases the waiter at its limit; set once parked.
        var limit: Task<Void, Never>?
    }

    private struct Registry: Sendable {
        var running: Set<UUID> = []
        var waiters: [UUID: Waiter] = [:]

        /// Removes `id` and the waiters parked on it, returned to be resumed.
        mutating func ending(_ id: UUID) -> [Waiter] {
            running.remove(id)
            let released = waiters.filter { $0.value.sessionId == id }
            released.keys.forEach { waiters.removeValue(forKey: $0) }
            return Array(released.values)
        }
    }

    private static let registry = OSAllocatedUnfairLock<Registry>(initialState: Registry())

    static func begin(_ id: UUID) { registry.withLock { _ = $0.running.insert(id) } }
    /// Registers `id` unless a recovery of it is registered already; true
    /// when this call registered it. The launch alert and launch
    /// auto-recovery each claim the workout, so only one rebuilds it.
    static func claim(_ id: UUID) -> Bool { registry.withLock { $0.running.insert(id).inserted } }
    /// Ends the recovery of `id` and resumes everyone waiting on it.
    static func end(_ id: UUID) {
        let released = registry.withLock { $0.ending(id) }
        released.forEach(resume)
    }
    static func isRunning(_ id: UUID) -> Bool { registry.withLock { $0.running.contains(id) } }

    /// Returns once auto-recovery of `id` has ended (`end`), after `limit`,
    /// or as soon as the calling task is cancelled.
    static func waitUntilDone(_ id: UUID, limit: TimeInterval = 150) async {
        let token = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                park(token, on: id, continuation, limit: limit)
            }
        } onCancel: {
            release(token)
        }
    }

    /// Runs synchronously inside the waiting task, so a cancellation that
    /// already happened is seen under the lock and the continuation never
    /// parks; a cancellation after it finds the waiter in `release`. The
    /// limit starts only once the waiter is parked, so it cannot fire first.
    private static func park(_ token: UUID, on id: UUID, _ continuation: CheckedContinuation<Void, Never>, limit: TimeInterval) {
        let parked = registry.withLock { registry -> Bool in
            guard registry.running.contains(id), !Task.isCancelled else { return false }
            registry.waiters[token] = Waiter(sessionId: id, continuation: continuation, limit: nil)
            return true
        }
        guard parked else {
            continuation.resume()
            return
        }
        attachLimit(limitTask(releasing: token, after: limit), to: token)
    }

    /// Stores the limit on the parked waiter; cancels it when the waiter was
    /// already released.
    private static func attachLimit(_ timer: Task<Void, Never>, to token: UUID) {
        let attached = registry.withLock { registry -> Bool in
            guard registry.waiters[token] != nil else { return false }
            registry.waiters[token]?.limit = timer
            return true
        }
        if !attached { timer.cancel() }
    }

    /// Releases the waiter `token` once `limit` has passed.
    private static func limitTask(releasing token: UUID, after limit: TimeInterval) -> Task<Void, Never> {
        Task {
            do {
                try await Task.sleep(for: .seconds(max(limit, 0)))
            } catch {
                return
            }
            release(token)
        }
    }

    private static func release(_ token: UUID) {
        guard let waiter = registry.withLock({ $0.waiters.removeValue(forKey: token) }) else { return }
        resume(waiter)
    }

    private static func resume(_ waiter: Waiter) {
        waiter.limit?.cancel()
        waiter.continuation.resume()
    }
}

/// Bound auto-recovery attempts per session. Recovering a large strap
/// session is memory-heavy; if iOS kills the app mid-recovery BEFORE the
/// crash flag clears, the next launch retries, a relaunch loop. After a few
/// tries, stop auto-recovering and defer to the manual "Recover session" card
/// so we quit fighting the OS. Data stays safe in the backups either way.
///
/// One dictionary holds the count of the workout being recovered only:
/// recording an attempt drops any other workout's count and a recovery
/// clears its own, so counts for workouts that never recover do not pile up.
@MainActor
enum AutoRecoveryAttempts {
    private static let key = "autoRecoverAttempts"
    private static let limit = 3

    static func remain(for sessionId: UUID) -> Bool {
        let attempts = count(for: sessionId)
        guard attempts < limit else {
            debugLog("[RRCollector] Auto-recovery: \(sessionId.uuidString.prefix(8)) hit \(attempts) attempts — deferring to manual card to break the relaunch loop")
            return false
        }
        return true
    }

    static func record(_ sessionId: UUID) {
        let attempts = count(for: sessionId) + 1
        UserDefaults.standard.set([sessionId.uuidString: attempts], forKey: key)
        debugLog("[RRCollector] Auto-recovery: interrupted workout \(sessionId.uuidString.prefix(8)) — attempt \(attempts)")
    }

    static func clear(_ sessionId: UUID) {
        guard count(for: sessionId) > 0 else { return }
        UserDefaults.standard.removeObject(forKey: key)
    }

    private static func count(for sessionId: UUID) -> Int {
        UserDefaults.standard.dictionary(forKey: key)?[sessionId.uuidString] as? Int ?? 0
    }
}

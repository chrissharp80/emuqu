// A wait that suspends instead of parking the main thread: the deadline race
// every bounded resolver read goes through.

import CryptoKit
import Foundation
import os

/// A wait that suspends instead of parking the main thread (the App Watchdog
/// kills an app whose main thread stops responding, mid-workout included):
///
///   • `operation` runs in a detached task, off the caller's actor.
///   • The first to finish wins: the operation's value, nil at the
///     deadline, or nil when the caller is cancelled (the user's Stop). The
///     caller resumes once.
///   • The losing deadline is cancelled. A losing operation is cancelled
///     too, unless the caller warms a cache with it (`.keepRunning`: a road
///     lookup or a saved-route build that finishes in the background so the
///     next call reads it at once).
///   • Unstructured on purpose: a task group waits for every child, so an
///     operation that ignores cancellation (a HealthKit callback, a
///     geocoder) would hold the caller past its deadline.
enum FactResolveTimeout {
    /// What the end of the wait does to an operation still running.
    enum OnDeadline: Sendable {
        /// Cancels it: nothing reads its result.
        case cancel
        /// Lets it finish: it fills a cache the next call reads.
        case keepRunning
    }

    static func withTimeout<T>(
        _ timeout: AssistantTimeout,
        onDeadline: OnDeadline = .cancel,
        _ operation: @escaping @Sendable () async -> T?
    ) async -> T? {
        let race = TimeoutRace<T>(cancelsLosingWork: onDeadline == .cancel)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { race.run(operation, until: timeout, resuming: $0) }
        } onCancel: {
            race.end()
        }
    }
}

/// One `FactResolveTimeout` race: the operation, the deadline and the
/// caller's cancellation each try to end it; the first resumes the caller,
/// once, and cancels the racers that lost.
private final class TimeoutRace<T>: Sendable {
    private struct State: Sendable {
        var continuation: CheckedContinuation<T?, Never>?
        var isOver = false
        var work: Task<Void, Never>?
        var deadline: Task<Void, Never>?
    }

    /// What `close` hands the racer that ended the race.
    private struct Losers: Sendable {
        let continuation: CheckedContinuation<T?, Never>?
        let work: Task<Void, Never>?
        let deadline: Task<Void, Never>?
    }

    /// Whether the operation is cancelled when the deadline or the caller ends the race.
    private let cancelsLosingWork: Bool
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(cancelsLosingWork: Bool) {
        self.cancelsLosingWork = cancelsLosingWork
    }

    /// Starts the operation and the deadline for the caller waiting on
    /// `continuation`. A caller cancelled before the race began is resumed
    /// with nil at once, and nothing starts.
    func run(_ operation: @escaping @Sendable () async -> T?, until timeout: AssistantTimeout, resuming continuation: CheckedContinuation<T?, Never>) {
        guard arm(continuation) else { return }
        hold(
            work: Task.detached { self.finish(returning: await operation()) },
            deadline: Task.detached { await self.expire(after: timeout) }
        )
    }

    /// Keeps the caller's continuation. False, with the caller resumed with
    /// nil, when the caller was cancelled before the race began.
    private func arm(_ continuation: CheckedContinuation<T?, Never>) -> Bool {
        let isOpen = state.withLock { state -> Bool in
            if !state.isOver { state.continuation = continuation }
            return !state.isOver
        }
        if !isOpen { continuation.resume(returning: nil) }
        return isOpen
    }

    /// Keeps the racers so the losers can be cancelled. A race that ended
    /// before they were kept cancels them at once.
    private func hold(work: Task<Void, Never>, deadline: Task<Void, Never>) {
        let isOver = state.withLock { state -> Bool in
            state.work = work
            state.deadline = deadline
            return state.isOver
        }
        guard isOver else { return }
        deadline.cancel()
        if cancelsLosingWork { work.cancel() }
    }

    /// The operation's value ends the race; the deadline is cancelled.
    func finish(returning value: sending T?) {
        guard let losers = close() else { return }
        losers.deadline?.cancel()
        losers.continuation?.resume(returning: value)
    }

    /// The deadline: ends the race with nil after `timeout`, unless the race
    /// ended first and cancelled the sleep.
    func expire(after timeout: AssistantTimeout) async {
        do {
            try await Task.sleep(for: .seconds(timeout.seconds))
        } catch {
            return // cancelled: the race is already over
        }
        end()
    }

    /// Ends the race with nil (the deadline passed, or the caller was
    /// cancelled): the deadline stops, and the operation too unless it warms
    /// a cache.
    func end() {
        guard let losers = close() else { return }
        losers.deadline?.cancel()
        if cancelsLosingWork { losers.work?.cancel() }
        losers.continuation?.resume(returning: nil)
    }

    /// Marks the race over and hands back what the racer that ended it
    /// resumes and cancels; nil when it was already over.
    private func close() -> Losers? {
        state.withLock { state -> Losers? in
            guard !state.isOver else { return nil }
            state.isOver = true
            let losers = Losers(continuation: state.continuation, work: state.work, deadline: state.deadline)
            state.continuation = nil
            return losers
        }
    }
}

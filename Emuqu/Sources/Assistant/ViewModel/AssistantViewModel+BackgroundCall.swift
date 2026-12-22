// Draining a best-effort background provider call (the summary, fact
// extraction) against a timeout.

import Foundation

extension AssistantViewModel {
    /// Drain a stream's text deltas, giving up after `timeout`. Nil on any
    /// failure (provider error or timeout), which is logged — summarisation
    /// and extraction are best-effort and never surface an error to the user.
    /// The text of a stream that failed partway is never returned, so neither
    /// caller can act on a partial reply.
    static func collect(
        _ stream: AsyncThrowingStream<AIStreamEvent, Error>,
        timeout: AssistantTimeout
    ) async -> String? {
        do {
            return try await drainRacingTimeout(stream, timeout: timeout)
        } catch {
            debugLog("[Assistant] background provider call failed or timed out after \(timeout.seconds) s: \(error.localizedDescription)", level: .warning)
            return nil
        }
    }

    /// Race the drain against a `timeout` sleep: the first to finish wins
    /// and the other is cancelled. The sleep winning throws
    /// `AIProviderError.cancelled`; a stream error is rethrown.
    private static func drainRacingTimeout(
        _ stream: AsyncThrowingStream<AIStreamEvent, Error>,
        timeout: AssistantTimeout
    ) async throws -> String? {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { try await drainTextDeltas(stream) }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout.seconds))
                throw AIProviderError.cancelled
            }
            let first = try await group.next()
            group.cancelAll()
            return first
        }
    }

    private static func drainTextDeltas(_ stream: AsyncThrowingStream<AIStreamEvent, Error>) async throws -> String {
        var local = ""
        for try await event in stream {
            if case let .textDelta(chunk) = event { local.append(chunk) }
        }
        return local
    }
}

// Streaming Apple's reply to the chat: the token cap, cumulative snapshots turned
// into sentence-sized deltas, and a failure after part of the reply was shown.

import Foundation
#if canImport(FoundationModels)
    import FoundationModels
#endif

extension AppleFoundationProvider {
    #if canImport(FoundationModels)
        /// Caps the reply at the reserve the turn budget keeps for it, so a
        /// long answer cannot run past the window after it began streaming.
        /// The instructions ask for answers well inside the cap
        /// (`AppleReplyTrimmer.lengthRule`); a reply that still reaches it
        /// ends at its last complete sentence (`AppleReplyRelay`).
        @available(iOS 26, *)
        static var replyOptions: GenerationOptions {
            GenerationOptions(maximumResponseTokens: AppleContextCompactor.responseReserve)
        }

        /// Apple emits cumulative snapshots — each event carries the full
        /// response so far. Pull the `.content` text out (NOT
        /// `String(describing:)`, which would dump the whole struct debug
        /// description) and hand it to `AppleReplyRelay`, which shows the
        /// reply a complete sentence or line at a time and, when the reply
        /// ran into the token cap, drops the unfinished last sentence.
        ///
        /// Returns the whole generated reply, which is what the session now
        /// holds. A failure after text was shown comes out as
        /// `FailedAfterOutput`, so `runAttempts` does not retry it.
        ///
        /// A chat turn's text passes through its `gate` first: once the turn
        /// escalated to another model (`AppleToolDispatcher`), no more of
        /// Apple's reply is shown.
        @available(iOS 26, *)
        static func relay(
            _ stream: some AsyncSequence<some Any, any Error>,
            to continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation,
            gate: AppleReplyGate?
        ) async throws -> String {
            var reply = AppleReplyRelay { delta in
                guard gate?.admitText() ?? true else { return }
                continuation.yield(.textDelta(delta))
            }
            do {
                for try await snapshot in stream {
                    try Task.checkCancellation()
                    try reply.receive(Self.extractText(from: snapshot))
                }
                reply.finish()
                return reply.generated
            } catch {
                if reply.shown.isEmpty || error is CancellationError { throw error }
                throw FailedAfterOutput(underlying: error)
            }
        }

        /// A stream failure after part of the reply reached the user.
        struct FailedAfterOutput: Error {
            let underlying: Error
        }

        /// Pulls the cumulative text out of a Foundation Models stream snapshot.
        /// Snapshot types vary across SDK revisions; reflect on `.content` so we
        /// don't have to bind to a specific concrete type. A snapshot that is
        /// neither throws rather than returning its debug description, which
        /// would otherwise stream to the user as the reply.
        @available(iOS 26, *)
        private static func extractText(from snapshot: Any) throws -> String {
            let mirror = Mirror(reflecting: snapshot)
            if let content = mirror.children.first(where: { $0.label == "content" })?.value as? String {
                return content
            }
            // Some SDK builds expose a plain String snapshot; others a wrapper.
            if let str = snapshot as? String {
                return str
            }
            throw UnreadableSnapshot(typeName: String(describing: type(of: snapshot)))
        }

        /// A stream snapshot whose text could not be found. Reaches the chat
        /// through `translate` as the generic "couldn't answer" failure, with
        /// the type logged.
        private struct UnreadableSnapshot: Error {
            let typeName: String
        }
    #endif
}

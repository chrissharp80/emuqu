// What runs after a reply has streamed: the coach-voice scrub and background
// fact extraction.

import Foundation
import os

extension AssistantTurnRouter {
    /// Post-stream effects stage of `dispatch()`:
    /// CoachVoiceGuard scrub + optional auto-fact extraction.
    ///
    /// Resolves the live turn position by id.
    /// Only ever invoked for the current stream generation (the caller
    /// `runDispatchedTurn` checks the generation before finishing the stream), so
    /// auto-fact-extraction never re-sends content for a cancelled /
    /// superseded turn. Extraction also needs `completed`, a reply that
    /// completed normally: a stopped, refused or failed reply is not read for
    /// facts.
    func applyPostStreamEffects(turnID: UUID, completed: Bool) {
        guard let assistantIndex = owner.liveTurnIndex(for: turnID),
              !owner.turns[assistantIndex].text.isEmpty else { return }
        scrubForCoachVoice(at: assistantIndex)
        extractFactsInBackground(from: assistantIndex, completed: completed)
    }

    /// FDA copy perimeter: scrub the assistant's accumulated reply
    /// through CoachVoiceGuard. Replaces forbidden phrases (see-a-
    /// doctor framings, danger-zone framings, speculative diagnoses)
    /// with generic deflections before the user sees the message.
    /// Streaming has already painted the raw deltas to the UI, so
    /// we overwrite the final turn text after the stream completes.
    ///
    /// Audit trail: the reason is public for telemetry; the original
    /// sentence stays private (it may carry user-specific physiological
    /// context).
    /// This is the LAST of three passes, not the
    /// only one. `StreamTextBuffer.flush` scrubs each sentence before it
    /// becomes visible and `VoiceConversationController.speak` scrubs every
    /// utterance; this whole-message pass remains for text that never went
    /// through the streaming buffer (a non-streaming provider, a canned turn,
    /// a regenerated message) and as a cheap invariant check. In the normal
    /// streaming case it finds nothing, which is the point.
    private func scrubForCoachVoice(at index: Int) {
        guard CoachVoiceGuard.containsProhibitedLanguage(owner.turns[index].text) else { return }
        let result = CoachVoiceGuard.scrub(owner.turns[index].text)
        guard result.didIntercept else { return }
        owner.turns[index].text = result.scrubbed
        owner.store.save(owner.turns)
        for trigger in result.triggers {
            Self.recordCoachVoiceInterception(reason: trigger.reason)
        }
    }

    /// Audit trail for a perimeter interception.
    ///
    /// The reason is `%{public}` because it names a rule, never user text; the
    /// matched sentence stays out of the log entirely because it carries the
    /// user's physiological context.
    static func recordCoachVoiceInterception(reason: String) {
        os_log(
            "CoachVoiceGuard intercepted: %{public}@",
            log: OSLog(subsystem: "com.flow.recovery", category: "assistant"),
            type: .info,
            reason
        )
    }

    /// Optional: run cross-session memory extraction in the background
    /// after the visible response completes.
    private func extractFactsInBackground(from assistantIndex: Int, completed: Bool) {
        guard owner.factsStore.autoExtractEnabled,
              let exchange = Self.factExtractionExchange(in: owner.turns, at: assistantIndex, completed: completed)
        else { return }
        Task.detached(priority: .background) {
            await self.owner.runAutoFactExtraction(exchange)
        }
    }

    /// The exchange fact extraction reads: the user message and the reply at
    /// `assistantIndex`, with the reply's mark. Nil unless the reply completed
    /// normally and is not marked incomplete, and the turn before it is the
    /// user's message, so a failed or partial reply is never mined for facts.
    /// Nil too when the user's message is one not every provider may see, or
    /// the reply is marked stricter than Apple Health (the street outside a
    /// workout): a fact kept from it rides in every later system prompt. A
    /// reply written with Apple Health data is read only by a provider given
    /// it (`AssistantViewModel.runAutoFactExtraction`).
    static func factExtractionExchange(
        in turns: [ChatTurn],
        at assistantIndex: Int,
        completed: Bool
    ) -> FactExtractionExchange? {
        guard completed, assistantIndex >= 1, assistantIndex < turns.count,
              !turns[assistantIndex].incomplete else { return nil }
        let (userTurn, reply) = (turns[assistantIndex - 1], turns[assistantIndex])
        guard userTurn.role == .user, userTurn.maySendToEveryProvider, !reply.localOnly,
              TurnSensitivity.strictest(reply.sensitivity, .appleHealth) == .appleHealth else { return nil }
        return FactExtractionExchange(userText: userTurn.text, assistantText: reply.text, replySensitivity: reply.sensitivity)
    }

    /// The memory facts `provider` may be given, as a system-prompt block.
    func snapshotUserFacts(for provider: ProviderID) async -> String {
        owner.factsStore.systemPromptBlock(for: provider)
    }
}

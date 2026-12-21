// How a turn's stream ends: a failed stream's turn, and the tear-down that
// drains a send queued while the reply was streaming.

import Combine
import Foundation
import os.log
import SwiftUI

extension AssistantToolRunner {
    /// Resolve the live turn position by id so a
    /// failure removal can't delete the wrong (shifted) turn.
    ///
    /// An empty assistant turn is removed. One that kept text is marked
    /// incomplete (`ChatTurn.incomplete`): the bubble says so, and history
    /// assembly leaves it out of the next request.
    func handleStreamFailure(error: Error, turnID: UUID) {
        owner.errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        if let index = owner.liveTurnIndex(for: turnID), owner.turns[index].role == .assistant {
            if owner.turns[index].text.isEmpty {
                owner.turns.remove(at: index)
            } else {
                owner.turns[index].incomplete = true
            }
        }
        owner.store.save(owner.turns)
    }

    /// Mark a stream as finished. The `generation` arg lets us no-op when
    /// an OLD stream's tear-down arrives after a newer send has already
    /// started — without this guard, the stale tear-down would set
    /// `owner.isStreaming = false` and `owner.streamTask = nil`, dropping the user's
    /// new in-flight request from the view-model's bookkeeping.
    /// Also drains any message that was queued by `send(text:)` while the
    /// stream was in flight, so a follow-up the user typed/spoke during
    /// the previous response doesn't get lost. A `spokenReply` (voice chat) has its confirmation
    /// question count as asked only once voice has spoken it (`AssistantActionConfirmations.markSpoken`).
    func finishStream(generation: Int, spokenReply: Bool) async {
        guard generation == owner.streamGeneration else {
            debugLog("[Assistant] finishStream skipped — stream gen \(generation) is stale (current=\(owner.streamGeneration))")
            return
        }
        owner.isStreaming = false
        owner.streamTask = nil
        owner.streamingTurn = nil
        if owner.actionConfirmations.settleAtReplyEnd(in: &owner.turns, replyQueued: owner.pendingSendOnFinish != nil, spokenReply: spokenReply) { owner.store.save(owner.turns) }

        // Drain queued send. We move it to a local first because dispatch()
        // will bump owner.streamGeneration / reset owner.isStreaming on its own; if it
        // re-enters this same path on failure, we don't want to loop on the
        // same queued message.
        if let pending = owner.pendingSendOnFinish {
            owner.pendingSendOnFinish = nil
            debugLog("[Assistant] draining queued send: \(pending.text.count) chars")
            owner.send(text: pending.text, fromVoice: pending.fromVoice)
        }
    }
}

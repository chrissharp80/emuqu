// Stopping the streaming turn, dismissing the error, and clearing the
// conversation.

import Combine
import Foundation
import os.log
import SwiftUI

@MainActor
extension AssistantViewModel {
    /// Stop the in-flight stream. Any partial assistant text is kept.
    /// Drops the in-flight task reference AND flips `isStreaming` immediately
    /// so the UI re-enables (Send button, text field) the moment the user taps
    /// Stop or Clear — the network stream may take a second to tear down,
    /// which otherwise makes both buttons feel sluggish.
    ///
    /// Also tears down voice TTS if it's mid-utterance. Without this, Stop
    /// cancels the LLM but the synthesizer keeps reading whatever it had
    /// already buffered — the user taps Stop and the AI keeps talking. A
    /// voice reply cut off here reopens the mic (`stopAnyOngoingSpeech`).
    func cancel() {
        cancelStream()
        services.voiceConversationController.stopAnyOngoingSpeech()
    }

    /// `cancel()` without touching voice: for voice's own teardown and
    /// interrupt, which silence the reply themselves.
    func cancelStream() {
        // Bump the generation BEFORE cancelling so the cancelled task's
        // eventual `finishStream` no-ops instead of trampling state for
        // any new send the user kicks off in the meantime.
        streamGeneration += 1
        streamTask?.cancel()
        streamTask = nil
        streamingTurn = nil
        isStreaming = false
        // Drop any queued pending message — user explicitly hit Stop.
        pendingSendOnFinish = nil
        // Drop the Apple dispatcher's strong ref
        // immediately on cancel so a stop-button tap during an Apple
        // turn doesn't leave the registry retained until the next send.
        services.appleToolDispatcher.setRegistry(nil)
    }

    /// Chat-bar dismiss for the error banner. Lets
    /// the user acknowledge a surfaced error (out of credits, 401,
    /// network) without nuking the whole conversation.
    func clearError() {
        errorMessage = nil
    }

    /// Wipe the conversation and start over. Does not affect API keys or settings.
    ///
    /// The streaming turn is stopped first, then the history file, its
    /// set-aside copies and the chat exports are erased. Only when all of them
    /// are gone does the screen clear, along with the summary, the routing
    /// state and the prompt audit (which quotes the chat). Otherwise the
    /// thread stays on screen with an error, so nothing claims a wipe that did
    /// not happen, and Clear can be tried again.
    func clearConversation() {
        cancel()
        factsStore.discardPendingExtractions()
        let historyErased = store.clear()
        let exportsErased = Self.removeChatExports()
        guard historyErased, exportsErased else {
            errorMessage = String(localized: "The conversation couldn't be fully erased. Try again.", bundle: LanguageManager.appBundle)
            return
        }
        resetConversationState()
        services.llmRequestAudit.clear()
        // The summary file went with the history (`ConversationStore.clear`);
        // this is the plain copy an older build left, if it was never moved.
        // UserDefaults writes block on synchronous disk sync — push off main.
        Task.detached(priority: .utility) {
            UserDefaults.standard.removeObject(forKey: Self.summaryKey)
        }
    }

    /// The in-memory side of a cleared conversation: turns, error, held
    /// consent request, summary and its anchor, speech cursors, the
    /// adaptive-routing session (a new conversation is classified afresh), and
    /// the number corrections waiting for the next prompt, which are about
    /// replies in the conversation just cleared.
    private func resetConversationState() {
        turns = []
        errorMessage = nil
        pendingConsentRequest = nil
        heldSpokenRequest = nil
        priorSummaries = ConversationSummaries()
        summarizedThroughTurnIDs = [:]
        speakableTextCursor = [:]
        sessionState.currentTier = .quick
        sessionState.turnCount = 0
        MetricsVerifier.clearCorrections()
    }
}

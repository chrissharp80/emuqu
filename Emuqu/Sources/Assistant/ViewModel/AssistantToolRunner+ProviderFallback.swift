// When the chosen provider fails: the fallback chain that re-runs the turn on
// another provider, and how each attempt settles the reply.

import Combine
import Foundation
import os.log
import SwiftUI

extension AssistantToolRunner {
    /// How a fallback attempt ended. `tryFallbacks` moves on only past
    /// `.failed`, so a chain ends with the first other ending, or with
    /// `.failed` when every fallback failed.
    enum FallbackEnding {
        /// The fallback finished and left text in the turn.
        case answered
        /// The fallback ran a mutating tool and finished with no text. The
        /// reply carries a note saying so (`noteActionWithoutReply`) and the
        /// chain ends: the next fallback would start the turn over and run
        /// that tool again.
        case acted
        /// The user stopped it.
        case stopped
        /// It ended the chain (its safety stop, or a failure after it ran a
        /// mutating tool); the error is shown.
        case blocked
        /// It failed; the next fallback may answer.
        case failed
    }

    /// Before a fallback re-runs the turn, take the failed provider's partial
    /// reply out of the bubble and return it, so the fallback's answer
    /// replaces it instead of following it. The speakable cursor goes back to
    /// the start with the text. Voice cannot unsay what it has already spoken,
    /// but it follows the cursor back, drops any unspoken tail of the
    /// fragment, and speaks the fallback's answer from its first sentence.
    /// Nil when the turn is gone. Does not save.
    private func setAsidePartialText(turnID: UUID) -> String? {
        guard let index = owner.liveTurnIndex(for: turnID) else { return nil }
        let partial = owner.turns[index].text
        owner.turns[index].text = ""
        owner.speakableTextCursor[turnID] = 0
        return partial
    }

    /// Settle the live turn once a fallback has run (`settle`), then save.
    /// Does nothing when the turn is gone.
    private func settleFallback(
        _ ending: FallbackEnding,
        failedPartial: String?,
        provider: AIProvider,
        model: ModelOption,
        turnID: UUID
    ) {
        guard let failedPartial, let index = owner.liveTurnIndex(for: turnID) else { return }
        Self.settle(&owner.turns[index], after: ending, failedPartial: failedPartial, providerID: provider.id, modelID: model.apiID)
        owner.store.save(owner.turns)
    }

    /// The reserved turn once a fallback has run. The failed provider's
    /// partial reply (`failedPartial`) was taken out of it first, so the
    /// bubble shows one answer under the badge of the provider that wrote it.
    ///
    /// - `.answered`, `.acted`: the fallback's answer (or the note saying it
    ///   acted without replying) stays and the badge is re-stamped
    ///   to the fallback. Without that the bubble would show "Apple
    ///   Intelligence" over text Claude wrote.
    /// - `.stopped`: the same when the fallback had shown text; otherwise the
    ///   partial reply comes back.
    /// - `.blocked`, `.failed`: the fallback's own partial text goes and the
    ///   partial reply comes back, under the badge it had.
    static func settle(
        _ turn: inout ChatTurn,
        after ending: FallbackEnding,
        failedPartial: String,
        providerID: ProviderID,
        modelID: String
    ) {
        let fallbackTextStands = switch ending {
        case .answered, .acted: true
        case .stopped: !AssistantViewModel.isEmptyAssistantTurn(turn)
        case .blocked, .failed: false
        }
        if fallbackTextStands {
            turn.providerID = providerID
            turn.modelID = modelID
        } else {
            turn.text = failedPartial
        }
    }

    /// A provider's default model, or its first if none is flagged default.
    private static func defaultModel(of provider: AIProvider) -> ModelOption? {
        provider.availableModels.first(where: { $0.isDefault }) ?? provider.availableModels.first
    }

    /// Build the ordered fallback list for the generic
    /// provider-failure path: a missing API key or credit moves the turn
    /// to the next provider.
    /// Order:
    ///   1. Other configured non-Apple providers (the user paid for
    ///      these too — try them before falling to free)
    ///   2. Apple Intelligence (always last — it's the free fallback,
    ///      and routing to it without user intent is fine here
    ///      because the user already saw their primary fail)
    /// `after` is excluded so we don't re-try the just-failed provider.
    ///
    /// Never falls back to a cloud the user hasn't consented to for PHI — the
    /// generic failure path honours the same per-provider consent gate as the
    /// routed dispatch (send / appleVoiceBypass / midTier /
    /// auto-fact-extraction all do). Apple is consent-exempt, which is why it
    /// is appended as the tail rather than filtered in the loop. A provider
    /// switched off in Settings is skipped as well.
    func orderedFallbackProviders(after primary: AIProvider) -> [(AIProvider, ModelOption)] {
        var result: [(AIProvider, ModelOption)] = []
        for provider in owner.registry.allProviders
            where provider.id != primary.id && provider.id != .apple && provider.isAvailable
                && owner.registry.isEnabled(provider.id)
                && !owner.services.providerConsentTracker.requiresConsent(provider.id) {
            if let model = Self.defaultModel(of: provider) { result.append((provider, model)) }
        }
        if owner.registry.apple.isAvailable, primary.id != .apple,
           let appleModel = Self.defaultModel(of: owner.registry.apple) {
            result.append((owner.registry.apple, appleModel))
        }
        return result
    }

    /// Walk the fallback chain. Returns the first ending other than
    /// `.failed`: an answer, the user's Stop (which aborts the chain), or a
    /// fallback's safety stop, already shown. Each fallback's error is logged
    /// but NOT surfaced to the user; `.failed` means every fallback failed,
    /// and the caller then shows the original error.
    func tryFallbacks(
        _ chain: [(AIProvider, ModelOption)],
        outbound: [ChatTurn],
        tools: [ToolSpec],
        factRegistries: TurnFactRegistries?,
        turnID: UUID,
        voiceMode: Bool
    ) async -> FallbackEnding {
        for (provider, model) in chain {
            let ending = await runFallback(
                provider: provider, model: model, outbound: outbound, tools: tools,
                factRegistries: factRegistries, turnID: turnID, voiceMode: voiceMode
            )
            if ending != .failed { return ending }
        }
        return .failed
    }

    /// One link of the chain.
    ///
    /// The failed provider's partial reply is taken out of the bubble before
    /// the fallback runs (`setAsidePartialText`), so the fallback's answer
    /// replaces it instead of being appended to it, and it is put back when
    /// the fallback leaves nothing in its place (`settle`). On success the
    /// bubble's provider/model badge is re-stamped to the fallback: the badge
    /// is what the user reads in the chat transcript ("• Apple
    /// Intelligence"), and it MUST match where the visible text came from.
    /// A failed fallback never leaves its own partial text behind, and one
    /// that finishes with no text has not answered
    /// (`endingOfFinishedFallback`).
    private func runFallback(
        provider: AIProvider,
        model: ModelOption,
        outbound: [ChatTurn],
        tools: [ToolSpec],
        factRegistries: TurnFactRegistries?,
        turnID: UUID,
        voiceMode: Bool
    ) async -> FallbackEnding {
        let failedPartial = setAsidePartialText(turnID: turnID)
        do {
            let ranAction = try await runFallbackLoop(
                provider: provider, model: model, outbound: outbound, tools: tools,
                factRegistries: factRegistries, turnID: turnID, voiceMode: voiceMode
            )
            let ending = endingOfFinishedFallback(provider: provider, turnID: turnID, ranAction: ranAction)
            settleFallback(ending, failedPartial: failedPartial, provider: provider, model: model, turnID: turnID)
            return ending
        } catch let error where Self.isStop(error) {
            settleFallback(.stopped, failedPartial: failedPartial, provider: provider, model: model, turnID: turnID)
            return .stopped
        } catch {
            let ending = Self.ending(ofFailedFallback: error)
            settleFallback(ending, failedPartial: failedPartial, provider: provider, model: model, turnID: turnID)
            return endFailedFallback(error, ending: ending, provider: provider, turnID: turnID)
        }
    }

    /// The fallback's own run: its system prompt, then the tool loop, which
    /// streams its answer into the reserved turn.
    ///
    /// Every provider gets the turn's tools, Apple included: Apple calls them
    /// through `AppleToolDispatcher`, which holds the turn's registry for the
    /// length of the fallback, as on an Apple turn of its own
    /// (`AssistantTurnRouter.publishAppleDispatcher`). Without them an action
    /// or data request that fell back could not be served, and a model with
    /// no tools can claim it did something it did not.
    ///
    /// Each fallback gets the history re-cut to ITS budget
    /// (`fallbackOutbound`), not the primary's: an Apple primary's 1,200-token
    /// window would otherwise starve a cloud fallback.
    ///
    /// Returns whether the fallback ran a mutating tool (`runToolUseLoop`),
    /// read before the Apple dispatcher is cleared.
    private func runFallbackLoop(
        provider: AIProvider,
        model: ModelOption,
        outbound: [ChatTurn],
        tools: [ToolSpec],
        factRegistries: TurnFactRegistries?,
        turnID: UUID,
        voiceMode: Bool
    ) async throws -> Bool {
        let supportsTools = !tools.isEmpty && factRegistries != nil
        let prompt = await fallbackSystemPrompt(provider: provider, supportsTools: supportsTools, voiceMode: voiceMode, turnID: turnID)
        debugLog("[Assistant] fallback → \(provider.id.rawValue):\(model.apiID)")
        let dispatcher = provider.id == .apple && supportsTools ? owner.services.appleToolDispatcher : nil
        dispatcher?.setRegistry(factRegistries?.registry(for: provider.id))
        defer { dispatcher?.setRegistry(nil) }
        return try await runToolUseLoop(
            provider: provider, model: model,
            outbound: fallbackOutbound(for: provider, turnID: turnID, primaryOutbound: outbound), systemPrompt: prompt,
            tools: supportsTools ? tools : [],
            factRegistries: supportsTools ? factRegistries : nil, turnID: turnID
        )
    }

    /// `.answered` for a fallback whose tool loop finished with text.
    /// `.failed` when it left the reserved turn empty without changing
    /// anything: an empty reply is no answer, so the next fallback may give
    /// one and, if none does, the primary's error is shown over its partial
    /// reply. `.acted` when it left the turn empty after running a mutating
    /// tool (`ranAction`): the reply gets the note, and the chain ends.
    private func endingOfFinishedFallback(provider: AIProvider, turnID: UUID, ranAction: Bool) -> FallbackEnding {
        guard let index = owner.liveTurnIndex(for: turnID),
              AssistantViewModel.isEmptyAssistantTurn(owner.turns[index]) else { return .answered }
        guard ranAction else {
            debugLog("[Assistant] fallback \(provider.id.rawValue) came back empty")
            return .failed
        }
        debugLog("[Assistant] fallback \(provider.id.rawValue) ran an action and came back empty; ending the chain")
        noteActionWithoutReply(turnID: turnID)
        return .acted
    }

    /// A turn that ran a mutating tool and finished with no reply text gets a
    /// short note in place of the reply. The turn is then not dropped as
    /// empty, so the app's confirmation question still shows under it
    /// (`AssistantActionConfirmations.showPending`), and the user learns that
    /// something ran before asking again. Returns whether it wrote the note;
    /// a turn that has text, or is gone, is left alone.
    @discardableResult
    func noteActionWithoutReply(turnID: UUID) -> Bool {
        guard let index = owner.liveTurnIndex(for: turnID),
              AssistantViewModel.isEmptyAssistantTurn(owner.turns[index]) else { return false }
        owner.turns[index].text = String(
            localized: "Flo took an action for this message but didn't write a reply. Check the result before you ask again, so it doesn't run twice.",
            bundle: LanguageManager.appBundle
        )
        owner.speakableTextCursor[turnID] = owner.turns[index].text.count
        owner.store.save(owner.turns)
        return true
    }

    /// `.blocked` for a safety stop (`AIProviderError.isBlockedReply`) and for
    /// a failure after the fallback ran a mutating tool (`PickedModelFailure`,
    /// from `runToolUseLoop`), `.failed` for any other error a fallback threw.
    private static func ending(ofFailedFallback error: Error) -> FallbackEnding {
        if error is PickedModelFailure { return .blocked }
        guard let providerError = error as? AIProviderError, providerError.isBlockedReply else { return .failed }
        return .blocked
    }

    /// A fallback that threw (`ending` is `.blocked` or `.failed`), once its
    /// own partial text has gone and the failed provider's partial reply is
    /// back. A safety stop ends the chain as the primary's would: it is shown
    /// through `handleStreamFailure`, which marks that partial reply
    /// incomplete, so the request is never sent on to the next vendor. A
    /// failure after the fallback ran a mutating tool ends it the same way,
    /// so the next fallback does not run that tool again. Any other failure
    /// is logged, and `.failed` moves on to the next fallback.
    private func endFailedFallback(
        _ error: Error,
        ending: FallbackEnding,
        provider: AIProvider,
        turnID: UUID
    ) -> FallbackEnding {
        guard ending == .blocked else {
            debugLog("[Assistant] fallback \(provider.id.rawValue) also failed: \(error.localizedDescription)")
            return .failed
        }
        debugLog("[Assistant] fallback \(provider.id.rawValue) ended the chain: \(error.localizedDescription)")
        handleStreamFailure(error: error, turnID: turnID)
        return .blocked
    }

    /// The history before the reserved turn, truncated to `provider`'s own
    /// token budget. Falls back to the primary's outbound when the reserved
    /// turn is gone (cleared / regenerated mid-turn), less the turns
    /// `provider` may not see: the primary's was cut for the primary, and an
    /// Apple primary's history can hold replies only Apple may see.
    private func fallbackOutbound(for provider: AIProvider, turnID: UUID, primaryOutbound: [ChatTurn]) -> [ChatTurn] {
        guard let index = owner.liveTurnIndex(for: turnID) else { return primaryOutbound.filter { $0.maySend(to: provider.id) } }
        return AssistantViewModel.truncateForSend(Array(owner.turns[..<index]), provider: provider.id).kept
    }

    /// Each fallback gets its own composed system prompt — Apple
    /// wants compactRender, paid providers want the full tool-use
    /// shape. Match the renderer to the provider.
    ///
    /// `voiceMode` is captured at `dispatch()` entry and threaded in;
    /// `nextSendIsVoice` has been cleared by the time we reach here so reading
    /// it would silently lose the voice-brevity overlay.
    ///
    /// Composed by the main dispatch path's own
    /// `AssistantTurnRouter.composeSystemPromptForTurn`, so the composer's
    /// `UserCorrectionDetector` reads the same recent user messages.
    private func fallbackSystemPrompt(
        provider: AIProvider,
        supportsTools: Bool,
        voiceMode: Bool,
        turnID: UUID
    ) async -> String {
        let contextRendered = await fallbackContextRender(provider: provider, supportsTools: supportsTools, turnID: turnID)
        return await owner.router.composeSystemPromptForTurn(
            for: provider.id, rendered: contextRendered, voiceMode: voiceMode, toolMode: supportsTools
        )
    }

    /// Match the main dispatch path: cloud providers with tools
    /// skip compactRender (tools deliver the data); Apple, tools or
    /// not, gets the rendered dump because it has a tighter context
    /// window and benefits from being pre-briefed. Without this,
    /// a fallback from Apple → cloud pays the compactRender
    /// tax twice (once at the originally-attempted Apple turn,
    /// again on every cloud fallback) AND blows the Anthropic
    /// prompt cache by feeding the dynamic dump into the system
    /// prompt instead of `<live_state>` in the user message.
    ///
    /// A no-tools fallback can be a CLOUD provider; ambient
    /// street-level location goes to the cloud only during an active workout
    /// (disclosure-matched gate, same rule as `renderLiveStateForCloud`).
    /// Apple keeps it: the render never leaves the device there. The reply
    /// in `turnID` is marked with what the render carries that a cloud
    /// provider may not see, as on an Apple turn of its own.
    private func fallbackContextRender(provider: AIProvider, supportsTools: Bool, turnID: UUID) async -> String {
        guard !supportsTools || provider.id == .apple else { return "" }
        let sharing = HealthDataSharing.forProvider(provider.id)
        let ctx = await owner.contextSource.currentContext(sharing: sharing)
        let includesLocation = provider.id == .apple || ctx.liveWorkout != nil
        owner.mark(TurnSensitivity.strictest(ctx.sensitivity(ofRenderIncludingAmbientLocation: includesLocation), sharing.replyMark), onTurn: turnID)
        if provider.id == .apple, supportsTools { owner.services.appleToolDispatcher.analysis = ctx }
        return ctx.compactRender(includeAmbientLocation: includesLocation)
    }
}

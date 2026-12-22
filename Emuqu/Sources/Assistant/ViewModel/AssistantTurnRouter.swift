import Foundation
import os

/// Which model answers a turn, and the machinery that drives its stream.
///
/// Picks a provider — honouring the smart-route tier, tool support and the
/// user's pinned choice — then dispatches the request and walks the stream
/// through its stages to the post-stream effects.
///
/// This file holds the dispatch lifecycle; provider choice is in
/// `+ProviderResolution`, the pre-stream stages in `+DispatchStages`, the
/// error policy in `+StreamErrorPolicy`, and the post-stream effects in
/// `+PostStream`.
///
/// ## Why this is not on `AssistantViewModel`
///
/// The coupling is named rather than assumed: the router holds the view
/// model only as `TurnRouterHost` (`AssistantTurnHosts.swift`), the
/// provider registry, the turn list, the streaming and routing state, the
/// summary and the fact registry it reads. Routing is genuinely part of
/// running a conversation and does not claim otherwise; the protocol is what
/// it may reach.
///
/// A plain strong reference: the view model builds a router on demand
/// (`AssistantViewModel.router`) and never stores it, so no cycle forms.
@MainActor
struct AssistantTurnRouter {
    let owner: any TurnRouterHost
}

extension AssistantTurnRouter {
    /// Keep
    /// the reserved turn's stable id and thread THAT through the
    /// stream, resolving the live index per access. The positional
    /// index is only used as the initial hint; the id is the source
    /// of truth.
    ///
    /// Any prior in-flight stream is cancelled before the reference is
    /// replaced. Without that, rapid sends would leak background tasks that
    /// keep consuming network + tokens after their UI turn is superseded.
    ///
    /// `replyID` is the reply `regenerateLast()` replaces. It is removed only
    /// once the routed provider may take the turn, so a refused regeneration
    /// leaves the conversation as it was. A refused new message takes back
    /// the user turn `send()` appended, so the thread never ends on a
    /// question nothing will answer, and a typed one goes back to the input
    /// bar (`ComposerState.returnedDraft`).
    func dispatch(regenerating replyID: UUID? = nil) {
        let routed = routeTurnAndLogOverride()
        let (provider, voiceMode) = (routed.provider, routed.voiceMode)
        guard owner.registry.canSend(to: provider) else {
            owner.errorMessage = AssistantViewModel.unavailableMessage(for: provider.id, in: owner.registry)
            if replyID == nil, let unsent = withdrawTrailingUserTurn(), !voiceMode {
                owner.composerState.returnedDraft = unsent
            }
            return
        }
        guard consentGateAllowsDispatch(provider: provider, voiceMode: voiceMode, regenerating: replyID) else { return }
        if let replyID, let index = owner.liveTurnIndex(for: replyID) {
            owner.turns.remove(at: index)
            owner.store.save(owner.turns)
        }
        startStream(routed)
    }

    /// Reserves the reply's turn and starts the task that fills it,
    /// cancelling any stream still running.
    private func startStream(_ routed: TurnRoute) {
        let (provider, model, voiceMode) = (routed.provider, routed.model, routed.voiceMode)
        let turnID = reserveAssistantPlaceholderTurn(provider: provider, model: model, tier: routed.tier).id
        owner.isStreaming = true
        owner.errorMessage = nil
        owner.streamGeneration += 1
        let myGeneration = owner.streamGeneration
        owner.streamTask?.cancel()
        owner.streamingTurn = AssistantViewModel.StreamingTurn(turnID: turnID, provider: provider.id)
        owner.streamTask = Task { [weak owner, provider, model] in
            guard let owner else { return }
            await AssistantTurnRouter(owner: owner).runDispatchedTurn(
                provider: provider, model: model, voiceMode: voiceMode,
                turnID: turnID, generation: myGeneration
            )
        }
    }

    /// The body of the dispatch task: pre-flight metrics, context + tools
    /// assembly, system-prompt composition, the stream itself, then the
    /// post-stream effects.
    ///
    /// Post-stream effects must not
    /// run for a superseded generation. If the user tapped Stop
    /// (or a newer send started) the turn we were filling is no
    /// longer current — re-sending its content to a provider
    /// (auto-fact-extraction) after Stop, or nulling a newer
    /// turn's Apple owner.registry, are both wrong. Bail on a stale
    /// generation; `cancel()` already cleared the owner.registry and
    /// the new dispatch owns it now.
    ///
    /// Release the dispatcher's strong reference
    /// to the owner.registry once the Apple-routed turn is done. Without
    /// this, `AppDependencies.current.providers.appleToolDispatcher` retains the owner.registry
    /// across cloud-routed owner.turns and defeats `DataPurgeService`.
    ///
    /// The generation check and the post-stream effects run BEFORE
    /// `finishStream`: finishing drains a message queued during the stream,
    /// and that send's dispatch bumps the generation at once, which would make
    /// this just-completed turn look stale and skip its effects.
    private func runDispatchedTurn(
        provider: AIProvider,
        model: ModelOption,
        voiceMode: Bool,
        turnID: UUID,
        generation: Int
    ) async {
        await refreshPreFlightMetrics()
        let assembled = await assembleContextAndTools(provider: provider, model: model, turnID: turnID)
        let systemPrompt = await composeSystemPromptForTurn(
            for: provider.id, rendered: assembled.rendered, voiceMode: voiceMode, toolMode: !assembled.tools.isEmpty
        )
        let completed = await runStreamWithErrorPolicy(StreamAttempt(
            provider: provider, model: model, outbound: assembled.outbound,
            systemPrompt: systemPrompt, tools: assembled.tools,
            factRegistries: assembled.factRegistries, turnID: turnID, voiceMode: voiceMode
        ))
        let droppedEmptyTurn = dropEmptyAssistantTurn(turnID)
        if owner.streamGeneration == generation {
            if droppedEmptyTurn { reportEmptyReply() }
            finishCurrentTurn(provider: provider, turnID: turnID, completed: completed)
        }
        await owner.tools.finishStream(generation: generation, spokenReply: voiceMode)
    }

    /// A current-generation turn that left no text. When no error explains
    /// it (a failure already set `errorMessage`) and the turn was not
    /// stopped, the reply came back empty: the banner says so, and voice
    /// mode, which speaks its recovery line only when `errorMessage` is
    /// set, tells the user instead of going silent. Grok's empty turns
    /// never get here: `GrokQuirkPolicy` gives them substitute text first.
    private func reportEmptyReply() {
        guard owner.errorMessage == nil, !Task.isCancelled else { return }
        debugLog("[Assistant] turn ended with no reply text and no error", level: .warning)
        owner.errorMessage = String(
            localized: "No answer came back from the AI. Try asking again.",
            bundle: LanguageManager.appBundle
        )
    }

    /// The end of a turn that is still the current generation: release the
    /// Apple dispatcher's registry after an Apple turn, then the post-stream
    /// effects. `completed` is whether the reply completed normally
    /// (`runStreamWithErrorPolicy`).
    private func finishCurrentTurn(provider: AIProvider, turnID: UUID, completed: Bool) {
        if provider.id == .apple { owner.services.appleToolDispatcher.setRegistry(nil) }
        applyPostStreamEffects(turnID: turnID, completed: completed)
    }

    /// Removes the reserved assistant turn when the round ended with no text
    /// (Stop before the first token, a failure before the first token, a
    /// round with neither text nor a tool call). An empty assistant message
    /// in the history is rejected by Anthropic and Gemini on the next send.
    /// Returns true when it removed the turn.
    private func dropEmptyAssistantTurn(_ turnID: UUID) -> Bool {
        guard let index = owner.liveTurnIndex(for: turnID),
              owner.turns[index].role == .assistant,
              owner.turns[index].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        owner.turns.remove(at: index)
        owner.store.save(owner.turns)
        return true
    }
}

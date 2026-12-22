import Foundation

// The checks a reply gets when a round ends with text and no tool call:
// Grok's announce-without-call nudge, a refusal made without a lookup, a
// change claimed that no tool made, and numbers the turn's data doesn't hold.

extension AssistantToolRunner {
    /// A round that ended with text and no tool call: the Grok announce
    /// nudge, else a re-ask when the text refuses data no tool was asked for
    /// (`BlindRefusalPolicy`), else a check that a change it claims was made
    /// (`UnmadeChangeClaim`), else a check of every number it states against
    /// the turn's data (`ReplyNumberGrounding`). Nil lets the turn end. An
    /// answer the app wrote from the records is shown as it is.
    func textOnlyRoundNudge(
        _ round: RoundContext,
        state: inout ToolLoopState,
        buffer: StreamTextBuffer,
        grokQuirks: inout GrokQuirkPolicy
    ) async -> ChatTurn? {
        if round.provider.id == .apple, owner.services.appleToolDispatcher.isAnswerFromRecords(buffer.roundText) {
            buffer.releaseHeldText()
            if let index = owner.liveTurnIndex(for: round.turnID) {
                owner.turns[index].suggestions = owner.services.appleToolDispatcher.recordReply?.suggestions
                // Written from the records or the Help Center, never from the
                // render that holds the location, but the records hold Apple
                // Health data, so only a provider given it may see the reply.
                owner.turns[index].sensitivity = HealthDataSharing.allData.replyMark
            }
            return nil
        }
        if let nudge = grokQuirks.announceWithoutCallNudge(outbound: state.outbound, buffer: buffer) { return nudge }
        if let nudge = blindRefusalNudge(round, state: &state, buffer: buffer) { return nudge }
        if let nudge = unmadeChangeNudge(round, state: &state, buffer: buffer) { return nudge }
        return await ungroundedNumbersNudge(round, state: &state, buffer: buffer)
    }

    /// The re-ask for a refusal made without a lookup (`BlindRefusalPolicy`), once per turn.
    private func blindRefusalNudge(_ round: RoundContext, state: inout ToolLoopState, buffer: StreamTextBuffer) -> ChatTurn? {
        guard !state.reaskedBlindRefusal, owner.liveTurnIndex(for: round.turnID) != nil else { return nil }
        let lookedUp = !state.toolRounds.isEmpty || (round.provider.id == .apple && owner.services.appleToolDispatcher.calledAToolThisAttempt)
        guard let reask = BlindRefusalPolicy.reask(roundText: buffer.roundText, lookedUp: lookedUp) else { return nil }
        state.reaskedBlindRefusal = true
        debugLog("[Assistant] refusal without a lookup; re-asking for the tools that answer")
        buffer.rewindToRoundStart()
        return reask
    }

    /// A reply that claims a change no tool made this turn
    /// (`UnmadeChangeClaim`): a cloud model is re-asked once, so it can make
    /// the change; otherwise, and on Apple, the reply says it wasn't done.
    func unmadeChangeNudge(_ round: RoundContext, state: inout ToolLoopState, buffer: StreamTextBuffer, mayReask: Bool = true) -> ChatTurn? {
        guard owner.liveTurnIndex(for: round.turnID) != nil, UnmadeChangeClaim.claimsAChange(buffer.roundText),
              UnmadeChangeClaim.asksForAChange(state.conversation), !madeAChange(round, state: state) else { return nil }
        debugLog("[Assistant] the reply claims a change no tool made this turn", level: .warning)
        let awaitingYes = owner.actionConfirmations.pending.map { $0.promptTurnID == nil } ?? false
        if mayReask, !awaitingYes, !state.reaskedUnmadeChange, round.provider.id != .apple {
            state.reaskedUnmadeChange = true
            buffer.rewindToRoundStart()
            return UnmadeChangeClaim.unmadeChangeReask
        }
        buffer.replaceUnreleasedText { UnmadeChangeClaim.honestReply(to: $0, awaitingYes: awaitingYes) }
        return nil
    }

    private func madeAChange(_ round: RoundContext, state: ToolLoopState) -> Bool {
        let registry = round.factRegistries?.registry(for: round.provider.id)
        let wrote = state.toolRounds.joined().contains { call in
            let write = registry.flatMap { CompactToolRouter.declaredWrite(toolName: call.toolName, rawArgs: call.inputJSON, in: $0) }
            return UnmadeChangeClaim.didChange(write: write, resultJSON: call.resultJSON)
        }
        if wrote { return true }
        return round.provider.id == .apple && owner.services.appleToolDispatcher.madeAChange
    }

    /// Numbers the reply states that the turn's data doesn't hold
    /// (`ReplyNumberGrounding`), read from the text shown and the text the
    /// buffer holds for this check: re-asked once naming them, when
    /// `mayReask` and the provider has a request to spare
    /// (`AppleBackgroundAllowance`); otherwise the sentences that state them
    /// are cut. Only
    /// then does the held text reach the turn (`releaseHeldText`,
    /// `replaceRoundText`).
    func ungroundedNumbersNudge(
        _ round: RoundContext, state: inout ToolLoopState, buffer: StreamTextBuffer, mayReask: Bool = true
    ) async -> ChatTurn? {
        guard owner.liveTurnIndex(for: round.turnID) != nil else { return nil }
        let replyText = buffer.roundText
        let ungrounded = ReplyNumberGrounding.ungrounded(in: replyText, sources: await groundingSources(round, state: state))
        guard !ungrounded.isEmpty else {
            buffer.releaseHeldText()
            return nil
        }
        debugLog("[Assistant] \(ungrounded.count) number(s) in the reply not found in the turn's data")
        let duringWorkout = owner.services.liveWorkoutBroker.currentSnapshot() != nil
        if mayReask, !state.reaskedUngrounded, AppleBackgroundAllowance.allowsSpareCall(to: round.provider.id, duringWorkout: duringWorkout) {
            state.reaskedUngrounded = true
            buffer.rewindToRoundStart()
            return ReplyGroundingCheck.reask(naming: ungrounded)
        }
        buffer.replaceRoundText(with: ReplyGroundingCheck.removingSentences(stating: ungrounded, from: replyText))
        return nil
    }

    /// The data the model was given this turn (`GroundingSources`): every
    /// tool result, Apple's in-session ones and web searches included; the
    /// live-state block and the prompt's data section, each rendered for this
    /// round's sharing; and the user's own messages. Flo's earlier replies are left out: a
    /// number it made up once is not data the next turn. So is the prompt's
    /// instruction text, whose example numbers would ground a reply that
    /// copied them, and the loop's own re-asks, which name the numbers they
    /// question.
    private func groundingSources(_ round: RoundContext, state: ToolLoopState) async -> GroundingSources {
        let liveState = await owner.contextSource.currentContext(sharing: round.sharing).renderLiveStateForCloud()
        let dataSection = AssistantSystemPrompt.currentDataSection(of: round.systemPrompt)
        let apple = round.provider.id == .apple ? owner.services.appleToolDispatcher.resultsThisAttempt : []
        return GroundingSources(
            toolResults: state.toolRounds.flatMap { $0.map(\.resultJSON) } + apple,
            appData: [liveState] + (dataSection.map { [$0] } ?? []),
            userStated: state.conversation.filter { $0.role == .user }.map(\.text)
        )
    }
}

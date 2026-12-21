// One provider round's streaming text: the publish throttle, the number check
// before text is shown, the speakable cursor and the rewind at a tool call.

import Foundation

/// Round-local streaming text state for `runToolUseLoop`.
/// One instance per provider round:
/// owns the 33 ms publish throttle, the speakable-cursor advance, and
/// the pre-tool-use rewind against the round-start snapshot.
@MainActor
final class StreamTextBuffer {
    private let owner: any AssistantTranscript
    /// Store the reserved turn's stable id, not a positional index
    /// (a positional index corrupts the wrong turn mid-stream). The
    /// live array position is re-resolved at every read/write (see
    /// `currentIndex`) so a stream still in flight after the array
    /// shifted (clear / regenerate / removal) can never write into the
    /// wrong turn.
    private let turnID: UUID

    /// Live array position of the reserved turn, or nil if it's been
    /// removed. Every flush/read goes through this — never a cached Int.
    private var currentIndex: Int? { owner.liveTurnIndex(for: turnID) }

    /// Snapshot the turn's text length at round start. If the model
    /// emits text then decides to call a tool, that pre-tool-use
    /// text was "thinking aloud" against the prompt rule and must
    /// be rewound so voice doesn't speak "based on your data..."
    /// and then call a tool (the streaming glitch).
    let roundStartTextLen: Int

    // Streaming token publish throttle. Provider
    // streams emit tokens at 50–100/sec. Mutating `turns[index].text`
    // per token fires SwiftUI body re-evaluation on every
    // observer of the view model — chat view, input bar,
    // toolbar Menu, error banner. That render storm is what
    // makes the keyboard feel stuck (main run loop saturated).
    //
    // Chunks accumulate in a local buffer and publish at
    // most every 33 ms (~30 Hz). The visible text still
    // updates smoothly to the human eye but the publish rate
    // is 5-10× lower. Pre-tool-use rewind logic still fires
    // against the published text length, so its semantics
    // don't change.
    private var pendingChunks = ""
    private var lastPublishAt = Date.distantPast
    private let publishIntervalMs: Double = 33
    /// How far this round's published text has followed one of the app's
    /// canned safety replies, so a reply split across flushes is still
    /// recognised as the reply (`CoachVoiceGuard.scrub(_:continuing:)`).
    private var safetyCopy = CoachVoiceGuard.SafetyCopyProgress()
    /// The values each published piece's numbers are checked against
    /// (`MetricsVerifier.verifyReply`), or nil for no check.
    private let verifiedState: (@MainActor () -> MetricsVerifier.AppState)?
    /// Corrections made in this round's published text, recorded for the
    /// next prompt only once the round ends with that text still shown
    /// (`commitCorrections`): text the round rewinds was never the reply.
    private var stagedCorrections: [MetricsVerifier.Discrepancy] = []
    /// This round's text from its first sentence that states a number on,
    /// checked by the guard and the metric verifier but kept off the turn:
    /// not shown, saved, copyable or spoken until the turn's grounding check
    /// (`ReplyNumberGrounding`) has passed and `releaseHeldText` adds it.
    /// Everything after that sentence waits behind it, so the reply never
    /// appears out of order. A round that ends any other way drops it.
    private(set) var heldText = ""

    init(owner: any AssistantTranscript, turnID: UUID, verifiedState: (@MainActor () -> MetricsVerifier.AppState)? = nil) {
        self.owner = owner
        self.turnID = turnID
        self.verifiedState = verifiedState
        if let index = owner.liveTurnIndex(for: turnID) {
            self.roundStartTextLen = owner.turns[index].text.count
        } else {
            self.roundStartTextLen = 0
        }
    }

    /// Buffer a streamed text delta and publish through the throttle.
    /// `thisRoundIsEmpty` is the caller's `thisRound.isEmpty` at event
    /// time — pre-tool-use turns skip the cursor advance.
    func append(chunk: String, thisRoundIsEmpty: Bool) {
        pendingChunks.append(chunk)
        flush(thisRoundIsEmpty: thisRoundIsEmpty)
    }

    /// Appends pendingChunks to the live turn, resets the buffer, and
    /// re-runs the speakable-cursor advance check on the just-published
    /// delta. A piece that states a number, and every piece after it, goes
    /// to `heldText` instead, unseen and unsaved until the turn's grounding
    /// check has passed.
    ///
    /// Resolve the live turn by id. If it's been removed
    /// (cleared / regenerated), drop the buffered text rather than appending
    /// it to whatever now occupies a stale index.
    ///
    /// The speakable cursor advances when the just-published batch
    /// contained a sentence-ender. Publishes are batched (per-character
    /// pushes mean 500+ Combine publisher updates per response, each
    /// re-evaluating SwiftUI views observing the chat), so the cursor
    /// advance is batched too. Once this round
    /// has seen a tool_use (thisRound non-empty) the cursor stays put — that
    /// text will be rewound. Text published BEFORE the round's first tool_use
    /// can already have been marked speakable (the model's tool decision is
    /// not known yet); voice may speak it, and `rewindToRoundStart` pulls the
    /// cursor back with the text so the next round is spoken from its start.
    func flush(force: Bool = false, thisRoundIsEmpty: Bool) {
        guard !pendingChunks.isEmpty else { return }
        let elapsedMs = Date().timeIntervalSince(lastPublishAt) * 1000
        guard force || elapsedMs >= publishIntervalMs else { return }
        guard let index = currentIndex else {
            pendingChunks = ""
            return
        }
        guard let publishable = takePublishableText(force: force) else { return }
        guard heldText.isEmpty, !Self.statesANumberToCheck(publishable) else {
            heldText.append(publishable)
            return
        }
        owner.turns[index].text.append(publishable)
        if thisRoundIsEmpty, publishable.contains(where: { CoachVoiceGuard.sentenceTerminators.contains($0) }),
           !holdsTextForTheTurnCheck(owner.turns[index].text) {
            owner.speakableTextCursor[turnID] = owner.turns[index].text.count
        }
        lastPublishAt = Date()
        owner.store.save(owner.turns)
    }

    /// Whether `text` states a number the turn's grounding check would have
    /// to find in the turn's data (`ReplyNumberGrounding`).
    static func statesANumberToCheck(_ text: String) -> Bool {
        !ReplyNumberGrounding.ungrounded(in: text, sources: .none).isEmpty
    }

    /// The round's reply as the checks read it: the text shown since the
    /// round started, then the text held for the grounding check.
    var roundText: String {
        let shown = currentIndex.map { String(owner.turns[$0].text.dropFirst(roundStartTextLen)) } ?? ""
        return shown + heldText
    }

    /// The grounding check passed: the held text joins the turn and is saved.
    func releaseHeldText() {
        defer { heldText = "" }
        guard !heldText.isEmpty, let index = currentIndex else { return }
        owner.turns[index].text.append(heldText)
        owner.store.save(owner.turns)
    }

    /// The round's reply becomes `kept` (the grounding check cut sentences
    /// from `roundText`), shown and saved; nothing stays held.
    func replaceRoundText(with kept: String) {
        heldText = ""
        guard let index = currentIndex else { return }
        owner.turns[index].text = String(owner.turns[index].text.prefix(roundStartTextLen)) + kept
        owner.store.save(owner.turns)
    }

    /// Replaces the round's text from where voice may have got to, so a
    /// lead-in already spoken stays and what follows it is heard whole.
    func replaceUnreleasedText(_ rewrite: (String) -> String) {
        guard let index = currentIndex else { return }
        let text = roundText
        let released = min(max(0, (owner.speakableTextCursor[turnID] ?? 0) - roundStartTextLen), owner.turns[index].text.count - roundStartTextLen, text.count)
        let spoken = String(text.prefix(released))
        let gap = spoken.last.map { $0.isWhitespace ? "" : " " } ?? ""
        replaceRoundText(with: spoken + gap + rewrite(String(text.dropFirst(released))))
    }

    /// Whether the text not yet released to voice states a number, refuses
    /// the user's data or claims a change was made: it waits for the end-of-round checks
    /// (`ReplyNumberGrounding`, `BlindRefusalPolicy`, `UnmadeChangeClaim`) before it may be
    /// spoken, so a number the data doesn't hold, or a refusal the round
    /// then withdraws, is never said aloud.
    private func holdsTextForTheTurnCheck(_ text: String) -> Bool {
        let released = min(max(owner.speakableTextCursor[turnID] ?? 0, roundStartTextLen), text.count)
        let unreleased = String(text.dropFirst(released))
        return Self.statesANumberToCheck(unreleased) || BlindRefusalPolicy.isRefusal(unreleased) || UnmadeChangeClaim.claimsAChange(unreleased)
    }

    /// The FDA output perimeter, applied BEFORE the text becomes visible.
    ///
    /// The guard must not run after the
    /// user has already read the text. `CoachVoiceGuard` can only judge a whole
    /// sentence (its deflections replace the sentence a match sits in), so the
    /// buffer publishes complete sentences and holds the incomplete tail back
    /// until its terminator arrives. On `force` (round end) the tail is
    /// published too, scrubbed.
    ///
    /// The cost of holding a partial sentence is a slightly chunkier reveal;
    /// the cost of not holding it is that "you may have atrial fibrillation"
    /// renders token by token and is replaced only once the stream finishes.
    /// The voice speakable-cursor advances off the same published text, so the
    /// spoken path inherits the same protection.
    ///
    /// Returns nil when there is nothing publishable yet (an incomplete first
    /// sentence), leaving `pendingChunks` intact for the next flush.
    private func takePublishableText(force: Bool) -> String? {
        if force {
            let scrubbed = scrubbing(pendingChunks)
            pendingChunks = ""
            return scrubbed.isEmpty ? nil : scrubbed
        }
        let split = CoachVoiceGuard.splitAtLastSentenceBoundary(pendingChunks)
        guard !split.complete.isEmpty else { return nil }
        pendingChunks = split.tail
        return scrubbing(split.complete)
    }

    /// Scrub, and record any interception so the incident is auditable.
    /// Every published piece goes through the guard, clean ones included, so
    /// `safetyCopy` sees each sentence in order: the app's canned safety
    /// reply passes only as that reply, opening sentence first, however the
    /// flushes cut it.
    ///
    /// The numbers are checked here too, on the same whole sentences, before
    /// they are shown: a corrected value is what the user first reads and
    /// what is saved, so nothing on screen changes after it was read.
    private func scrubbing(_ text: String) -> String {
        let result = CoachVoiceGuard.scrub(text, continuing: &safetyCopy)
        for trigger in result.triggers {
            AssistantTurnRouter.recordCoachVoiceInterception(reason: trigger.reason)
        }
        return numbersVerified(result.scrubbed)
    }

    /// `text` with each number that contradicts the app's values replaced,
    /// the correction staged for the next prompt. The reply already shown is
    /// read with it: a heading published in an earlier piece decides what a
    /// bullet in this one is about. So are the user's messages it answers:
    /// a reply to a question about another night is not checked against
    /// last night (`MetricsVerifier.AppState.answering(replyAt:in:)`).
    private func numbersVerified(_ text: String) -> String {
        guard let state = verifiedState?().answering(replyAt: currentIndex, in: owner.turns) else { return text }
        let shown = (currentIndex.map { owner.turns[$0].text } ?? "") + heldText
        let result = MetricsVerifier.verifyReply(text, after: shown, against: state)
        guard !result.discrepancies.isEmpty else { return text }
        debugLog(MetricsVerifier.formatForLog(result.discrepancies), level: .warning)
        stagedCorrections += result.discrepancies
        return result.correctedText ?? text
    }

    /// The round ended with its text shown: tell the next prompt what was
    /// corrected in it.
    func commitCorrections() {
        MetricsVerifier.recordCorrections(stagedCorrections)
        stagedCorrections = []
    }

    /// Round ended text-only → advance the voice speakable cursor to
    /// the full current text length (see the round-end policy comments
    /// in `applyRoundEndTextPolicy`).
    func advanceSpeakableCursorToCurrentEnd() {
        // Resolve the live turn by id.
        guard let index = currentIndex else { return }
        owner.speakableTextCursor[turnID] = owner.turns[index].text.count
    }

    /// Rewind any text emitted after the round-start snapshot (the
    /// pre-tool-use "thinking aloud" rewind; also reused by the Grok
    /// announce-retry path). The speakable cursor is pulled back to the
    /// round start too, so it never points past the text: otherwise the next
    /// round's text up to the old length would count as speakable before that
    /// round's tool decision, and voice (which tracks what it has spoken)
    /// would skip it.
    func rewindToRoundStart() {
        // The withdrawn text no longer leads into anything published next,
        // and was never the reply, so its corrections are not reported.
        safetyCopy = CoachVoiceGuard.SafetyCopyProgress()
        stagedCorrections.removeAll()
        heldText = ""
        // Resolve the live turn by id.
        guard let index = currentIndex else { return }
        if let cursor = owner.speakableTextCursor[turnID], cursor > roundStartTextLen {
            owner.speakableTextCursor[turnID] = roundStartTextLen
        }
        let current = owner.turns[index].text
        if current.count > roundStartTextLen {
            owner.turns[index].text = String(current.prefix(roundStartTextLen))
            owner.store.save(owner.turns)
        }
    }
}

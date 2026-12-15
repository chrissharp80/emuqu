import Foundation

// Conversation summarization, token-aware truncation, auto-fact extraction and
// the announce-but-don't-call detector. These shape what the model is
// *given*; the tool-use dispatch loop in `AssistantToolRunner+Tools.swift`
// acts on what it returns.

extension AssistantViewModel {
    // MARK: - Conversation summarization

    /// Generates a short summary of the dropped turns, merged with any existing
    /// summary, and stores it as the new `priorSummary`. Called inline before
    /// the actual user message is sent so the next response benefits.
    /// Bounded — never blocks more than ~5 seconds; on failure we keep going
    /// without a summary update. Better to lose a bit of context than block
    /// the user's actual question.
    ///
    /// Only a summary whose stream completed normally is used. One that failed
    /// or timed out (`collect` returns nil) stores nothing and leaves
    /// `summarizedThroughTurnID` where it was, so the next send folds the same
    /// dropped turns in again rather than losing them for good. A completed
    /// but empty summary still marks them handled: the model saw them and
    /// had nothing to keep, and the next send does not stall on them again.
    ///
    /// A cancelled turn (Stop, Clear conversation, Delete All My Data) writes
    /// nothing: its collected text can be a partial summary of a conversation
    /// that no longer exists.
    func updateSummaryWith(
        droppedTurns: [ChatTurn],
        provider: AIProvider,
        model: ModelOption,
        contextRendered _: String
    ) async {
        guard AppleBackgroundAllowance.allowsSpareCall(to: provider.id, duringWorkout: services.liveWorkoutBroker.currentSnapshot() != nil) else {
            debugLog("[Assistant] summary update left for later — Apple's model is kept for questions while it holds the app to a budget")
            return
        }
        let stream = provider.send(
            messages: [ChatTurn(role: .user, text: summarizationPrompt(droppedTurns))],
            model: model,
            contextRendered: "",
            systemPrompt: Self.summarizerSystem
        )
        // Bound at 5 seconds — summarization is best-effort.
        let collected = await Self.collect(stream, timeoutSec: 5)
        guard !Task.isCancelled else { return }
        guard let collected else {
            debugLog("[Assistant] summary update failed — \(droppedTurns.count) dropped turns will be summarised on the next send", level: .warning)
            return
        }
        summarizedThroughTurnID = droppedTurns.last?.id
        storeSummary(collected, droppedCount: droppedTurns.count)
    }

    /// Persist a non-empty summary as the new `priorSummary`; an empty one is
    /// logged and leaves the previous summary in place.
    private func storeSummary(_ collected: String, droppedCount: Int) {
        let trimmed = collected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            debugLog("[Assistant] summary update produced no text — \(droppedCount) dropped turns left out of the summary", level: .warning)
            return
        }
        priorSummary = trimmed
        store.saveSummary(trimmed)
    }

    /// The dropped turns not yet folded into `priorSummary`. `dropped` is
    /// every turn older than the send window, so without this each send past
    /// the budget would re-summarise the same turns.
    func unsummarizedTurns(in dropped: [ChatTurn]) -> [ChatTurn] {
        guard let marker = summarizedThroughTurnID,
              let index = dropped.firstIndex(where: { $0.id == marker }) else { return dropped }
        return Array(dropped[(index + 1)...])
    }

    /// The oldest of `turns` that fit one summarization call on `provider`:
    /// as many as its history budget (`conversationTokenBudget`) holds, and
    /// always at least one, cut to that budget. After a long cloud
    /// conversation, Apple's window is far smaller than the turns that fell
    /// out of it; sent in one call they would overflow it or run past the
    /// timeout on every send, and nothing would ever be folded in. One batch per
    /// send advances `summarizedThroughTurnID`, and the next send takes the
    /// next batch.
    static func summaryBatch(_ turns: [ChatTurn], provider: ProviderID) -> [ChatTurn] {
        let budget = conversationTokenBudget(for: provider)
        var batch: [ChatTurn] = []
        var tokens = 0
        for turn in turns {
            let cost = estimateTokens(turn.text) + 4
            guard batch.isEmpty || tokens + cost <= budget else { break }
            var fitted = turn
            fitted.text = String(turn.text.prefix(budget * 4))
            batch.append(fitted)
            tokens += cost
        }
        return batch
    }

    /// Use a tight system prompt for summarization — don't pull in the data
    /// context.
    private static let summarizerSystem = """
        You compress chat history with a clear pruning bias toward what survives the conversation: bugs, decisions, user preferences, medical / training facts. You DROP transient telemetry (HR, pace, grade, location, weather) since the user has live \
        tools for that. Output the summary text ONLY, no preamble, no markdown.
        """

    /// The compression instruction, with the existing summary and the dropped
    /// turns folded in.
    func summarizationPrompt(_ droppedTurns: [ChatTurn]) -> String {
        let merged = priorSummary.map { "Previous summary:\n\($0)\n\nNew turns to fold in:\n" }
            ?? "Turns to summarize:\n"
        // Filtered again here, not only in `truncateForSend`.
        //
        // Summarisation is a SECOND way a turn's content reaches a provider,
        // and a policy enforced only at the caller is a policy that survives
        // exactly until someone adds a third caller. `truncateForSend` already
        // withholds these from `dropped`; this makes the guarantee local to the
        // function that builds the outbound text.
        //
        // The summary rides in every later system prompt, to whichever
        // provider answers, so it takes only turns every provider may see: a
        // reply only Apple may see (`ChatTurn.sensitivity`) is in Apple's
        // `dropped` and stays out of what Apple writes for the others.
        let droppedText = droppedTurns
            .filter(\.maySendToEveryProvider)
            .map { ($0.role == .user ? "User: " : "Assistant: ") + $0.text }
            .joined(separator: "\n\n")
        return merged + droppedText + "\n\n" + Self.summarizationInstruction
    }

    /// The fixed tail of the summarization prompt — byte-stable across turns.
    private static let summarizationInstruction = """
    Write a single concise paragraph (≤120 words) capturing what the user shared, \
    what they asked about, and what the assistant advised. Plain text only — no \
    headings, no markdown.

    **PRUNING RULES:**
    - DROP stale live telemetry: specific HR values, pace numbers, grade percentages, \
      GPS coordinates, road names, weather readings. The user's app has live tools \
      for those — they're not worth carrying in summary.
    - PRESERVE persistent content: bug reports the user mentioned, feature requests, \
      decisions ("we decided to keep coherence breathing"), preferences ("user dislikes \
      terracotta button color"), open questions, anything the user explicitly said to \
      remember.
    - PRESERVE user-stated medical / training context: injuries, illness, medications, \
      training goals, race dates. These outlive the conversation.
    - Note when the user said "save this as a bug" or "add this feature" — those \
      should be tracked via assistant.artifacts.add (long-term store), but mention \
      them in the summary so the next conversation starts informed.
    """

    // MARK: - Token-aware truncation

    /// Approximate token budget for conversation history per provider.
    /// Reserves headroom for system prompt + data context + response.
    static func conversationTokenBudget(for provider: ProviderID) -> Int {
        switch provider {
        case .apple: 1200 // ~1.2K of history; rest goes to context + response
        case .deepseek: 60000 // 128K window, generous history budget
        case .anthropic, .openai, .gemini, .grok:
            80000 // 200K-2M windows, plenty of room
        }
    }

    /// Drop oldest turns until the remaining bytes fit the provider's token budget.
    /// Returns `(kept, dropped)` so the caller can summarize the dropped tail.
    /// History to send, trimmed to the provider's budget. Always keeps the
    /// most recent turn (the user's pending question).
    ///
    /// Local-only turns are withheld first, so they cannot consume budget and
    /// are never reported as `dropped` — `dropped` feeds summarisation, which
    /// is a second outbound path. See `ChatTurn.localOnly`. So are turns
    /// produced with context `provider` may not see (`ChatTurn.maySend(to:)`):
    /// an Apple reply that quoted the street outside a workout never reaches
    /// a cloud provider, after a provider switch, a routed tier or a fallback
    /// alike. Empty assistant
    /// turns (a stopped or blocked reply) are withheld too: Anthropic and
    /// Gemini reject an empty assistant message. So are incomplete replies
    /// (`ChatTurn.incomplete`, a stream that failed partway): sending one
    /// would tell the model it gave that fragment as its answer. The user
    /// message before it then sits next to the following one; every provider
    /// accepts that (Anthropic merges consecutive user turns), as it already
    /// does around a withheld empty reply.
    static func truncateForSend(
        _ turns: [ChatTurn],
        provider: ProviderID
    ) -> (kept: [ChatTurn], dropped: [ChatTurn]) {
        let budget = conversationTokenBudget(for: provider)

        let turns = turns.filter { $0.maySend(to: provider) && !isEmptyAssistantTurn($0) && !$0.incomplete }
        guard !turns.isEmpty else { return ([], []) }

        // Walk from newest to oldest, accumulating tokens. Stop when we'd exceed.
        var kept: [ChatTurn] = []
        var totalTokens = 0
        for turn in turns.reversed() {
            let cost = estimateTokens(turn.text) + 4 // +4 for role/separator overhead
            if totalTokens + cost > budget, !kept.isEmpty {
                break
            }
            kept.insert(turn, at: 0)
            totalTokens += cost
        }
        let droppedCount = turns.count - kept.count
        let dropped = droppedCount > 0 ? Array(turns.prefix(droppedCount)) : []
        return (kept, dropped)
    }

    /// An assistant turn with no visible text: a reply stopped before its
    /// first token or blocked with no content.
    static func isEmptyAssistantTurn(_ turn: ChatTurn) -> Bool {
        turn.role == .assistant && turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Cheap token estimate. ~4 characters per token is the standard back-of-envelope
    /// for English; close enough for budgeting decisions. Don't use for billing.
    static func estimateTokens(_ text: String) -> Int {
        max(1, text.count / 4)
    }

    // MARK: - Auto-fact extraction

    /// Runs after a response completes when the user has enabled auto-extraction.
    /// Asks the cheapest available model to identify any new persistent facts
    /// about the user from the recent exchange and offers them to the user as
    /// suggestions (`UserFactsStore.suggestions`). Nothing it finds is stored:
    /// a model-supplied write needs the user's confirmation, and a reply can
    /// repeat text a web page planted.
    /// Strict JSON output makes parsing reliable; on parse failure we no-op.
    /// Free on Apple, ~$0.0005/turn on Haiku.
    ///
    /// Defense in depth: extraction re-sends the user's
    /// message content to the provider. The active provider has
    /// necessarily passed the consent gate for the turn itself, but
    /// if consent was revoked mid-session (debug "Forget consent" /
    /// schema bump) this background call must not slip through. It is a
    /// send like any other, so it also checks the gates `send` does: Flo is
    /// on and its notice accepted (`aiIsAllowed`), and the provider can take
    /// a turn and is not switched off (`ProviderRegistry.canSend`).
    ///
    /// A suggestion the user keeps is saved as theirs; one they dismiss, or
    /// leave until the app quits, is never stored.
    func runAutoFactExtraction(userText: String, assistantText: String) async {
        // Prefer Apple (free + private) for extraction; fall back to whatever
        // the user has configured.
        let apple = registry.apple.isAvailable
        let provider: AIProvider = apple ? registry.apple : registry.activeProvider
        let model: ModelOption = apple ? AppleFoundationProvider.model : registry.activeModel
        guard mayExtractFacts(with: provider),
              AppleBackgroundAllowance.allowsSpareCall(to: provider.id, duringWorkout: services.liveWorkoutBroker.currentSnapshot() != nil)
        else { return }
        let epoch = factsStore.extractionEpoch
        let prompt = extractionPrompt(userText: userText, assistantText: assistantText)
        let stream = provider.send(
            messages: [ChatTurn(role: .user, text: prompt)], model: model, contextRendered: "",
            systemPrompt: "You extract structured facts. Output only the requested JSON."
        )
        guard let collected = await Self.collect(stream, timeoutSec: 8),
              let facts = Self.parseExtractedFacts(collected) else { return }
        await MainActor.run { self.suggest(extractedFacts: facts, startedIn: epoch) }
    }

    /// The gates fact extraction passes before it sends anything, each
    /// logged when it stops it: Flo is on, `provider` can take a turn and is
    /// not switched off, and it has data-sharing consent.
    private func mayExtractFacts(with provider: AIProvider) -> Bool {
        guard Self.aiIsAllowed(disclaimerAccepted: hasAcceptedDisclaimer, settings: services.settingsManager.settings), registry.canSend(to: provider) else {
            debugLog("[Assistant] fact extraction skipped — Flo is off or \(provider.id.rawValue) can't take a turn")
            return false
        }
        guard !services.providerConsentTracker.requiresConsent(provider.id) else {
            debugLog("[Assistant] fact extraction skipped — \(provider.id.rawValue) has no data-sharing consent")
            return false
        }
        return true
    }

    /// Offer every candidate that survives the auto-extract shape filter as a
    /// suggestion for the user to keep or dismiss, unless, since the
    /// extraction started, auto-remember was switched off, the memory was
    /// forgotten or the conversation cleared. Nothing is saved here.
    @MainActor
    func suggest(extractedFacts facts: [String], startedIn epoch: Int) {
        guard factsStore.autoExtractEnabled, factsStore.extractionEpoch == epoch else {
            debugLog("[Assistant] extracted facts dropped — memory was cleared or auto-remember changed during the extraction")
            return
        }
        for fact in facts {
            let trimmed = fact.trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.factPassesAutoExtractFilter(trimmed) else { continue }
            factsStore.suggest(trimmed)
        }
    }

    /// The extraction instruction, with the exchange and the already-known
    /// facts inlined so the model can skip repeats.
    private func extractionPrompt(userText: String, assistantText: String) -> String {
        let knownFacts = (factsStore.facts + factsStore.suggestions).map { "- \($0.text)" }.joined(separator: "\n")
        return """
        Look at the user's latest message and the assistant's reply. Identify any NEW persistent \
        facts about the USER that should be remembered across future conversations — things like \
        ongoing health conditions, training goals, life events, preferences for how the assistant \
        should respond. Skip anything already in "Known facts". Skip transient or one-off mentions.

        User message:
        \(userText)

        Assistant reply:
        \(assistantText)

        Known facts (do NOT repeat these):
        \(knownFacts.isEmpty ? "(none)" : knownFacts)

        Output STRICT JSON only. No code fences, no preamble. Format:
        {"facts": ["...", "..."]}
        Use an empty array if nothing new is worth remembering.
        """
    }

    /// Drain a stream's text deltas, giving up after `timeoutSec`. Nil on any
    /// failure (provider error or timeout), which is logged — summarisation
    /// and extraction are best-effort and never surface an error to the user.
    /// The text of a stream that failed partway is never returned, so neither
    /// caller can act on a partial reply.
    static func collect(
        _ stream: AsyncThrowingStream<AIStreamEvent, Error>,
        timeoutSec: UInt64
    ) async -> String? {
        do {
            return try await drainRacingTimeout(stream, timeoutSec: timeoutSec)
        } catch {
            debugLog("[Assistant] background provider call failed or timed out after \(timeoutSec) s: \(error.localizedDescription)", level: .warning)
            return nil
        }
    }

    /// Race the drain against a `timeoutSec` sleep: the first to finish wins
    /// and the other is cancelled. The sleep winning throws
    /// `AIProviderError.cancelled`; a stream error is rethrown.
    private static func drainRacingTimeout(
        _ stream: AsyncThrowingStream<AIStreamEvent, Error>,
        timeoutSec: UInt64
    ) async throws -> String? {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { try await drainTextDeltas(stream) }
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutSec * 1_000_000_000)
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

    /// Parse `{"facts": [...]}`, stripping code fences the model may have
    /// added despite instructions. Nil when the payload isn't that shape.
    private static func parseExtractedFacts(_ collected: String) -> [String]? {
        var s = collected.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") {
            if let firstNewline = s.firstIndex(of: "\n") {
                s = String(s[s.index(after: firstNewline)...])
            }
            if let closeRange = s.range(of: "```", options: .backwards) {
                s = String(s[..<closeRange.lowerBound])
            }
        }
        guard let data = s.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return json["facts"] as? [String]
    }

    /// Auto-extract filter logic.
    /// Drops:
    ///   • Empty / over-long candidates
    ///   • Questions ("Should I…", "How do I…", text ending with `?`) —
    ///     conversational artifacts, not persistent facts about the user
    ///   • App-state observations ("the user opened the app",
    ///     "this conversation", "in this chat", "the model said") — these
    ///     leak the chat surface back into "memory" instead of capturing
    ///     real user facts
    ///   • Self-referential meta-text the extractor sometimes
    ///     hallucinates ("known facts", "facts:")
    /// `UserFactsStore.add` handles case-insensitive duplicate
    /// detection so this filter focuses on shape, not content overlap.
    static func factPassesAutoExtractFilter(_ text: String) -> Bool {
        guard !text.isEmpty, text.count < 240, text.count > 6, !text.hasSuffix("?") else { return false }
        let lower = text.lowercased()
        if questionPrefixes.contains(where: lower.hasPrefix) { return false }
        return !appStateMarkers.contains(where: lower.contains)
    }

    private static let questionPrefixes = [
        "how ", "what ", "why ", "when ", "where ",
        "should i", "can i", "do i ", "is it ", "are you "
    ]

    /// `"the user "` catches third-person speak about the user — the extractor
    /// confusing itself about who it's describing.
    private static let appStateMarkers = [
        "the user ",
        "this conversation",
        "this chat",
        "in this session",
        "the assistant ",
        "the model ",
        "known facts",
        "facts:",
        "the app ",
        "emuqu "
    ]

    // MARK: - Prompt-audit encoders
    //
    // Provider-agnostic serialisers used by the audit
    // hook in `runToolUseLoop`. We deliberately use these instead of
    // each provider's wire-format encoder because the audit's purpose
    // is "what did we ASK?" not "what did the API server receive?".
    // The provider's own transforms (cache markers, `<live_state>`
    // splice, Anthropic block-form) happen below this layer; the
    // audit captures the inputs handed across the boundary.

    // MARK: - Announce-but-don't-call detection

    /// True if the round's text response looks like the model
    /// announced a tool call without actually issuing one. We match
    /// short, prefix-anchored phrases so we don't false-positive on
    /// e.g. "Calling that out as an issue" (longer sentence, different
    /// verb sense). Pattern set tracked against real grok outputs
    /// from a walk session.
    static func looksLikeAnnounceButDidntCall(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed.count < 200 else { return false }
        if strongAnnounceTriggers.contains(where: trimmed.contains) { return true }
        guard trimmed.count <= 48 else { return false }
        return weakAnnounceTriggers.contains(where: trimmed.hasPrefix)
    }

    /// STRONG triggers — unambiguous tool announcements (they name a live tool
    /// or a fetch). If the model said any of these and then didn't call a
    /// tool, it's an announce-without-call regardless of length.
    private static let strongAnnounceTriggers = [
        "calling get_workout_live",
        "calling live snapshot",
        "calling the live snapshot",
        "calling live_snapshot",
        "pulling fresh",
        "pulling the live",
        "pulling a live",
        "getting the live",
        "fetching live",
        "fetching the live"
    ]

    /// WEAK triggers — generic "let me …" openers. These ALSO begin many
    /// perfectly good complete answers ("Let me check your sleep trend — it's
    /// been climbing all week"). They only count as announce-without-call when
    /// the text is essentially JUST the announcement, which is why the caller
    /// guards on a short length: a real answer that merely opens with "let me
    /// check" is never clobbered.
    private static let weakAnnounceTriggers = [
        "let me grab",
        "let me check",
        "let me pull",
        "let me get",
        "i'll call",
        "i'll grab",
        "i'll fetch",
        "i'll pull"
    ]

    /// True if the last user turn looked like a request for live /
    /// current data — the only context in which announce-but-don't-do
    /// is a bug worth retrying for. Stress / personal / casual chat
    /// where the model says "Let me check on that" shouldn't trigger
    /// a forced tool call.
    ///
    /// Multi-word phrases match as substrings; single metric words match
    /// whole words only, so "battle", "space" or "concurrent" do not count.
    static func lastUserAskedForLiveData(_ userText: String) -> Bool {
        let t = userText.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        if liveDataPhrases.contains(where: t.contains) { return true }
        let words = Set(t.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        return !liveDataWords.isDisjoint(with: words)
    }

    private static let liveDataPhrases = [
        "what's my", "whats my", "what is my", "right now", "heart rate",
        "where am i", "what street", "how am i doing", "training load"
    ]

    private static let liveDataWords: Set<String> = [
        "current", "currently", "live", "hr", "tsb", "atl", "ctl", "rmssd", "pace"
    ]

    /// The shapes the prompt-audit bundle serialises to. Local to the audit —
    /// deliberately not the wire types, so a provider-format change can't
    /// silently alter what the audit records.
    private struct AuditMessage: Encodable {
        let role: String
        let text: String
    }

    private struct AuditToolCall: Encodable {
        let name: String
        let arguments: String
        let result: String
    }

    private struct AuditToolRound: Encodable {
        let round: Int
        let calls: [AuditToolCall]
    }

    private struct AuditBundle: Encodable {
        let conversation: [AuditMessage]
        let toolRounds: [AuditToolRound]
    }

    static func auditEncodeMessages(_ outbound: [ChatTurn], toolRounds: [[ToolExchange]]) -> String {
        let bundle = AuditBundle(
            conversation: outbound.map {
                AuditMessage(role: $0.role == .user ? "user" : "assistant", text: $0.text)
            },
            toolRounds: toolRounds.enumerated().map { idx, round in
                AuditToolRound(
                    round: idx + 1,
                    calls: round.map {
                        AuditToolCall(name: $0.toolName, arguments: $0.inputJSON, result: $0.resultJSON)
                    }
                )
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = attempt("assistant.toolBundle.encode", { try encoder.encode(bundle) }),
              let s = String(data: data, encoding: .utf8) else { return "[encode failed]" }
        return s
    }

    static func auditEncodeTools(_ tools: [ToolSpec]) -> String {
        guard !tools.isEmpty else { return "" }
        struct AuditTool: Encodable {
            let name: String
            let description: String
        }
        // Full tool spec is huge; the audit page shows just name +
        // one-line description so the user can answer "which tools
        // did the model have access to?" without scrolling 30 KB.
        let summary = tools.map { spec in
            AuditTool(name: spec.name, description: spec.description)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = attempt("assistant.toolSummary.encode", { try encoder.encode(summary) }), let s = String(data: data, encoding: .utf8) {
            return s
        }
        return "[encode failed]"
    }
}

// MARK: - Stream text buffer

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
        !ReplyNumberGrounding.ungrounded(in: text, sources: []).isEmpty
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

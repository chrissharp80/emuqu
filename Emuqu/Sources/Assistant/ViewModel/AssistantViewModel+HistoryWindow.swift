// The history a provider is given: the turns that fit its token budget, and
// the per-sharing summary of the turns that fell out of it.

import Foundation

extension AssistantViewModel {
    // MARK: - Conversation summarization

    /// Generates a short summary of the dropped turns, merged with the
    /// existing summary for `provider`'s sharing, and stores it as that
    /// sharing's summary (`priorSummaries`). Called inline before
    /// the actual user message is sent so the next response benefits.
    /// Bounded — never blocks more than ~5 seconds; on failure we keep going
    /// without a summary update. Better to lose a bit of context than block
    /// the user's actual question.
    ///
    /// Only a summary whose stream completed normally is used. One that failed
    /// or timed out (`collect` returns nil) stores nothing and leaves the
    /// sharing's `summarizedThroughTurnIDs` where it was, so the next send folds the same
    /// dropped turns in again rather than losing them for good. A completed
    /// but empty summary still marks them handled: the model saw them and
    /// had nothing to keep, and the next send does not stall on them again.
    ///
    /// A cancelled turn (Stop, Clear conversation, Delete All My Data) writes
    /// nothing: its collected text can be a partial summary of a conversation
    /// that no longer exists.
    ///
    /// The new summary carries the strictest mark of the earlier summary and
    /// the turns it folds in (`summaryMark`). Each sharing's summary moves on
    /// by itself, so a provider that may train on what it receives keeps
    /// summarizing its own turns after another provider summarized with Apple
    /// Health, and the reverse.
    func updateSummaryWith(
        droppedTurns: [ChatTurn],
        provider: AIProvider,
        model: ModelOption,
        contextRendered _: String
    ) async {
        let sharing = HealthDataSharing.forProvider(provider.id)
        guard maySummarize(with: provider.id) else { return }
        let stream = provider.send(
            messages: [ChatTurn(role: .user, text: summarizationPrompt(droppedTurns, for: provider.id))],
            model: model,
            contextRendered: "",
            systemPrompt: Self.summarizerSystem
        )
        let collected = await Self.collect(stream, timeout: .conversationSummary)
        guard !Task.isCancelled else { return }
        guard let collected else {
            debugLog("[Assistant] summary update failed — \(droppedTurns.count) dropped turns will be summarised on the next send", level: .warning)
            return
        }
        summarizedThroughTurnIDs[sharing] = droppedTurns.last?.id
        let mark = summaryMark(folding: Self.summarizable(droppedTurns, by: provider.id), into: sharing)
        storeSummary(collected, mark: mark, for: sharing, droppedCount: droppedTurns.count)
    }

    /// The summary text `provider` is given: the one kept for its sharing,
    /// when its mark allows `provider` (`ConversationSummaries.text(for:)`).
    func summaryText(for provider: ProviderID) -> String? {
        priorSummaries.text(for: provider)
    }

    /// Whether `provider` may write the next summary now: Apple's model has a
    /// request to spare, and `provider` may read the summary of its sharing
    /// that it would fold in.
    private func maySummarize(with provider: ProviderID) -> Bool {
        guard AppleBackgroundAllowance.allowsSpareCall(to: provider, duringWorkout: services.liveWorkoutBroker.currentSnapshot() != nil) else {
            debugLog("[Assistant] summary update left for later — Apple's model is kept for questions while it holds the app to a budget")
            return false
        }
        guard priorSummaries[HealthDataSharing.forProvider(provider)]?.maySend(to: provider) != false else {
            debugLog("[Assistant] summary update left for later — \(provider.rawValue) may not read the summary so far")
            return false
        }
        return true
    }

    /// The mark of a summary folding `turns` into `sharing`'s summary: the
    /// strictest of theirs.
    private func summaryMark(folding turns: [ChatTurn], into sharing: HealthDataSharing) -> TurnSensitivity? {
        turns.map(\.sensitivity).reduce(priorSummaries[sharing]?.sensitivity) { TurnSensitivity.strictest($0, $1) }
    }

    /// Persist a non-empty summary as `sharing`'s summary; an empty one is
    /// logged and leaves the previous summary in place.
    private func storeSummary(_ collected: String, mark: TurnSensitivity?, for sharing: HealthDataSharing, droppedCount: Int) {
        let trimmed = collected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            debugLog("[Assistant] summary update produced no text — \(droppedCount) dropped turns left out of the summary", level: .warning)
            return
        }
        priorSummaries[sharing] = ConversationSummary(text: trimmed, sensitivity: mark)
        store.saveSummaries(priorSummaries)
    }

    /// The dropped turns not yet folded into the summary for `provider`'s
    /// sharing. `dropped` is every turn older than the send window, so
    /// without this each send past the budget would re-summarise the same
    /// turns.
    func unsummarizedTurns(in dropped: [ChatTurn], for provider: ProviderID) -> [ChatTurn] {
        guard let marker = summarizedThroughTurnIDs[HealthDataSharing.forProvider(provider)],
              let index = dropped.firstIndex(where: { $0.id == marker }) else { return dropped }
        return Array(dropped[(index + 1)...])
    }

    /// The oldest of `turns` that fit one summarization call on `provider`:
    /// as many as its history budget (`conversationTokenBudget`) holds, and
    /// always at least one, cut to that budget. After a long cloud
    /// conversation, Apple's window is far smaller than the turns that fell
    /// out of it; sent in one call they would overflow it or run past the
    /// timeout on every send, and nothing would ever be folded in. One batch per
    /// send advances `summarizedThroughTurnIDs`, and the next send takes the
    /// next batch.
    static func summaryBatch(_ turns: [ChatTurn], provider: ProviderID) -> [ChatTurn] {
        let budget = conversationTokenBudget(for: provider)
        var batch: [ChatTurn] = []
        var tokens = 0
        for turn in turns {
            let cost = AppleContextCompactor.estimateTokens(turn.text) + 4
            guard batch.isEmpty || tokens + cost <= budget else { break }
            var fitted = turn
            fitted.text = AppleContextCompactor.truncate(turn.text, toTokens: budget, note: "")
            batch.append(fitted)
            tokens += cost
        }
        return batch
    }

    /// Use a tight system prompt for summarization — don't pull in the data
    /// context.
    private static let summarizerSystem = """
        You compress chat history, keeping what lasts beyond the conversation: the user's health and training context, their preferences \
        and the decisions made. You DROP live readings (HR, pace, grade, location, weather), which the app reads fresh. \
        Output the summary text ONLY, no preamble, no markdown.
        """

    /// The compression instruction for `provider`, with the existing summary
    /// for its sharing and the dropped turns it may fold in (`summarizable`).
    func summarizationPrompt(_ droppedTurns: [ChatTurn], for provider: ProviderID) -> String {
        let merged = priorSummaries.text(for: provider).map { "Previous summary:\n\($0)\n\nNew turns to fold in:\n" }
            ?? "Turns to summarize:\n"
        // Filtered again here, not only in `truncateForSend`.
        //
        // Summarisation is a SECOND way a turn's content reaches a provider,
        // and a policy enforced only at the caller is a policy that survives
        // exactly until someone adds a third caller. `truncateForSend` already
        // withholds these from `dropped`; this makes the guarantee local to the
        // function that builds the outbound text.
        //
        // The summary rides in every later system prompt of a provider with
        // this sharing, to whichever its mark allows (`ConversationSummary`),
        // so it takes only the turns `summarizable` keeps: a reply only Apple
        // may see (`ChatTurn.sensitivity`) is in Apple's `dropped` and stays
        // out of what Apple writes for the others.
        let droppedText = Self.summarizable(droppedTurns, by: provider)
            .map { ($0.role == .user ? "User: " : "Assistant: ") + $0.text }
            .joined(separator: "\n\n")
        return merged + droppedText + "\n\n" + Self.summarizationInstruction
    }

    /// The turns of `turns` a summary written by `provider` folds in: those
    /// `provider` may see whose mark is no stricter than Apple Health's, so
    /// the summary can go to every provider with `provider`'s sharing. A
    /// reply only Apple may see (the street outside a workout) stays out.
    static func summarizable(_ turns: [ChatTurn], by provider: ProviderID) -> [ChatTurn] {
        turns.filter { $0.maySend(to: provider) && TurnSensitivity.strictest($0.sensitivity, .appleHealth) == .appleHealth }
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
    - PRESERVE what lasts: how the user likes answers, decisions made, open \
      questions, anything the user explicitly said to remember.
    - PRESERVE user-stated medical / training context: injuries, illness, medications, \
      training goals, race dates. These outlive the conversation.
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
            let cost = AppleContextCompactor.estimateTokens(turn.text) + 4 // +4 for role/separator overhead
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
}

import Foundation
#if canImport(UIKit)
    import UIKit
#endif
#if canImport(FoundationModels)
    import FoundationModels
#endif

/// Verbatim context
/// compaction for Apple Intelligence's 4,096-token window.
///
/// Apple's `LanguageModelSession` enforces a hard 4K-combined-token
/// ceiling (system + transcript + tools + response). Without
/// compaction, a 20-turn voice conversation will hit the wall
/// somewhere around turn 12-15 and the framework throws
/// `.exceededContextWindowSize`. The cloud providers don't have
/// this problem (Anthropic 200K, OpenAI 400K, Gemini 1M).
///
/// **Strategy.** Verbatim deletion of older turns once the
/// transcript approaches 70% of the budget — keep the system
/// prompt, drop the oldest user/assistant pairs in chronological
/// order until we're back under the threshold. CogCanvas
/// (arxiv.org/pdf/2601.00821) reports verbatim
/// compaction beats LLM-summarized compaction 19% → 93% on
/// fact-preservation in coaching dialog. We stay verbatim.
///
/// **Why not LLM-summarize.** Summarization would call Apple
/// Intelligence to compress its own context — which means a
/// recursive call to the very model we're trying to fit context
/// for. Verbatim drop has zero overhead, deterministic behaviour,
/// and preserves quoted preferences ("call me Sam", "I run
/// 50 km/week") that summaries blur.
///
/// **Token estimation.** ASCII text counts at ~4 characters per
/// token; every non-ASCII character counts as a whole token, since
/// Japanese, Korean and Chinese run close to one token per character
/// and other scripts sit between the two. Both lean high, the safe
/// direction for a hard window.
///
/// Not `@MainActor` because the AppleFoundation
/// provider's stream task runs off-actor. Methods are pure
/// (string math + array transforms), no shared state, so
/// nonisolated access is safe.
enum AppleContextCompactor {
    /// The smallest window a supported device has (iOS 26's model): the
    /// floor every budget test plans against, and the window where no model
    /// can report one.
    static let minimumWindow: Int = 4096

    /// The window of the model on this device, which every budget here is
    /// planned against, as the model reports it
    /// (`SystemLanguageModel.contextSize`, from iOS 26: 8,192 where measured
    /// on iOS 27). Never below `minimumWindow`, so a model that reports
    /// nothing usable is planned as the smallest one.
    static let deviceWindow: Int = {
        #if canImport(FoundationModels)
            if #available(iOS 26, *) { return max(minimumWindow, SystemLanguageModel.default.contextSize) }
        #endif
        return minimumWindow
    }()

    /// Trip the compaction at 70% of the window. Leaves 30%
    /// headroom for the response generation itself plus tools
    /// schema (when tool wiring is enabled).
    static let compactionThreshold: Double = 0.70

    /// Estimate token count for a string. Conservative
    /// (over-estimates) to avoid edge-case overruns: ASCII is charged
    /// chars / 4 × 1.05, and every non-ASCII scalar a whole token.
    static func estimateTokens(_ text: String) -> Int {
        var ascii = 0
        var nonASCII = 0
        for scalar in text.unicodeScalars {
            if scalar.isASCII { ascii += 1 } else { nonASCII += 1 }
        }
        // English is ~4 chars per token on average. Multiply by
        // 1.05 to over-estimate by 5% (safe direction).
        // Each step annotated: as one expression the literal-heavy Double
        // arithmetic inside `Int(ceil(...))` cost 143 ms to type-check.
        let charsPerToken: Double = 4.0
        let overEstimate: Double = 1.05
        let asciiEstimate: Double = Double(ascii) / charsPerToken * overEstimate
        return Int(ceil(asciiEstimate)) + nonASCII
    }

    /// Tokens charged for each transcript entry's role marker on top of its
    /// text: a turn, a prompt, a reply or a tool call.
    static let entryOverhead = 8

    /// Compact a transcript by dropping the oldest turns until the estimated
    /// token count is under the threshold. The newest turn (the question
    /// being answered) always stays, and a kept transcript never opens with
    /// an assistant reply whose question was dropped, so what goes is whole
    /// exchanges. Returns the trimmed transcript + a flag indicating whether
    /// any turn was dropped.
    ///
    /// `systemPromptTokens` is the size of the static prefix that
    /// can't be trimmed: what the caller passes, which for
    /// `AppleFoundationProvider` is the `instructions:` text plus the tool
    /// descriptions. The remaining budget for the transcript is
    /// `window * compactionThreshold − systemPromptTokens`.
    ///
    /// A non-positive budget means the system prompt alone exceeds the
    /// threshold — the caller is in trouble regardless, so we return an empty
    /// transcript apart from the latest turn, which at least has room.
    static func compact(
        _ messages: [ChatTurn],
        systemPromptTokens: Int,
        window: Int = deviceWindow
    ) -> (compacted: [ChatTurn], didCompact: Bool) {
        let budget = Int(Double(window) * compactionThreshold) - systemPromptTokens
        guard budget > 0 else {
            let latest = Array(messages.suffix(1))
            return (latest, latest.count < messages.count)
        }
        let (fitting, used) = newestTurnsFitting(messages, budget: budget)
        let keep = droppingOrphanReply(fitting, from: messages)
        let didCompact = keep.count < messages.count
        if didCompact {
            let dropped = messages.count - keep.count
            debugLog("[AppleCompactor] dropped \(dropped) oldest turns (kept \(keep.count), \(used)/\(budget) tokens used)")
        }
        return (keep, didCompact)
    }

    /// Walk newest → oldest, including each turn until the budget is
    /// exhausted. The most recent turn is always included — the model needs
    /// the question it's answering.
    private static func newestTurnsFitting(
        _ messages: [ChatTurn],
        budget: Int
    ) -> (keep: [ChatTurn], used: Int) {
        var keep: [ChatTurn] = []
        var used = 0
        for turn in messages.reversed() {
            let cost = estimateTokens(turn.text) + entryOverhead
            if used + cost > budget, !keep.isEmpty { break }
            keep.insert(turn, at: 0)
            used += cost
        }
        return (keep, used)
    }

    /// When turns were dropped and the oldest kept one is an assistant reply,
    /// its question is gone: drop the reply too. The newest turn always stays.
    private static func droppingOrphanReply(_ keep: [ChatTurn], from messages: [ChatTurn]) -> [ChatTurn] {
        guard keep.count < messages.count, keep.count > 1, keep.first?.role == .assistant else { return keep }
        return Array(keep.dropFirst())
    }

    /// Convenience: compact + return prompt-ready transcript for
    /// `AppleFoundationProvider.buildPrompt(from:)`. Pure function
    /// — caller is responsible for the actual session call.
    static func compactedPromptInput(
        messages: [ChatTurn],
        systemPromptTokens: Int,
        window: Int = deviceWindow
    ) -> [ChatTurn] {
        compact(messages, systemPromptTokens: systemPromptTokens, window: window).compacted
    }
}

// MARK: - Turn budget

/// What Apple's window holds besides the instructions and the transcript:
/// the tools' descriptions, the results the model reads back from them, and
/// the reply. Tool results arrive mid-generation, after the compactor has
/// sized the transcript, so they get an allowance of their own here. Without
/// one, two tool results on a fresh session took a built-in suggestion chip
/// to 4,091 of 4,096 tokens and the turn failed.
extension AppleContextCompactor {
    /// One pass at a turn. A context overflow on `.full` is retried once as
    /// `.trimmed`: a fresh session, only the latest question, fewer tools,
    /// shorter tool results and capped instructions.
    enum Attempt: Equatable {
        case full
        case trimmed

        /// Tokens the tool descriptions may take.
        var toolTokenBudget: Int { self == .full ? 1024 : 512 }

        /// Most one tool result may take.
        var toolOutputCap: Int { self == .full ? 600 : 250 }

        /// Most the instructions may take, before the device's window cuts
        /// them further (`instructionRoom`). The data section sits at their
        /// end, so a cut drops the oldest data and keeps the rules.
        var instructionTokenCap: Int { self == .full ? Int.max : 1800 }

        /// Whether earlier turns go with the question.
        var keepsHistory: Bool { self == .full }

        /// The attempt to make after this one overflows the window, if any.
        var afterOverflow: Attempt? { self == .full ? .trimmed : nil }
    }

    /// Tokens kept free for the reply, and the most a reply may take: the
    /// provider passes it to Apple as `maximumResponseTokens`.
    static let responseReserve = 512

    /// Most the instructions of `attempt` may take so the turn fits
    /// `window`: what is left after the tool descriptions, the question, the
    /// least a tool result is given (`minToolOutputTokens`), the reply and
    /// the estimate margin, and never more than the attempt's own cap.
    static func instructionRoom(
        for attempt: Attempt, toolTokens: Int, questionTokens: Int, window: Int = deviceWindow
    ) -> Int {
        let left = window - toolTokens - questionTokens - entryOverhead - minToolOutputTokens - responseReserve - estimateMargin
        return min(attempt.instructionTokenCap, max(0, left))
    }

    /// Headroom for the estimate running low: numbers and JSON tokenize
    /// denser than the four characters per token it assumes.
    static let estimateMargin = 300

    /// Least a tool result is given, so a call always returns something the
    /// model can read.
    static let minToolOutputTokens = 60

    /// Appended to a tool result that was cut to fit.
    static let toolOutputCutNote = " …[cut to fit the on-device model; answer from what is shown]"

    /// Appended to instructions that were cut to fit.
    static let instructionsCutNote = "\n…[older data cut to fit the on-device model]"

    /// Estimated tokens of a transcript, with the per-turn role overhead the
    /// compactor charges.
    static func transcriptTokens(_ messages: [ChatTurn]) -> Int {
        messages.reduce(0) { $0 + estimateTokens($1.text) + entryOverhead }
    }

    /// Tokens all tool results in one turn may take together: what the window
    /// has left after the fixed prefix, the transcript, the reply and the
    /// estimate margin, and never less than `minToolOutputTokens`.
    static func toolOutputBudget(fixedTokens: Int, transcriptTokens: Int, window: Int = deviceWindow) -> Int {
        let left = window - fixedTokens - transcriptTokens - responseReserve - estimateMargin
        return max(minToolOutputTokens, left)
    }

    /// `text` cut to at most `maxTokens` estimated tokens, `note` included,
    /// or unchanged when it already fits.
    static func truncate(_ text: String, toTokens maxTokens: Int, note: String) -> String {
        guard estimateTokens(text) > maxTokens else { return text }
        let room = max(0, maxTokens - estimateTokens(note))
        return prefix(of: text, fittingTokens: room) + note
    }

    /// The longest prefix whose estimate stays within `tokens`. Charges each
    /// character as `estimateTokens` does, one token short of the limit to
    /// absorb its rounding up.
    private static func prefix(of text: String, fittingTokens tokens: Int) -> String {
        let limit = Double(tokens - 1)
        var cost = 0.0
        var end = text.startIndex
        for index in text.indices {
            let charCost = text[index].unicodeScalars.reduce(0.0) { $0 + ($1.isASCII ? 1.05 / 4.0 : 1.0) }
            if cost + charCost > limit { break }
            cost += charCost
            end = text.index(after: index)
        }
        return String(text[..<end])
    }

    /// What the tool results of one turn have left to spend.
    struct ToolOutputAllowance: Equatable {
        private(set) var remaining: Int
        let perCallCap: Int
        /// Tokens the tool calls and results of this attempt took, which stay
        /// in the session's transcript after the turn.
        private(set) var spent = 0

        /// The allowance before a provider has sized the turn.
        static let unsized = ToolOutputAllowance(
            remaining: AppleContextCompactor.minimumWindow / 4,
            perCallCap: Attempt.full.toolOutputCap
        )

        /// Read back to the model once the allowance is spent, stamped `asOf`.
        static func spentNote(asOf: Date) -> String {
            FactValue.missing(
                reason: .rateLimited,
                detail: "no room left for more tool results this turn — answer with what you have"
            ).toToolResultJSON(asOf: asOf)
        }

        init(remaining: Int, perCallCap: Int) {
            self.remaining = remaining
            self.perCallCap = perCallCap
        }

        /// The result as the model will read it: cut to the per-call cap and
        /// to what is left, then charged. Past the end of the allowance, a
        /// short note in its place.
        mutating func admit(_ output: String, asOf: Date) -> String {
            guard remaining >= AppleContextCompactor.minToolOutputTokens else {
                let note = Self.spentNote(asOf: asOf)
                charge(note)
                return note
            }
            let overhead = AppleContextCompactor.entryOverhead
            let capped = AppleContextCompactor.truncate(
                output, toTokens: min(perCallCap, remaining - overhead), note: AppleContextCompactor.toolOutputCutNote
            )
            // The result sits in the transcript under its own role marker,
            // like every entry `charge` counts.
            spend(AppleContextCompactor.estimateTokens(capped) + overhead)
            return capped
        }

        /// Charges a tool call the model made, or a result returned without
        /// passing through `admit`: its text plus a role marker.
        mutating func charge(_ text: String) {
            spend(AppleContextCompactor.estimateTokens(text) + AppleContextCompactor.entryOverhead)
        }

        private mutating func spend(_ tokens: Int) {
            remaining -= tokens
            spent += tokens
        }
    }
}

// MARK: - Session ledger

/// A reused `LanguageModelSession` keeps every earlier prompt, tool call, tool
/// result and reply, so a follow-up sent to it competes with all of them for
/// the 4K window. The provider keeps one ledger per cached session and sends a
/// follow-up to it only while the window still has room for the new prompt,
/// one full tool result, the reply and the estimate margin. Otherwise it
/// starts a fresh session primed with the compacted transcript.
extension AppleContextCompactor {
    struct SessionLedger: Equatable {
        /// Estimated tokens the session holds.
        private(set) var usedTokens: Int
        /// The window the session has.
        let window: Int

        /// A new session holding only its instructions and tool descriptions.
        init(prefixTokens: Int, window: Int = AppleContextCompactor.deviceWindow) {
            usedTokens = prefixTokens
            self.window = window
        }

        /// Charges one finished turn: the prompt, the tool calls and results
        /// the model read, and the reply.
        mutating func charge(promptTokens: Int, toolTokens: Int, replyTokens: Int) {
            usedTokens += promptTokens + toolTokens + replyTokens + 2 * AppleContextCompactor.entryOverhead
        }

        /// What the tool calls and results of a follow-up sent to this
        /// session may take, or nil when the follow-up would not leave room
        /// for one full tool result (`perCallCap`) and the reply, and the
        /// session has to be replaced.
        func followUpToolBudget(promptTokens: Int, perCallCap: Int) -> Int? {
            let left = window - usedTokens
                - promptTokens - 2 * AppleContextCompactor.entryOverhead
                - AppleContextCompactor.responseReserve - AppleContextCompactor.estimateMargin
            return left >= perCallCap ? left : nil
        }
    }
}

// MARK: - Background allowance

/// Apple's on-device model holds an app that is not on screen to a budget of
/// requests (`LanguageModelError.rateLimited`); on screen it has none. Voice
/// chats on walks ran out on their eighth request while the app's spare calls
/// still ran, so it was not reported as in the background; a live workout
/// counts as held too: the phone is in a pocket and may lock mid-answer. While held, calls nobody is waiting on
/// (a summary of older turns, fact suggestions, a re-ask, a rewording of the
/// app's own answer) are skipped, so the requests there are go to the
/// user's questions, and replies come whole (`respond`), not streamed.
@MainActor
enum AppleBackgroundAllowance {
    /// Whether the app is on screen and active. Tests replace it.
    static var appIsOnScreen: () -> Bool = {
        #if canImport(UIKit)
            UIApplication.shared.applicationState == .active
        #else
            true
        #endif
    }

    /// Whether Apple may hold the app to its request budget now.
    static func isBudgeted(duringWorkout: Bool) -> Bool {
        duringWorkout || !appIsOnScreen()
    }

    /// Whether a call nobody is waiting on may go to `provider` now.
    static func allowsSpareCall(to provider: ProviderID, duringWorkout: Bool) -> Bool {
        provider != .apple || !isBudgeted(duringWorkout: duringWorkout)
    }

    /// The app's state, for the log: what Apple's budget depends on.
    static var stateForLog: String {
        #if canImport(UIKit)
            switch UIApplication.shared.applicationState {
            case .active: "active"
            case .inactive: "inactive"
            case .background: "background"
            @unknown default: "unknown"
            }
        #else
            "active"
        #endif
    }
}

// MARK: - Prefix token counts

/// Counts the tokens of a turn's fixed prefix (instructions, tool
/// descriptions, question): with the device model's own count
/// (`SystemLanguageModel.tokenCount(for:)`, iOS 26.4+) where it answers, else
/// the estimate (`AppleContextCompactor.estimateTokens`). A count that throws
/// is logged and the estimate used.
struct PrefixTokenCounter: Sendable {
    let countText: @Sendable (String) async throws -> Int
    let countTools: @Sendable ([ToolSpec]) async throws -> Int

    /// Estimates only: for devices without the model's count.
    static let estimating = PrefixTokenCounter(
        countText: { AppleContextCompactor.estimateTokens($0) },
        countTools: { $0.reduce(0) { $0 + AppleToolCatalog.estimatedTokens(for: $1) } }
    )

    /// Tokens of `text`, the prompt part named `part` in the log.
    func tokens(of text: String, part: String) async -> Int {
        do {
            return try await countText(text)
        } catch {
            debugLog("[AppleCompactor] tokenCount failed for \(part): \(error.localizedDescription) — using estimate", level: .warning)
            return AppleContextCompactor.estimateTokens(text)
        }
    }

    /// Tokens of the descriptions of `tools`; `estimate` when the count
    /// throws. No tools take none.
    func tokens(of tools: [ToolSpec], estimate: Int) async -> Int {
        guard !tools.isEmpty else { return 0 }
        do {
            return try await countTools(tools)
        } catch {
            debugLog("[AppleCompactor] tokenCount failed for tools: \(error.localizedDescription) — using estimate", level: .warning)
            return estimate
        }
    }
}

//
//  AppleContextBudgetTests.swift
//  EmuquTests
//
//  Apple Intelligence has a 4,096-token window that holds the instructions,
//  the tool descriptions, the transcript, every tool result the model reads
//  back mid-generation, and the reply. Uncapped tool results overflow it,
//  and the built-in suggestion chips fail with `exceededContextWindowSize`.
//  These tests pin the budget that stops that, and the error policy that
//  decides what happens when Apple still fails.
//

@testable import Emuqu
import XCTest

final class AppleContextBudgetTests: XCTestCase {
    private typealias Compactor = AppleContextCompactor

    // MARK: - Truncation

    func testTextThatFitsIsReturnedUnchanged() {
        let text = #"{"value":42,"confidence":"high"}"#
        XCTAssertEqual(Compactor.truncate(text, toTokens: 100, note: Compactor.toolOutputCutNote), text)
    }

    /// A cut result never exceeds the limit, note included, and says it was cut.
    func testCutTextStaysWithinTheLimitAndCarriesTheNote() {
        let long = String(repeating: #"{"date":"2026-10-01","rmssd":41.2},"#, count: 400)
        for limit in [60, 250, 600] {
            let cut = Compactor.truncate(long, toTokens: limit, note: Compactor.toolOutputCutNote)
            XCTAssertLessThanOrEqual(Compactor.estimateTokens(cut), limit, "limit \(limit)")
            XCTAssertTrue(cut.hasSuffix(Compactor.toolOutputCutNote))
            XCTAssertTrue(long.hasPrefix(String(cut.dropLast(Compactor.toolOutputCutNote.count))))
        }
    }

    /// Non-ASCII text counts a token per character, so the cut has to honour
    /// that too.
    func testCutHonoursNonASCIICost() {
        let japanese = String(repeating: "睡眠の質は良好です。", count: 200)
        let cut = Compactor.truncate(japanese, toTokens: 120, note: Compactor.toolOutputCutNote)
        XCTAssertLessThanOrEqual(Compactor.estimateTokens(cut), 120)
    }

    // MARK: - Turn budget

    /// Tool results get what the window has left after the fixed prefix, the
    /// transcript, the reply's reserve and the estimate margin.
    func testToolOutputBudgetIsWhatTheWindowHasLeft() {
        let budget = Compactor.toolOutputBudget(fixedTokens: 1500, transcriptTokens: 400, window: Compactor.contextWindow)
        let expected = Compactor.contextWindow - 1500 - 400 - Compactor.responseReserve - Compactor.estimateMargin
        XCTAssertEqual(budget, expected)
        XCTAssertLessThanOrEqual(
            1500 + 400 + budget + Compactor.responseReserve, Compactor.contextWindow,
            "Prefix, transcript, tool results and the reply must fit the window together"
        )
    }

    /// An overfull prefix still leaves a floor, so a tool call returns
    /// something readable rather than nothing.
    func testToolOutputBudgetNeverDropsBelowTheFloor() {
        XCTAssertEqual(
            Compactor.toolOutputBudget(fixedTokens: 4000, transcriptTokens: 900, window: Compactor.contextWindow),
            Compactor.minToolOutputTokens
        )
    }

    /// The compactor's transcript allowance plus the tool-result budget plus
    /// the reply reserve fit the window for any fixed prefix the compactor
    /// accepts.
    func testCompactedTranscriptLeavesRoomForToolResultsAndTheReply() {
        let turns = (0 ..< 60).map { index in
            ChatTurn(role: index.isMultiple(of: 2) ? .user : .assistant,
                     text: String(repeating: "Recovery was steady and sleep was long. ", count: 8))
        }
        for fixed in [800, 1400, 2000] {
            let kept = Compactor.compactedPromptInput(messages: turns, systemPromptTokens: fixed, window: Compactor.contextWindow)
            let transcript = Compactor.transcriptTokens(kept)
            let tools = Compactor.toolOutputBudget(fixedTokens: fixed, transcriptTokens: transcript, window: Compactor.contextWindow)
            XCTAssertLessThanOrEqual(fixed + transcript + tools + Compactor.responseReserve, Compactor.contextWindow,
                                     "fixed \(fixed)")
        }
    }

    // MARK: - Allowance

    /// Each result is capped per call and charged; once the allowance is
    /// spent the model is told to answer with what it has.
    func testAllowanceCapsEachResultAndRunsOut() {
        var allowance = Compactor.ToolOutputAllowance(remaining: 700, perCallCap: 400)
        let asOf = Date()
        let big = String(repeating: "x", count: 10000)

        let first = allowance.admit(big, asOf: asOf)
        XCTAssertLessThanOrEqual(Compactor.estimateTokens(first), 400)
        let second = allowance.admit(big, asOf: asOf)
        XCTAssertLessThanOrEqual(Compactor.estimateTokens(first) + Compactor.estimateTokens(second), 700)
        XCTAssertLessThan(allowance.remaining, Compactor.minToolOutputTokens)
        XCTAssertEqual(allowance.admit(big, asOf: asOf), Compactor.ToolOutputAllowance.spentNote(asOf: asOf))
    }

    /// A small result passes through whole and costs its text plus the role
    /// marker it sits under in the transcript.
    func testSmallResultPassesThroughWhole() {
        var allowance = Compactor.ToolOutputAllowance(remaining: 500, perCallCap: 300)
        let asOf = Date()
        let small = #"{"value":63,"confidence":"high"}"#
        XCTAssertEqual(allowance.admit(small, asOf: asOf), small)
        // 32 ASCII chars × 1.05 / 4 = 8.4 → 9 tokens, + 8 role marker:
        // 500 − 9 − 8 = 483.
        XCTAssertEqual(allowance.remaining, 483)
    }

    /// The tool calls and results an attempt took are counted, including the
    /// call text and the note read back once the allowance is spent, so a
    /// reused session's ledger can charge them.
    func testAllowanceCountsWhatTheTurnSpent() {
        var allowance = Compactor.ToolOutputAllowance(remaining: 300, perCallCap: 250)
        let asOf = Date()
        let call = #"sleep.last_night{"metric":"duration"}"#
        allowance.charge(call)
        let result = allowance.admit(String(repeating: "y", count: 4000), asOf: asOf)
        let spentNote = allowance.admit("more", asOf: asOf)
        // Call: 37 ASCII chars × 1.05 / 4 = 9.7 → 10 tokens, + 8 = 18; 282 left.
        // Result: capped at min(250, 282 − 8) = 250, cut to 249 tokens, + 8 = 257;
        // 25 left, under the 60-token floor, so "more" gets the spent note.
        // The note carries a timestamp, so its own size is measured.
        let expected = 18 + 257 + Compactor.estimateTokens(spentNote) + 8
        XCTAssertEqual(Compactor.estimateTokens(result), 249)
        XCTAssertEqual(spentNote, Compactor.ToolOutputAllowance.spentNote(asOf: asOf))
        XCTAssertEqual(allowance.spent, expected)
    }

    // MARK: - Session ledger

    /// A new session has room for a follow-up: only its prefix is held.
    func testFreshLedgerLeavesTheFollowUpWhatTheWindowHasLeft() {
        let ledger = Compactor.SessionLedger(prefixTokens: 1500, window: Compactor.contextWindow)
        let budget = ledger.followUpToolBudget(promptTokens: 40, perCallCap: 600)
        // 4096 window − 1500 prefix − 40 prompt − 2 × 8 role markers
        // − 512 reply reserve − 300 estimate margin = 1728.
        XCTAssertEqual(budget, 1728)
    }

    /// Follow-ups on a reused session with full-size tool results: every turn
    /// the ledger lets through fits the window together with everything the
    /// session already holds, and within a few turns it asks for a fresh
    /// session instead of overflowing. The old budget assumed a fresh session
    /// on every turn and overflowed by the third.
    func testReusedSessionRollsOverBeforeItWouldOverflow() {
        var ledger = Compactor.SessionLedger(prefixTokens: 1800, window: Compactor.contextWindow)
        let cap = Compactor.Attempt.full.toolOutputCap
        var reusedTurns = 0
        while reusedTurns < 10, let budget = ledger.followUpToolBudget(promptTokens: 40, perCallCap: cap) {
            XCTAssertGreaterThanOrEqual(budget, cap)
            let held = ledger.usedTokens + 40 + 2 * Compactor.entryOverhead
            XCTAssertLessThanOrEqual(held + budget + Compactor.responseReserve, Compactor.contextWindow,
                                     "turn \(reusedTurns + 1)")
            ledger.charge(promptTokens: 40, toolTokens: min(budget, cap + 20), replyTokens: Compactor.responseReserve)
            reusedTurns += 1
        }
        XCTAssertEqual(reusedTurns, 1, "1,800 held + one ~1,200-token turn leaves no room for another full tool result")
    }

    /// A session too full for one full tool result is replaced, and a short
    /// exchange keeps the session in use.
    func testRolloverDecisionFollowsWhatTheSessionHolds() {
        let cap = Compactor.Attempt.full.toolOutputCap
        var light = Compactor.SessionLedger(prefixTokens: 1200, window: Compactor.contextWindow)
        light.charge(promptTokens: 30, toolTokens: 120, replyTokens: 90)
        XCTAssertNotNil(light.followUpToolBudget(promptTokens: 30, perCallCap: cap))

        var heavy = Compactor.SessionLedger(prefixTokens: 1200, window: Compactor.contextWindow)
        heavy.charge(promptTokens: 30, toolTokens: 1100, replyTokens: Compactor.responseReserve)
        XCTAssertNil(heavy.followUpToolBudget(promptTokens: 30, perCallCap: cap))
    }

    /// Each charged turn adds its prompt, tool traffic and reply, plus a role
    /// marker for the prompt and for the reply.
    func testLedgerChargesEveryPartOfATurn() {
        var ledger = Compactor.SessionLedger(prefixTokens: 1000)
        ledger.charge(promptTokens: 50, toolTokens: 300, replyTokens: 200)
        XCTAssertEqual(ledger.usedTokens, 1000 + 50 + 300 + 200 + 2 * Compactor.entryOverhead)
    }

    // MARK: - Retry plan

    /// One trimmed retry after an overflow, and no third attempt.
    func testOverflowIsRetriedOnceTrimmed() {
        XCTAssertEqual(Compactor.Attempt.full.afterOverflow, .trimmed)
        XCTAssertNil(Compactor.Attempt.trimmed.afterOverflow)
    }

    /// An overflow after a tool changed the user's data is not retried: the
    /// trimmed attempt would make the same call again (a second email, a
    /// second save).
    @MainActor
    func testAnOverflowAfterAChangeIsNotRetried() {
        XCTAssertEqual(AppleFoundationProvider.retryAfterOverflow(.full, ranMutatingTool: false), .trimmed)
        XCTAssertNil(AppleFoundationProvider.retryAfterOverflow(.full, ranMutatingTool: true))
        XCTAssertNil(AppleFoundationProvider.retryAfterOverflow(.trimmed, ranMutatingTool: false))
    }

    /// No attempt is sent larger than the device's window: the instructions
    /// get what the tools, the question, one full tool result, the reply and
    /// the margin leave. A larger window leaves them more.
    func testEveryAttemptFitsTheDevicesWindow() {
        for window in [Compactor.contextWindow, 8_192] {
            for attempt in [Compactor.Attempt.full, .trimmed] {
                let tools = attempt.toolTokenBudget, question = 30
                let room = Compactor.instructionRoom(for: attempt, toolTokens: tools, questionTokens: question, window: window)
                XCTAssertLessThanOrEqual(room, attempt.instructionTokenCap)
                XCTAssertLessThanOrEqual(
                    room + tools + question + Compactor.entryOverhead + Compactor.minToolOutputTokens + Compactor.responseReserve + Compactor.estimateMargin, window,
                    "\(attempt) in \(window)"
                )
            }
            let full = Compactor.instructionRoom(for: .full, toolTokens: Compactor.Attempt.full.toolTokenBudget, questionTokens: 30, window: window)
            let trimmed = Compactor.instructionRoom(for: .trimmed, toolTokens: Compactor.Attempt.trimmed.toolTokenBudget, questionTokens: 30, window: window)
            XCTAssertGreaterThanOrEqual(full, trimmed, "the retry asks for less, \(window)")
        }
        let small = Compactor.instructionRoom(for: .full, toolTokens: 1000, questionTokens: 30, window: 4_096)
        let large = Compactor.instructionRoom(for: .full, toolTokens: 1000, questionTokens: 30, window: 8_192)
        XCTAssertGreaterThan(large, small)
        XCTAssertEqual(Compactor.instructionRoom(for: .trimmed, toolTokens: 500, questionTokens: 30, window: 4_096), Compactor.Attempt.trimmed.instructionTokenCap)
    }

    /// A call nobody is waiting on is skipped on Apple's model while Apple
    /// holds the app to its request budget: off screen, or during a workout,
    /// even with the app on screen. Other providers are not held back.
    @MainActor
    func testSpareCallsWaitWhileAppleHoldsTheAppToABudget() {
        let original = AppleBackgroundAllowance.appIsOnScreen
        defer { AppleBackgroundAllowance.appIsOnScreen = original }
        AppleBackgroundAllowance.appIsOnScreen = { false }
        XCTAssertFalse(AppleBackgroundAllowance.allowsSpareCall(to: .apple, duringWorkout: false))
        XCTAssertTrue(AppleBackgroundAllowance.allowsSpareCall(to: .anthropic, duringWorkout: true))
        AppleBackgroundAllowance.appIsOnScreen = { true }
        XCTAssertTrue(AppleBackgroundAllowance.allowsSpareCall(to: .apple, duringWorkout: false))
        XCTAssertFalse(AppleBackgroundAllowance.allowsSpareCall(to: .apple, duringWorkout: true))
        XCTAssertTrue(AppleBackgroundAllowance.isBudgeted(duringWorkout: true))
        XCTAssertFalse(AppleBackgroundAllowance.isBudgeted(duringWorkout: false))
    }

    /// A pause lasts until Apple's reset time, or `assumedPause` when Apple
    /// gave none, and is over once that time has passed.
    func testAPauseEndsAtItsResetTime() {
        AppleModelPause.clear()
        defer { AppleModelPause.clear() }
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(AppleModelPause.begin(resetDate: nil, now: now), now.addingTimeInterval(AppleModelPause.assumedPause))
        XCTAssertNotNil(AppleModelPause.pausedUntil(now: now.addingTimeInterval(AppleModelPause.assumedPause - 1)))
        XCTAssertNil(AppleModelPause.pausedUntil(now: now.addingTimeInterval(AppleModelPause.assumedPause)))
        let reset = now.addingTimeInterval(30)
        XCTAssertEqual(AppleModelPause.begin(resetDate: reset, now: now), reset)
        XCTAssertEqual(AppleModelPause.begin(resetDate: now.addingTimeInterval(-5), now: now), now, "a reset time already past pauses nothing")
    }

    /// The limit notice is due each time Flo answers on Apple's model, until
    /// the user picks "Don't show again"; never for another provider.
    func testTheLimitNoticeIsDueOnAppleUntilHidden() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "AppleModelLimitNoticeTests"))
        defer { defaults.removePersistentDomain(forName: "AppleModelLimitNoticeTests") }
        XCTAssertTrue(AppleModelLimitNotice.isDue(for: .apple, defaults: defaults))
        XCTAssertTrue(AppleModelLimitNotice.isDue(for: .apple, defaults: defaults), "dismissing it with OK keeps it coming")
        XCTAssertFalse(AppleModelLimitNotice.isDue(for: .anthropic, defaults: defaults))
        defaults.set(true, forKey: AppleModelLimitNotice.hiddenKey)
        XCTAssertFalse(AppleModelLimitNotice.isDue(for: .apple, defaults: defaults))
    }

    /// The retry asks for strictly less of the window on every axis.
    func testTrimmedAttemptAsksForLessOfTheWindow() {
        let full = Compactor.Attempt.full
        let trimmed = Compactor.Attempt.trimmed
        XCTAssertLessThan(trimmed.toolTokenBudget, full.toolTokenBudget)
        XCTAssertLessThan(trimmed.toolOutputCap, full.toolOutputCap)
        XCTAssertLessThan(trimmed.instructionTokenCap, full.instructionTokenCap)
        XCTAssertTrue(full.keepsHistory)
        XCTAssertFalse(trimmed.keepsHistory)
        XCTAssertLessThan(
            trimmed.instructionTokenCap + trimmed.toolTokenBudget + Compactor.responseReserve + Compactor.estimateMargin,
            Compactor.contextWindow,
            "The trimmed attempt's fixed prefix must leave room for a question, a tool result and the reply"
        )
    }

    // MARK: - Error policy

    /// An Apple safety refusal is never routed to another provider: the
    /// Foundation Models acceptable-use terms forbid circumventing its
    /// guardrails.
    func testSafetyRefusalIsNotHandedToAnotherProvider() {
        XCTAssertTrue(AIProviderError.guardrailViolation.isAppleGuardrail)
        XCTAssertFalse(AIProviderError.guardrailViolation.isFallbackable)
    }

    /// Failures that say nothing about the content, including Apple's
    /// context overflow (reported as `.unknown`) and an unavailable model,
    /// may move on to another provider.
    func testNonSafetyFailuresMayMoveOn() {
        let failures: [AIProviderError] = [
            .unknown("Apple Intelligence couldn't answer that."),
            .modelUnavailable("Apple Intelligence isn't ready on this device yet."),
            .rateLimited, .applePaused(until: Date()), .network("offline"), .authFailed
        ]
        for failure in failures {
            XCTAssertTrue(failure.isFallbackable, "\(failure)")
            XCTAssertFalse(failure.isAppleGuardrail, "\(failure)")
        }
    }
}

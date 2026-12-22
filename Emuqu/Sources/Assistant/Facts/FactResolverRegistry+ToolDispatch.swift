// Resolving a model's tool call: actions with their write policy and
// confirmation audit, read tools by their filled-in key, and the time budgets.

import CryptoKit
import Foundation
import os

@MainActor
extension FactResolverRegistry {
    /// Default per-resolver budget. Resolvers that routinely exceed
    /// this should either be broken into smaller facts, moved into a
    /// background refresh path that populates cached metadata, or
    /// given a per-entry higher budget, which the registry does not
    /// support.
    ///
    /// The timeout is wall-clock-only — we time the call and warn on
    /// overshoot but don't cancel it, and a read that finishes late keeps
    /// its value: HealthKit- and network-backed entries can legitimately
    /// take that long, and discarding a finished answer would be worse than
    /// a slow one (the same rule as `gatedReadResult`). Per-wait
    /// cancellation budgets live inside the `.awaitable` resolvers via
    /// `FactResolveTimeout.withTimeout(_:onDeadline:_:)`.
    private static let defaultResolveBudgetSec: Double = 2.0

    /// Anything over this on a single resolution is a
    /// real iOS App Watchdog risk because resolvers run on
    /// @MainActor (the @MainActor-annotated AssistantViewModel
    /// hosts runToolUseLoop). 4 s leaves comfortable margin
    /// against iOS's ~10 s foreground watchdog. Set up so the log
    /// is grep-able from production debug exports.
    private static let watchdogWarnSec: Double = 4.0

    static let resolveWarnBudgetSec: Double = 0.5

    /// Dispatch for `.action` entries.
    ///
    /// Actions are dispatched directly, without the key-rewrite step the read
    /// entries use: their args arrive as a `[String: String]` dict parsed
    /// straight from the provider's `tool_use` input. Required parameters are
    /// validated here so a malformed call reports the missing argument by name
    /// rather than failing somewhere inside the action body.
    ///
    /// `async` + `@MainActor`. Both production call sites
    /// (AssistantViewModel's tool loop, AppleToolDispatcher) are
    /// async on the main actor; the signature says so.
    /// Sync entries run inline (microseconds); `.awaitable`
    /// entries suspend the actor while their network / HealthKit /
    /// geocoding waits run — rather than parking the main thread
    /// behind a DispatchSemaphore bridge.
    @MainActor
    private func resolveActionTool(
        name: String,
        argsJSON: String,
        entry: FactEntry
    ) async -> FactValue {
        guard case .action(let key, _, let params, let writes, _, let executeBody) = entry else {
            return postResolveGates(
                toolName: name, argsJSON: argsJSON,
                value: .missing(reason: .invalidParameter, detail: "action '\(name)' could not be dispatched")
            )
        }
        let parsedArgs = Self.parseActionArgs(argsJSON, expecting: params)
        if let refused = actionRefusal(name: name, key: key, params: params, writes: writes, args: parsedArgs) {
            return postResolveGates(toolName: name, argsJSON: argsJSON, value: refused)
        }
        guard let write = writes.write(for: parsedArgs) else {
            let refused: FactValue = .missing(reason: .invalidParameter, detail: "action '\(name)' has no such operation; see the tool description")
            return postResolveGates(toolName: name, argsJSON: argsJSON, value: refused)
        }
        let startedAt = Date()
        let value = await execute(executeBody, args: parsedArgs, write: write, name: name)
        logActionDuration(name: name, elapsed: Date().timeIntervalSince(startedAt))
        return postResolveGates(toolName: name, argsJSON: argsJSON, value: value)
    }

    /// Why an action call may not run before its operation is looked up: a
    /// required argument is missing, or the operation reads Apple Health and
    /// this registry answers a provider not given it. Nil when neither.
    private func actionRefusal(
        name: String, key: String, params: [ActionParam], writes: ActionWritePolicy, args: [String: String]
    ) -> FactValue? {
        if let missing = params.first(where: { $0.required && args[$0.name] == nil }) {
            return .missing(reason: .invalidParameter, detail: "action '\(name)' missing required arg '\(missing.name)'")
        }
        guard AppleHealthWithheld.withholds(action: key, operation: writes.operation(in: args), under: sharing) else { return nil }
        return AppleHealthWithheld.answer("Apple Health's workouts")
    }

    /// Runs the action body. A `.confirmed` operation runs with a consult log
    /// (`ConfirmationAudit`): one that reports a change without the
    /// confirmation step having run broke its declared policy. Its result is
    /// never handed back as a success: the model gets a failure to tell the
    /// user about, and a Debug build stops at the assertion.
    @MainActor
    private func execute(_ body: FactExecuteBody, args: [String: String], write: ActionWrite, name: String) async -> FactValue {
        guard write == .confirmed else { return await body.run(args) }
        let consult = ConfirmationConsult()
        let value = await ConfirmationAudit.$current.withValue(consult) { await body.run(args) }
        guard !consult.wasConsulted, ConfirmationAudit.claimsChange(value) else { return value }
        assertionFailure("action \(name) changed something without the user's confirmation")
        debugLog("[FactRegistry] action \(name) changed something without the user's confirmation", level: .error)
        return .missing(
            reason: .internalError,
            detail: "action '\(name)' ran without the user's confirmation; tell the user it went wrong and do not say it was done"
        )
    }

    /// App Watchdog warning. iOS kills foreground
    /// apps at ~10s of unresponsive main thread. Resolvers
    /// here run on @MainActor (via runToolUseLoop). A 4s
    /// single-action overrun is an early-warning signal —
    /// log loudly so a slow action surfaces even when
    /// it doesn't trip the budget warning.
    ///
    /// `.awaitable` actions SUSPEND the actor
    /// rather than blocking the thread, so for them `elapsed`
    /// measures await-duration; same threshold, same log
    /// text. A trip here still means a sync action (or a sync
    /// stretch inside an async one) held main too long.
    private func logActionDuration(name: String, elapsed: TimeInterval) {
        if elapsed > Self.defaultResolveBudgetSec {
            debugLog("[FactRegistry] action \(name) exceeded \(Self.defaultResolveBudgetSec)s budget — took \(String(format: "%.2f", elapsed))s", level: .warning)
        }
        guard elapsed > Self.watchdogWarnSec else { return }
        debugLog(
            "[FactRegistry] ⚠️ WATCHDOG-WARN action \(name) blocked for \(String(format: "%.2f", elapsed))s — over the \(Self.watchdogWarnSec)s ceiling that risks an iOS App Watchdog kill",
            level: .warning
        )
    }

    /// Resolve a tool call emitted by the model back to a `FactValue`.
    /// `argsJSON` is the `input` string from the provider's tool_use block —
    /// an object whose keys are the parameter names we declared in the schema.
    /// Unknown tool / bad JSON / unparseable args all flow through as
    /// `.missing(reason:)` so the LLM sees the failure rather than us throwing.
    func resolveTool(name: String, argsJSON: String) async -> FactValue {
        guard let entry = findEntry(forToolName: name) else {
            return .missing(reason: .invalidParameter, detail: "unknown tool '\(name)'")
        }
        if case .action = entry {
            return await resolveActionTool(name: name, argsJSON: argsJSON, entry: entry)
        }
        let key: String
        switch resolvedKey(for: entry, toolName: name, argsJSON: argsJSON) {
        case .success(let k): key = k
        case .failure(let value): return value
        }
        let startedAt = Date() // wall-clock budget; see `logResolveDuration`
        let value = await resolveAsync(key)
        let elapsed = Date().timeIntervalSince(startedAt)
        // Rate limiter + output-size cap run here so every tool-call path
        // (atomics AND composites) is gated uniformly.
        logResolveDuration(name: name, elapsed: elapsed)
        return postResolveGates(toolName: name, argsJSON: argsJSON, value: value)
    }

    /// Either the fact key to resolve, or the `.missing` envelope explaining
    /// why the tool's arguments couldn't produce one.
    private enum KeyResolution {
        case success(String)
        case failure(FactValue)
    }

    /// Fill the entry's placeholder from the call's arguments.
    private func resolvedKey(for entry: FactEntry, toolName name: String, argsJSON: String) -> KeyResolution {
        switch entry {
        case .fixed(let k, _, _, _, _):
            return .success(k)
        case .parameterized(let pattern, _, _, _, _):
            return substituted(pattern, kind: "tool", toolName: name, argsJSON: argsJSON)
        case .composite(let k, _, _, _, _, _):
            // Literal composite key: no placeholder to fill.
            guard k.contains("(") else { return .success(k) }
            return substituted(k, kind: "composite", toolName: name, argsJSON: argsJSON)
        case .action:
            // Already handled by the caller; unreachable.
            return .failure(.missing(reason: .internalError, detail: "action dispatch fell through"))
        }
    }

    /// Replace `$param` in `pattern` with the call's single string argument.
    private func substituted(_ pattern: String, kind: String, toolName name: String, argsJSON: String) -> KeyResolution {
        guard let paramName = Self.placeholderName(in: pattern) else {
            return .failure(.missing(reason: .internalError, detail: "\(kind) '\(name)' has no parameter placeholder"))
        }
        guard let value = Self.parseSingleStringArg(argsJSON, key: paramName) else {
            return .failure(.missing(reason: .invalidParameter, detail: "\(kind) '\(name)' missing or bad arg '\(paramName)'"))
        }
        return .success(pattern.replacingOccurrences(of: "$\(paramName)", with: value))
    }

    /// Wall-clock timer around the resolver. Warns on >500ms and, louder,
    /// on >2s (default budget); the value is kept either way. A cheap
    /// resolver that suddenly takes 500ms+ is a regression — either the
    /// archive got large enough that scans are hurting, or a resolver
    /// started doing I/O it shouldn't. Either way, surfaced in warnings.
    ///
    /// (For `.awaitable` entries `elapsed` is await-duration — main
    /// is free while they suspend.)
    private func logResolveDuration(name: String, elapsed: TimeInterval) {
        if elapsed > Self.defaultResolveBudgetSec {
            debugLog("[FactRegistry] resolver \(name) exceeded \(Self.defaultResolveBudgetSec)s budget — took \(String(format: "%.2f", elapsed))s", level: .warning)
        } else if elapsed > Self.resolveWarnBudgetSec {
            debugLog("[FactRegistry] resolver \(name) slow: \(String(format: "%.2f", elapsed))s (warn >\(Self.resolveWarnBudgetSec)s)", level: .warning)
        }
    }

    private func findEntry(forToolName name: String) -> FactEntry? {
        for ns in namespaces {
            for entry in ns.entries where Self.toolName(for: entry) == name {
                return entry
            }
        }
        return nil
    }

    /// The write policy the action tool `name` declares; nil for a read tool
    /// or a name no entry has.
    func actionWritePolicy(forToolName name: String) -> ActionWritePolicy? {
        guard case .action(_, _, _, let writes, _, _)? = findEntry(forToolName: name) else { return nil }
        return writes
    }

    /// What a call of the action tool `name` with `argsJSON` may change, by
    /// its declared policy; nil for a read, an unknown tool, or an operation
    /// the policy does not cover (which `resolveActionTool` refuses). Checks
    /// of a model's call read it through `CompactToolRouter.declaredWrite`,
    /// with the arguments the router runs.
    func write(forToolName name: String, argsJSON: String) -> ActionWrite? {
        actionWritePolicy(forToolName: name)?.write(for: Self.stringArgs(fromJSON: argsJSON))
    }
}

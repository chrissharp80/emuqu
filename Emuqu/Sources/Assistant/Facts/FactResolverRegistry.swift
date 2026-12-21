import CryptoKit
import Foundation
import os

// `FactResolverRegistry`: registering namespaces, resolving a key, and the
// gates every result passes. The catalog (`FactCatalog.swift`) defines what a
// fact *is*; the registry aggregates namespaces and resolves one. Tool calls,
// the tool schema and argument parsing are in `FactResolverRegistry+<Part>.swift`.

// MARK: - Aggregating registry

/// Aggregates every registered namespace into one address space. The
/// resolver fans out by the first token in the key. New namespace =
/// one register() call in the `AppFactResolver` init — the catalog
/// and lookup come along for free.
@MainActor
final class FactResolverRegistry {
    /// The moment its answers are read as of, read on each use.
    let now: @Sendable () -> Date
    /// What the provider these answers go to may be given. The namespaces'
    /// inputs are shaped for it (`AppFactResolverFactory`); keys answered
    /// from Apple Health are also refused here under `.withoutAppleHealth`
    /// (`AppleHealthWithheld`), as defense in depth.
    let sharing: HealthDataSharing

    init(sharing: HealthDataSharing, now: @escaping @Sendable () -> Date) {
        self.sharing = sharing
        self.now = now
    }

    var namespaces: [FactNamespaceResolver] { namespacesBox.withLock { $0 } }
    private let namespacesBox = OSAllocatedUnfairLock<[FactNamespaceResolver]>(initialState: [])

    func register(_ resolver: FactNamespaceResolver) {
        namespacesBox.withLock { $0.append(resolver) }
    }

    // MARK: - Correctness safety rails

    /// Per-tool-call signature tracker for the rate limiter. Keyed by
    /// `(toolName, argsJSON)` so identical retries are detected but
    /// legitimate different-arg retries are not. The registry itself is
    /// cached across turns, so the tracker is cleared by `beginTurn()`
    /// at the start of each user turn.
    private let callCountsThisTurn = OSAllocatedUnfairLock<[String: Int]>(initialState: [:])

    /// After 2 missing results for the same tuple in one turn (counted
    /// whether or not other calls succeeded in between), the 3rd missing
    /// result is replaced by `.rateLimited`. The limiter runs after the
    /// resolver, so that call still does its work (and an action its side
    /// effects); what stops the "model keeps retrying the same failing call"
    /// loop is the envelope telling the model to stop.
    private static let rateLimitMissRetries = 2

    /// Conservative per-response byte cap. OpenAI / Anthropic tool output
    /// limits are ~1 MB, but billing scales with size and the model has a
    /// harder time summarising huge payloads than narrow ones. A list over
    /// it is cut to the newest items that fit, with `truncated` and
    /// `omitted_count` markers (`FactListShaping.truncatedToFit`); anything
    /// else over it is a `.tooMuchData` signal so the model can narrow its
    /// query.
    static let outputSizeCapBytes = 80_000

    /// Final gate before handing a resolver result back to the dispatch
    /// loop. Enforces:
    ///   1. Rate limiting — stop loops on repeat missing-result calls.
    ///   2. Output-size cap — cut an oversized list to its newest items that
    ///      fit, else refuse with a signal the model can act on.
    ///
    /// Runs for every tool call (atomic AND composite) so the safety
    /// contract is uniform. The cap measures `value` exactly as passed, so
    /// any projection of the result has to happen before this gate.
    func postResolveGates(toolName: String, argsJSON: String, value: FactValue) -> FactValue {
        guard !value.isMissing else {
            return rateLimited(signature: "\(toolName)::\(argsJSON)") ?? value
        }
        // The size cap applies to non-missing values only.
        let asOf = now()
        let payloadSize = value.toolResultJSON(asOf: asOf).utf8.count
        guard payloadSize > Self.outputSizeCapBytes else { return value }
        if let fitted = FactListShaping.truncatedToFit(value, capBytes: Self.outputSizeCapBytes, asOf: asOf) { return fitted }
        return .missing(
            reason: .tooMuchData,
            detail: "Response ~\(payloadSize) bytes exceeds \(Self.outputSizeCapBytes)-byte per-call cap. Ask a narrower query (shorter period, specific date)."
        )
    }

    /// Clears the rate limiter's miss counts. Call once at the start of
    /// each user turn so misses from an earlier turn don't short-circuit
    /// a fresh question.
    func beginTurn() {
        callCountsThisTurn.withLock { $0.removeAll() }
    }

    /// Gates for results produced outside `resolveTool` (the compact read
    /// tools in `CompactToolRouter`): the same rate limiter and size cap.
    /// The time budget only logs here — compact read tools include
    /// HealthKit and network-backed composites whose legitimate waits can
    /// pass 2 s, and discarding a finished answer would be worse than a
    /// slow one.
    func gatedReadResult(toolName: String, argsJSON: String, value: FactValue, elapsed: TimeInterval) -> FactValue {
        if elapsed > Self.resolveWarnBudgetSec {
            debugLog("[FactRegistry] read tool \(toolName) slow: \(String(format: "%.2f", elapsed))s (warn >\(Self.resolveWarnBudgetSec)s)", level: .warning)
        }
        return postResolveGates(toolName: toolName, argsJSON: argsJSON, value: value)
    }

    /// Track missing-result occurrences for one tool+args signature this
    /// turn and replace the third and later with a rate-limited envelope.
    private func rateLimited(signature sig: String) -> FactValue? {
        let count = callCountsThisTurn.withLock { counts in
            let next = (counts[sig] ?? 0) + 1
            counts[sig] = next
            return next
        }
        guard count > Self.rateLimitMissRetries else { return nil }
        return .missing(
            reason: .rateLimited,
            detail: "Same tool+args returned missing \(Self.rateLimitMissRetries) times this turn. Stop retrying; tell the user what's missing."
        )
    }

    /// O(1) on the namespace (first token), O(n) within a namespace's
    /// entries — fast enough at typical scale.
    ///
    /// Primary path: every namespace registered under the key's head
    /// token, in registration order. Multiple namespaces legally share
    /// a head — five register as "app" (capabilities / now / devices /
    /// settings / healthkit) and "workout" hosts both
    /// the historical and the live-coaching resolvers — so stopping at
    /// the FIRST head match would strand every entry in the 2nd+
    /// namespaces behind a "no such key".
    ///
    /// Fallback path: composites often live in a shared `composites`
    /// namespace but their keys read naturally as other namespaces'
    /// (e.g. `user.profile.snapshot` is a composite but the head token
    /// is "user"). We scan the remaining namespaces for an entry that
    /// matches the full key; first hit wins. O(N) across namespaces
    /// but N is small (<15) and composites are cheap to check.
    ///
    /// A key resolved outside another resolve counts the session files that
    /// could not be read on the way (`SessionReadWatch`), and its answer says
    /// so (`accountingFor(unreadSessions:)`).
    func resolve(_ rawKey: String) -> FactValue {
        if SessionReadWatch.failures != nil { return resolveKey(rawKey) }
        let failures = SessionReadFailures()
        let value = SessionReadWatch.$failures.withValue(failures) { resolveKey(rawKey) }
        return value.accountingFor(unreadSessions: failures.count)
    }

    /// A key with plain tokens after a list lookup is a field projection
    /// (`FactListShaping`): the lookup's list is cut to those fields,
    /// whether the lookup ignored the tail or no lookup matched the key
    /// with it.
    private func resolveKey(_ rawKey: String) -> FactValue {
        if AppleHealthWithheld.withholds(key: rawKey, under: sharing) { return AppleHealthWithheld.answer(rawKey) }
        if let prefetched = prefetchedChildren.withLock({ $0[rawKey] }) { return prefetched }
        guard let key = FactKey.parse(rawKey), !key.tokens.isEmpty else {
            return .missing(reason: .invalidParameter, detail: "malformed key")
        }
        let full = dispatch(key)
        guard let split = FactListShaping.projectionSplit(key) else { return full ?? Self.noSuchKey(rawKey) }
        if let full { return FactListShaping.projected(full, tail: split.tail) ?? full }
        return FactListShaping.projectedFromBase(dispatch(split.base), tail: split.tail) ?? Self.noSuchKey(rawKey)
    }

    /// The first namespace answer for `key`: those registered under its head
    /// first, then the rest (composites whose keys read as another
    /// namespace's). Nil when none matches.
    private func dispatch(_ key: FactKey) -> FactValue? {
        let head = key.tokens.first?.name
        for ns in namespaces where ns.namespace == head {
            if let value = ns.resolve(key, registry: self) { return value }
        }
        for ns in namespaces where ns.namespace != head {
            if let value = ns.resolve(key, registry: self) { return value }
        }
        return nil
    }

    private static func noSuchKey(_ rawKey: String) -> FactValue {
        .missing(reason: .notRecorded, detail: "no such key '\(rawKey)'")
    }

    /// Async twin of `resolve(_:)`, used by the tool-dispatch path.
    /// Structural copy — same namespace fan-out, same fallback scan,
    /// same missing envelopes — so the sync and async paths can never
    /// disagree on dispatch. `@MainActor` because the sync resolver
    /// closures it walks assume main-actor isolation (see the
    /// concurrency contract in AppFactResolver.swift); `.awaitable`
    /// bodies suspend the actor instead of blocking it.
    @MainActor
    func resolveAsync(_ rawKey: String) async -> FactValue {
        if SessionReadWatch.failures != nil { return await resolveKeyAsync(rawKey) }
        let failures = SessionReadFailures()
        let value = await SessionReadWatch.$failures.withValue(failures) { await resolveKeyAsync(rawKey) }
        return value.accountingFor(unreadSessions: failures.count)
    }

    @MainActor
    private func resolveKeyAsync(_ rawKey: String) async -> FactValue {
        if AppleHealthWithheld.withholds(key: rawKey, under: sharing) { return AppleHealthWithheld.answer(rawKey) }
        guard let key = FactKey.parse(rawKey), !key.tokens.isEmpty else {
            return .missing(reason: .invalidParameter, detail: "malformed key")
        }
        let full = await dispatchAsync(key)
        guard let split = FactListShaping.projectionSplit(key) else { return full ?? Self.noSuchKey(rawKey) }
        if let full { return FactListShaping.projected(full, tail: split.tail) ?? full }
        return FactListShaping.projectedFromBase(await dispatchAsync(split.base), tail: split.tail) ?? Self.noSuchKey(rawKey)
    }

    /// Async twin of `dispatch(_:)`: the same head-first scan, awaiting
    /// `.awaitable` bodies.
    @MainActor
    private func dispatchAsync(_ key: FactKey) async -> FactValue? {
        let head = key.tokens.first?.name
        for ns in namespaces where ns.namespace == head {
            if let value = await ns.resolveAsync(key, registry: self) { return value }
        }
        for ns in namespaces where ns.namespace != head {
            if let value = await ns.resolveAsync(key, registry: self) { return value }
        }
        return nil
    }

    // MARK: - Composite children

    /// Child values a composite's synchronous body reads through `resolve(_:)`.
    /// Filled by `withPrefetchedChildren(_:run:)` just before the body runs and
    /// restored right after, so async children (HealthKit-backed sleep, vitals,
    /// profile reads) reach the composite instead of `syncPathUnavailable`.
    private let prefetchedChildren = OSAllocatedUnfairLock<[String: FactValue]>(initialState: [:])

    /// Awaits each child key, then runs `body` with those values visible to
    /// `resolve(_:)`. Nothing suspends between filling and restoring the map,
    /// so no other resolve can observe it.
    @MainActor
    func withPrefetchedChildren(_ keys: [String], run body: () -> FactValue?) async -> FactValue? {
        var values: [String: FactValue] = [:]
        for key in keys where values[key] == nil {
            values[key] = await resolveAsync(key)
        }
        let fetched = values
        let previous = prefetchedChildren.withLock { map in
            let old = map
            map.merge(fetched) { _, new in new }
            return old
        }
        defer { prefetchedChildren.withLock { $0 = previous } }
        return body()
    }
}

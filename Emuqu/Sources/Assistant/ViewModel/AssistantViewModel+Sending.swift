// Sending a message: the gates (Flo off, medical guard, provider, consent),
// the on-device answers, queueing behind a stream, and regenerating a reply.

import Combine
import Foundation
import os.log
import SwiftUI

@MainActor
extension AssistantViewModel {
    /// Whether anything may go to a model: the AI Assistant switch is on and
    /// the AI notice has been accepted. The Flo tab and Get Me Back ask for
    /// the notice first; the workout screen's voice bar and the coach's
    /// automatic check-ins reach the model without a screen of their own, so
    /// the check sits on the way out.
    static func aiIsAllowed(disclaimerAccepted: Bool, settings: UserSettings) -> Bool {
        disclaimerAccepted && settings.enableAIAssistant
    }

    /// Outcome of a `send(text:)` call. Lets callers (the voice controller
    /// in particular) tell apart "accepted, processing now" / "accepted,
    /// queued behind the in-flight stream" / "rejected" without poking at
    /// internal state. Voice's "did my message get lost?" guard fires on
    /// `.rejected` only — `.queued` is success, just deferred.
    enum SendOutcome {
        case dispatched    // user turn appended, stream kicked off
        case queued        // stream in flight, send will fire on finishStream
        case rejectedEmpty // input was whitespace
        case rejectedNoProvider
        /// Provider needs first-time PHI/PII sharing consent. The view
        /// should present `ProviderConsentSheet(provider:)`; on accept,
        /// call `acknowledgeProviderConsentAndSend(provider:text:fromVoice:)`.
        case requiresConsent(ProviderID)
    }

    struct PendingConsentRequest {
        let provider: ProviderID
        let text: String
        let fromVoice: Bool
        let regenerate: Bool
    }

    /// Send a free-form user message. `fromVoice` flags the next dispatch()
    /// so the system prompt includes the voice overlay (1–3 sentences, no
    /// headers, no lists). The flag is consumed per-send; the next typed
    /// turn reverts to the full persona.
    ///
    /// Keyboard-perf marker. The entry signpost anchors the
    /// trace to the first character commit (when the user types one
    /// character then taps Send, or when the prefab/voice path dispatches).
    /// The hand-off prompt asked us to measure the synchronous prefix
    /// specifically — the work below up to `dispatch()` is what the user
    /// feels as "the keyboard hangs again on first character."
    ///
    /// Provider-unavailable is a hard fail (no key) — surfaced rather than
    /// silently dropped. Queueing wouldn't help: the next `finishStream` hits
    /// the same wall.
    ///
    /// Third-party providers must have explicit
    /// per-provider consent before their first PHI/PII payload leaves
    /// the device. Apple Intelligence is on-device and exempt; the
    /// five hosted providers each prompt once. A voice question the
    /// deterministic shortcut answers on the device needs no consent, so
    /// that shortcut runs before the consent check.
    @discardableResult
    func send(text: String, fromVoice: Bool = false) -> SendOutcome {
        services.keyboardPerfSignpost.event("AssistantViewModel.send.entry")
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .rejectedEmpty }
        if !answersWhileFloIsOff(trimmed), refusedWhileFloIsOff() { return .rejectedNoProvider }
        if medicalGuardRefused(trimmed) { return .dispatched }
        guard registry.canSend(to: registry.activeProvider) else {
            errorMessage = Self.unavailableMessage(for: registry.activeProvider.id, in: registry)
            return .rejectedNoProvider
        }
        if !isStreaming, servedSpokenRequest(trimmed, fromVoice: fromVoice) { return .dispatched }
        if fromVoice, !isStreaming, servedDeterministically(trimmed) { return .dispatched }
        let activeProvider = registry.activeProvider.id
        if services.providerConsentTracker.requiresConsent(activeProvider) {
            pendingConsentRequest = PendingConsentRequest(provider: activeProvider, text: trimmed, fromVoice: fromVoice, regenerate: false)
            return .requiresConsent(activeProvider)
        }
        if isStreaming { return queueBehindStream(trimmed, fromVoice: fromVoice) }
        dispatchToProvider(trimmed, fromVoice: fromVoice)
        return .dispatched
    }

    /// Why a provider can't take a message: a cloud provider switched off in
    /// Settings or without a key, or Apple Intelligence, which has no key and
    /// is unavailable on this device (unsupported, turned off, or its model
    /// not downloaded yet).
    static func unavailableMessage(for id: ProviderID, in registry: ProviderRegistry) -> String {
        let bundle = LanguageManager.appBundle
        if id == .apple {
            return String(localized: "Apple Intelligence isn't available on this device right now. Choose another model in Settings → Flo.", bundle: bundle)
        }
        if !registry.isEnabled(id) {
            return String(localized: "\(id.displayName) is switched off. Turn it on or choose another model in Settings → Flo.", bundle: bundle)
        }
        return String(localized: "\(id.displayName) has no API key configured. Add one in Settings → Flo.", bundle: bundle)
    }

    /// AFib / arrhythmia / symptom queries are
    /// refused locally without ever reaching the LLM. The system prompt
    /// (AIProvider.swift base section "MEDICAL BOUNDARY") tells the
    /// model to do the same; this guard is the second leg — it works
    /// even when the prompt is ignored, truncated, or jailbroken, and
    /// it guarantees no PHI leaves the device for an off-topic query.
    ///
    /// Gated behind `FeatureFlags.medicalGuardEnabled`, which defaults on and
    /// which nothing in the app switches off: turning the guard off means
    /// shipping a build whose default is `false`. The system-prompt boundary
    /// applies either way. The self-harm reply is not behind the flag: no
    /// case justifies a person in crisis getting a model's answer instead of
    /// a crisis line.
    private func medicalGuardRefused(_ trimmed: String) -> Bool {
        let guardEnabled = services.featureFlags.value(for: .medicalGuardEnabled)
        guard guardEnabled || MedicalQueryGuard.classify(trimmed) == .selfHarm,
              case .refuse(let reply) = MedicalQueryGuard.evaluate(trimmed) else { return false }
        appendExchange(user: trimmed, assistant: reply, localOnly: true, sensitivity: nil)
        debugLog("[Assistant] medical-query guard fired — refusing locally without provider call")
        return true
    }

    /// If a stream is in flight, queue the send rather than drop it. The
    /// user (or voice controller) gave us a real message, and it must not be
    /// lost just because the previous turn hasn't quite finished.
    /// `finishStream()` drains the queue. Latest-wins:
    /// multiple rapid sends collapse to the most recent — voice users
    /// don't want answers to questions they asked 30 seconds ago.
    private func queueBehindStream(_ trimmed: String, fromVoice: Bool) -> SendOutcome {
        pendingSendOnFinish = (text: trimmed, fromVoice: fromVoice)
        debugLog("[Assistant] send queued (mid-stream): \(trimmed.count) chars (fromVoice=\(fromVoice))")
        return .queued
    }

    /// Deterministic
    /// intent shortcut. ~30–50% of voice turns repeat a small set
    /// of factual lookups ("recovery score?", "RHR?", "how did I
    /// sleep?") that don't need an LLM. `DeterministicIntent.tryMatch`
    /// returns nil to fall through to the LLM (the safe default);
    /// a non-nil string means one of its narrow, hand-authored patterns
    /// matched AND the underlying fact is available right now. Stays
    /// on-device, costs $0, runs in <50 ms.
    ///
    /// Voice-only by design — text chat goes through the full LLM
    /// path because users typing tend to ask multi-part questions
    /// that the deterministic path would over-truncate.
    /// `DeterministicIntentTests` checks the patterns with example-based
    /// assertions; there is no measured precision gate. Not used while a
    /// stream is in flight: the voice send queues behind it instead, so the
    /// answer lands after the reply it follows.
    private func servedDeterministically(_ trimmed: String) -> Bool {
        let context = DeterministicIntent.MatchContext(
            now: Date(),
            archive: services.sessionArchive,
            userSettings: services.settingsManager.settings,
            liveWorkout: services.liveWorkoutBroker.currentSnapshot(),
            liveSamples: services.liveWorkoutBroker.currentSamples()
        )
        guard let answer = DeterministicIntent.tryMatch(trimmed, in: context) else { return false }
        appendExchange(user: trimmed, assistant: answer, sensitivity: HealthDataSharing.allData.replyMark)
        debugLog("[Assistant] deterministic-intent hit — served at $0, no LLM call")
        return true
    }

    /// Append a complete user/assistant pair and persist it. Used by the
    /// paths that answer without a provider call. `localOnly` marks both halves
    /// as never eligible to leave the device — see `ChatTurn.localOnly`.
    /// `sensitivity` marks the reply with what it was written from: a reply
    /// the app wrote from the records (sleep, resting or live heart rate)
    /// holds Apple Health data (`HealthDataSharing.replyMark`).
    func appendExchange(user: String, assistant: String, localOnly: Bool = false, sensitivity: TurnSensitivity?) {
        turns.append(ChatTurn(role: .user, text: user, localOnly: localOnly))
        var reply = ChatTurn(role: .assistant, text: assistant, subsystem: .coach, localOnly: localOnly)
        reply.sensitivity = sensitivity
        turns.append(reply)
        store.save(turns)
    }

    /// AFM prewarm lives here, not in init (see the init note). Idempotent,
    /// detached at .utility, so this only kicks off the load on
    /// first send of the session. Only with Apple Intelligence selected and
    /// outside Deep: a cloud pick always answers with that cloud
    /// (`TurnRouter`), so loading the on-device model would only contend
    /// with the keyboard. By the time the LLM call
    /// actually fires (after fact-registry build + system prompt
    /// composition, ~50-200 ms) the model is partway loaded.
    /// Apple's `prewarm()` returns immediately and warms in the
    /// background. See AppleFoundationProvider.prewarm().
    private func dispatchToProvider(_ trimmed: String, fromVoice: Bool) {
        turns.append(ChatTurn(role: .user, text: trimmed))
        store.save(turns)
        nextSendIsVoice = fromVoice
        let mode = services.settingsManager.settings.routingMode
        if registry.activeProvider.id == .apple, mode != .deep {
            AppleFoundationProvider.prewarm()
        }
        services.keyboardPerfSignpost.event("AssistantViewModel.send.beforeDispatch")
        router.dispatch()
    }

    /// A message the guard answers with the emergency number gets the app's
    /// own reply even while Flo is off: that reply never reaches a model, and
    /// "Flo is off" is no answer to someone in crisis or hurt.
    private func answersWhileFloIsOff(_ trimmed: String) -> Bool {
        MedicalQueryGuard.classify(trimmed)?.namesEmergencyNumber == true
    }

    /// True, with the reason shown, when Flo is switched off or its notice
    /// hasn't been accepted (see `aiIsAllowed`).
    private func refusedWhileFloIsOff() -> Bool {
        guard !Self.aiIsAllowed(disclaimerAccepted: hasAcceptedDisclaimer, settings: services.settingsManager.settings) else { return false }
        errorMessage = String(localized: "Flo is off, or its notice hasn't been accepted yet. Open the Flo tab to turn it on.", bundle: LanguageManager.appBundle)
        return true
    }

    /// Send one of the pre-fab questions.
    func send(prefab question: PrefabQuestion) {
        send(text: question.prompt)
    }

    /// Called by the per-provider consent sheet when the user accepts.
    /// Records the acknowledgement and re-issues the pending send, or the
    /// pending regeneration.
    @discardableResult
    func acknowledgeConsentAndContinue() -> SendOutcome {
        guard let pending = pendingConsentRequest else { return .rejectedEmpty }
        services.providerConsentTracker.acknowledge(pending.provider)
        pendingConsentRequest = nil
        guard !pending.regenerate else {
            regenerateLast()
            return .dispatched
        }
        return send(text: pending.text, fromVoice: pending.fromVoice)
    }

    /// Called by the per-provider consent sheet when the user declines.
    /// Drops the pending message, hands a typed one back to the input bar
    /// (`ComposerState.returnedDraft`), and surfaces an info-level error so
    /// the user knows nothing was sent. A declined regeneration changed
    /// nothing (the previous reply is still in place), so there is no draft
    /// to hand back. A voice message is not put in the input bar: the user
    /// spoke it and declined to share it.
    ///
    /// No-op when nothing is pending: dismissing the sheet after Accept
    /// writes nil through the sheet's item binding, which lands here after
    /// the message has already been sent.
    func cancelPendingConsent() {
        guard let pending = pendingConsentRequest else { return }
        pendingConsentRequest = nil
        if !pending.fromVoice, !pending.regenerate { composerState.returnedDraft = pending.text }
        errorMessage = String(localized: "Message not sent — you must agree to share data with this provider before its first message.", bundle: LanguageManager.appBundle)
    }

    /// Re-run the last assistant turn against the current question/context.
    /// Useful when the answer was bad or the user switched models and wants
    /// the new model's take.
    ///
    /// Runs `send`'s own gates first: nothing happens while Flo is off, and
    /// when the selected provider still needs consent the request is held
    /// for the consent sheet BEFORE the old reply is removed, so declining
    /// leaves the conversation as it was. The reply itself is removed by
    /// `dispatch(regenerating:)` once the routed provider may take the turn,
    /// so a provider that is switched off or has no key leaves it in place.
    func regenerateLast() {
        guard !isStreaming, !refusedWhileFloIsOff() else { return }
        // Find the last assistant turn, the one to replace.
        guard let lastAssistantIndex = turns.lastIndex(where: { $0.role == .assistant }) else { return }
        // A reply the app gave on the device — the crisis line, a medical
        // refusal — is not a model answer to reroll. Regenerating one sent the
        // message the guard had kept local to a provider.
        guard !turns[lastAssistantIndex].localOnly else { return }
        // Must have a user turn before it to regenerate from.
        guard lastAssistantIndex > 0, turns[lastAssistantIndex - 1].role == .user else { return }
        guard !holdRegenerationForConsent(userText: turns[lastAssistantIndex - 1].text) else { return }
        router.dispatch(regenerating: turns[lastAssistantIndex].id)
    }

    /// True, with the consent sheet requested, when the selected provider has
    /// no data-sharing consent yet. Routing only moves a turn to a consented
    /// provider, so the selected one is the only one that can need it.
    private func holdRegenerationForConsent(userText: String) -> Bool {
        let active = registry.activeProvider.id
        guard services.providerConsentTracker.requiresConsent(active) else { return false }
        pendingConsentRequest = PendingConsentRequest(provider: active, text: userText, fromVoice: false, regenerate: true)
        return true
    }
}

// The cross-session memory: facts the user asks to keep, and the facts a
// background model call finds in an exchange, offered as suggestions.

import Combine
import Foundation
import os.log
import SwiftUI

extension AssistantViewModel {
    /// Add a turn's text (or any string) to the cross-session memory store,
    /// with the turn's mark (`ChatTurn.sensitivity`): a reply written with
    /// Apple Health data stays out of the prompts of a provider not given it.
    /// A save that fails is shown, not left to look remembered.
    func remember(_ text: String, sensitivity: TurnSensitivity?) {
        guard factsStore.add(text, origin: .user, sensitivity: sensitivity) == .notSaved else { return }
        errorMessage = String(localized: "Your change couldn't be saved. Try again.", bundle: LanguageManager.appBundle)
    }

    // MARK: - Auto-fact extraction

    /// Runs after a response completes when the user has enabled auto-extraction.
    /// Asks the cheapest available model to identify any new persistent facts
    /// about the user from the recent exchange and offers them to the user as
    /// suggestions (`UserFactsStore.suggestions`). Nothing it finds is stored:
    /// a model-supplied write needs the user's confirmation, and a reply can
    /// repeat text a web page planted.
    /// Apple's model is held to a list of facts by guided generation
    /// (`AppleFactExtraction`); a cloud model is asked for strict JSON, and a
    /// reply that does not parse is dropped. Free on Apple, ~$0.0005/turn on
    /// Haiku.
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
    ///
    /// The reply goes only to a provider its mark allows
    /// (`FactExtractionExchange.replySensitivity`): one written with Apple
    /// Health data never reaches a provider that may train on what it
    /// receives.
    func runAutoFactExtraction(_ exchange: FactExtractionExchange) async {
        // Prefer Apple (free + private) for extraction; fall back to whatever
        // the user has configured.
        let apple = registry.apple.isAvailable
        let provider: AIProvider = apple ? registry.apple : registry.activeProvider
        guard exchange.replySensitivity?.allows(provider.id) != false, mayExtractFacts(with: provider),
              AppleBackgroundAllowance.allowsSpareCall(to: provider.id, duringWorkout: services.liveWorkoutBroker.currentSnapshot() != nil)
        else { return }
        let (epoch, known) = (factsStore.extractionEpoch, knownFacts(for: provider.id))
        let prompt = Self.extractionPrompt(
            userText: exchange.userText, assistantText: exchange.assistantText, knownFacts: known.map { "- \($0.text)" }.joined(separator: "\n")
        )
        let found = await (apple ? Self.appleExtractedFacts(prompt) : cloudExtractedFacts(prompt, provider: provider))
        guard let found else { return }
        let mark = known.map(\.sensitivity).reduce(exchange.replySensitivity) { TurnSensitivity.strictest($0, $1) }
        await MainActor.run { self.suggest(extractedFacts: found, sensitivity: mark, startedIn: epoch) }
    }

    /// Apple's facts by guided generation, or nil where its model can't run.
    private static func appleExtractedFacts(_ prompt: String) async -> [String]? {
        #if canImport(FoundationModels)
            if #available(iOS 26, *) {
                return await AppleFactExtraction.facts(in: prompt, timeout: .factExtraction)
            }
        #endif
        return nil
    }

    /// A cloud model's facts, asked for as strict JSON and parsed
    /// (`parseExtractedFacts`).
    private func cloudExtractedFacts(_ prompt: String, provider: AIProvider) async -> [String]? {
        let stream = provider.send(
            messages: [ChatTurn(role: .user, text: Self.cloudExtractionPrompt(prompt))], model: registry.activeModel, contextRendered: "",
            systemPrompt: "You extract structured facts. Output only the requested JSON."
        )
        guard let collected = await Self.collect(stream, timeout: .factExtraction) else { return nil }
        return Self.parseExtractedFacts(collected)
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
    /// forgotten or the conversation cleared. Nothing is saved here. Each
    /// carries `sensitivity`, the strictest mark of what the extractor was
    /// shown, which a kept suggestion keeps (`UserFactsStore.acceptSuggestion`).
    @MainActor
    func suggest(extractedFacts facts: [String], sensitivity: TurnSensitivity?, startedIn epoch: Int) {
        guard factsStore.autoExtractEnabled, factsStore.extractionEpoch == epoch else {
            debugLog("[Assistant] extracted facts dropped — memory was cleared or auto-remember changed during the extraction")
            return
        }
        for fact in facts {
            let trimmed = fact.trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.factPassesAutoExtractFilter(trimmed) else { continue }
            factsStore.suggest(trimmed, sensitivity: sensitivity)
        }
    }

    /// The extraction instruction, with the exchange and the already-known
    /// facts (`knownFacts(for:)`) inlined so the model can skip repeats.
    static func extractionPrompt(userText: String, assistantText: String, knownFacts: String) -> String {
        """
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
        """
    }

    /// `prompt` with the output format a cloud model is held to only by
    /// asking; Apple's reply is held to it by guided generation.
    static func cloudExtractionPrompt(_ prompt: String) -> String {
        prompt + "\n\n" + jsonOutputRule
    }

    private static let jsonOutputRule = """
        Output STRICT JSON only. No code fences, no preamble. Format:
        {"facts": ["...", "..."]}
        Use an empty array if nothing new is worth remembering.
        """

    /// The facts the extractor is told it already has: the kept facts and
    /// pending suggestions `provider` may be given (`Fact.maySend(to:)`), so
    /// one written with Apple Health data never reaches a provider not given
    /// it.
    private func knownFacts(for provider: ProviderID) -> [UserFactsStore.Fact] {
        (factsStore.facts + factsStore.suggestions).filter { $0.maySend(to: provider) }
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
        let data = Data(s.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        do {
            let object = try JSONSerialization.jsonObject(with: data)
            return (object as? [String: Any])?["facts"] as? [String]
        } catch {
            debugLog("[Assistant] fact extraction reply is not JSON (\(collected.count) chars); nothing suggested", level: .warning)
            return nil
        }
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
}

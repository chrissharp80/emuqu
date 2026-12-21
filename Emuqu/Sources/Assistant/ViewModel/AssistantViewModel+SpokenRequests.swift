import Foundation

// Changes asked for out loud that the app reads itself (`SpokenRequest`). The
// app's question goes under a short reply, as under a model's, and the user's
// yes runs the same request again, which the confirmation store then lets
// through.
extension AssistantViewModel {
    /// Answers a spoken request, or the yes or no to one just asked. False
    /// sends the message on to the shortcuts and the model.
    func servedSpokenRequest(_ text: String, fromVoice: Bool) -> Bool {
        if let held = heldSpokenRequest {
            heldSpokenRequest = nil
            let stillAsked = held.question == actionConfirmations.pending?.question
            if stillAsked, AffirmationReply.isExplicitYes(text, question: held.question) { return answerSpokenRequest(held.request, said: text, fromVoice: fromVoice) }
            if stillAsked, Self.isPlainNo(text) { return declineSpokenRequest(text) }
        }
        guard fromVoice, let request = SpokenRequest.readAloud(text, live: services.liveWorkoutBroker.currentSnapshot()) else { return false }
        return answerSpokenRequest(request, said: text, fromVoice: fromVoice)
    }

    static func isPlainNo(_ text: String) -> Bool {
        ["no", "nope", "nah", "no thanks", "no thank you", "cancel", "never mind", "nevermind", "don't", "stop"]
            .contains(AffirmationReply.tokens(text.replacingOccurrences(of: "\u{2019}", with: "'")).joined(separator: " ").replacingOccurrences(of: "don t", with: "don't"))
    }

    private func declineSpokenRequest(_ text: String) -> Bool {
        actionConfirmations.withdraw()
        appendExchange(user: text, assistant: String(localized: "OK", bundle: LanguageManager.appBundle), sensitivity: nil)
        return true
    }

    /// The user's message joins the chat first: the confirmation store reads
    /// the yes from there. It is taken back when the request turns out to be
    /// the model's to answer.
    private func answerSpokenRequest(_ request: SpokenRequest, said text: String, fromVoice: Bool) -> Bool {
        turns.append(ChatTurn(role: .user, text: text))
        guard let outcome = performSpokenRequest(request) else {
            turns.removeLast()
            return false
        }
        var reply = ChatTurn(role: .assistant, text: Self.spokenReply(to: outcome), subsystem: .coach)
        reply.sensitivity = Self.sensitivity(of: outcome)
        turns.append(reply)
        if outcome == .awaitingSpokenYes, let question = actionConfirmations.pending?.question {
            actionConfirmations.showPending(in: &turns, spokenReply: fromVoice)
            heldSpokenRequest = (request, question)
        }
        store.save(turns)
        return true
    }

    /// A spoken answer reads the live workout or a list aloud, and the live
    /// workout's heart rate can be the Apple Watch's, so it is marked as
    /// holding Apple Health data; "OK" and "Done" hold nothing.
    private static func sensitivity(of outcome: SpokenRequestOutcome) -> TurnSensitivity? {
        guard case .spokenAnswer = outcome else { return nil }
        return HealthDataSharing.allData.replyMark
    }

    private static func spokenReply(to outcome: SpokenRequestOutcome) -> String {
        switch outcome {
        case .awaitingSpokenYes: String(localized: "OK", bundle: LanguageManager.appBundle)
        case .spokenChangeMade: String(localized: "Done", bundle: LanguageManager.appBundle)
        case let .spokenAnswer(text): text
        }
    }

    private func performSpokenRequest(_ request: SpokenRequest) -> SpokenRequestOutcome? {
        let context = AssistantMemoryNamespace.DestructiveActionContext(confirmations: actionConfirmations, turns: turns, now: services.now)
        let lists = SpokenListEditor(store: services.onDeviceFacts.assistantArtifactStore, context: context)
        switch request {
        case let .workoutAlert(words): return WorkoutControlNamespace(services: services.onDeviceFacts).addSpokenAlert(words, confirming: context)
        case let .listAdd(items, list, mayStart): return lists.spokenAdd(items, to: list, mayStart: mayStart)
        case let .listRemove(items, list): return lists.spokenRemove(items, from: list)
        case let .listRead(list): return lists.spokenRead(list)
        }
    }
}

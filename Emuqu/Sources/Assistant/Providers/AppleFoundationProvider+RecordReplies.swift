// Turns answered without the model choosing tools: a question about the user's
// records, answered by the app and worded by the model, and Help Center answers.

import Foundation
#if canImport(FoundationModels)
    import FoundationModels
#endif

extension AppleFoundationProvider {
    #if canImport(FoundationModels)
        /// The answer to a question about the user's records, which the app
        /// looked up and the model words; nil for any other message. While a
        /// workout is live only what can't mean it is answered here ("my
        /// recovery", not "my pace"), and the Help Center is left out.
        @available(iOS 26, *)
        static func recordReply(services: AIProviderServices, messages: [ChatTurn], systemPrompt: String) async -> String? {
            guard systemPrompt.contains(AssistantSystemPrompt.Composed.cacheSplitMarker),
                  let asked = messages.lastIndex(where: { $0.role == .user }) else { return nil }
            let question = messages[asked].text
            let duringWorkout = services.liveWorkoutBroker.currentSnapshot() != nil
            guard let reply = await services.appleToolDispatcher.recordReply(to: question, in: Array(messages[...asked]), duringWorkout: duringWorkout) else {
                return duringWorkout ? nil : await helpReply(to: question, services: services)
            }
            let answer = reply.text
            guard reply.mayBeReworded, AppleModelPause.pausedUntil() == nil,
                  await MainActor.run(body: { AppleBackgroundAllowance.allowsSpareCall(to: .apple, duringWorkout: duringWorkout) })
            else { return answer }
            let instructions = "Reword the answer as a direct reply to the question, in one or two plain sentences. Keep every number, unit and date exactly as written. Add nothing."
            let worded = await sparingCall("AppleFoundationProvider.recordReply") {
                try await LanguageModelSession(instructions: instructions).respond(to: "Question: \(question)\nAnswer: \(answer)", options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 160)).content
            }
            return worded.flatMap { RecordWording.keepsTheFacts($0, of: answer) ? $0 : nil } ?? answer
        }

        /// A general question answered from the Help Center's text, or nil when it isn't covered there.
        @available(iOS 26, *)
        private static func helpReply(to question: String, services: AIProviderServices) async -> String? {
            // A model with twice iOS 26's room (iOS 27's) can weigh more articles.
            let articles = AppleContextCompactor.deviceWindow >= 2 * AppleContextCompactor.minimumWindow ? 4 : 2
            guard AppleModelPause.pausedUntil() == nil, let passage = await HelpPassage.passage(for: question, count: articles) else { return nil }
            let instructions = "Answer the question in one to three plain sentences, using only the Emuqu help text given with it. If the help text doesn't answer it, reply only: \(HelpPassage.notCovered)."
            let answer = await sparingCall("AppleFoundationProvider.helpReply") {
                try await LanguageModelSession(instructions: instructions).respond(to: "Help text:\n\(passage)\n\nQuestion: \(question)", options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 200)).content
            }
            guard let answer, HelpPassage.supports(answer, passage: passage) else { return nil }
            await services.appleToolDispatcher.useHelpAnswer(answer)
            return answer
        }
    #endif
}

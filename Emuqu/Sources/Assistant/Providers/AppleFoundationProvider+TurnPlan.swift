// What one attempt sends: the instructions, the tools that fit the window, the
// transcript, and the allowance for tool results.

import Foundation
#if canImport(FoundationModels)
    import FoundationModels
#endif

extension AppleFoundationProvider {
    #if canImport(FoundationModels)
        /// Everything one attempt sends: the instructions, the tools that fit,
        /// the transcript, and what tool results may take.
        struct TurnPlan {
            let instructions: String
            let tools: [ToolSpec]
            let transcript: [ChatTurn]
            let allowance: AppleContextCompactor.ToolOutputAllowance
            let toolTokens: Int
            /// Estimated tokens of the instructions and the tool descriptions.
            let prefixTokens: Int
            let allToolCount: Int
            /// A chat turn (its prompt was composed by `AssistantSystemPrompt`):
            /// it uses the session cache and the tool dispatcher. Anything else
            /// runs on a one-off session with no tools.
            let isChatTurn: Bool
            /// The exchange before the latest question, from the chat's
            /// history (not the compacted transcript, which may cut it).
            let previousExchange: AppleExchange?
            /// The latest question's turn id.
            let latestQuestionID: UUID?
            /// Where the tool dispatcher comes from.
            let services: AIProviderServices
        }

        /// The instructions are Apple's own short prompt rebuilt from the
        /// composed one (`AssistantSystemPrompt.appleInstructions`): the shared
        /// prompt alone overflows the 4K window. The composed prompt already
        /// carries the rendered data context under "# Current data", so
        /// `contextRendered` (the cloud live-state block, a subset of it) is
        /// not appended again. They are cut to what the device's window has
        /// left after the tools, the question, a tool result and the reply
        /// (`AppleContextCompactor.instructionRoom`), so no attempt is sent
        /// larger than the model can take.
        ///
        /// Verbatim compaction at 70% of Apple's 4K window. Without this,
        /// long voice sessions throw `.exceededContextWindowSize` on turn
        /// 12-15. CogCanvas (arxiv 2601.00821) reports verbatim deletion
        /// beats LLM-summary 19%→93% on fact-preservation in coaching dialog.
        /// The tool descriptions count against the same window: the tool set
        /// is cut to the attempt's `toolTokenBudget` and its size is added to
        /// the fixed prefix the compactor budgets around. Tool results get
        /// what is left after the reply's reserve (`toolOutputBudget`). These
        /// sizes hold for a fresh session; a reused one is sized from its
        /// ledger instead (`runStream`).
        @available(iOS 26, *)
        static func makePlan(
            services: AIProviderServices,
            messages: [ChatTurn],
            systemPrompt: String,
            tools allTools: [ToolSpec],
            attempt: AppleContextCompactor.Attempt
        ) async -> TurnPlan {
            let composed = await MainActor.run {
                AssistantSystemPrompt.appleInstructions(fromComposed: systemPrompt, settings: services.settingsManager.settings)
            }
            let isChatTurn = systemPrompt.contains(AssistantSystemPrompt.Composed.cacheSplitMarker)
            let fitting = await fittingTools(isChatTurn ? allTools : [], for: messages, budget: attempt.toolTokenBudget, services: services)
            let prefix = await measuredPrefix(composed: composed, tools: fitting, question: messages.last, attempt: attempt)
            let (tools, toolTokens, instructions, fixedTokens) = (fitting.tools, prefix.toolTokens, prefix.instructions, prefix.fixedTokens)
            let transcript = attempt.keepsHistory
                ? AppleContextCompactor.compactedPromptInput(messages: messages, systemPromptTokens: fixedTokens)
                : Array(messages.suffix(1))
            let budget = AppleContextCompactor.toolOutputBudget(
                fixedTokens: fixedTokens, transcriptTokens: AppleContextCompactor.transcriptTokens(transcript)
            )
            let allowance = AppleContextCompactor.ToolOutputAllowance(remaining: budget, perCallCap: attempt.toolOutputCap)
            return TurnPlan(
                instructions: instructions, tools: tools, transcript: transcript,
                allowance: allowance, toolTokens: toolTokens, prefixTokens: fixedTokens, allToolCount: allTools.count,
                isChatTurn: isChatTurn, previousExchange: AppleExchange.before(latestQuestionIn: messages),
                latestQuestionID: messages.last { $0.role == .user }?.id, services: services
            )
        }

        /// The tools most relevant to the question that fit `budget`, and
        /// their estimated token cost. The schema arrives in name order, so
        /// it is ranked against the latest user turn (plus the one before,
        /// for follow-ups like "and the night before?") first; the window
        /// holds only a few tool descriptions, and the first few by name
        /// would rarely be the ones the question needs. A question that names
        /// none of its tool's words gets that tool from `QuestionSubjectModel`,
        /// when that is sure. Not while a workout is live: "what's my pace"
        /// then means this workout, and the model only knows finished ones.
        /// Cloud-only tools (`CompactToolRouter.cloudOnlyToolNames`) are left out.
        @available(iOS 26, *)
        private static func fittingTools(
            _ allTools: [ToolSpec],
            for messages: [ChatTurn],
            budget: Int,
            services: AIProviderServices
        ) async -> (tools: [ToolSpec], tokens: Int) {
            let tools = allTools.filter { !CompactToolRouter.cloudOnlyToolNames.contains($0.name) }
            let fitting = { ToolRetriever.fitting($0, budget: budget, cost: AppleToolCatalog.estimatedTokens(for:)) }
            let byWords = ToolRetriever.ranked(for: relevanceQuery(from: messages), tools: tools)
            let question = messages.last { $0.role == .user }?.text ?? ""
            let workoutIsLive = services.liveWorkoutBroker.currentSnapshot() != nil
            let subject = tools.isEmpty || workoutIsLive ? nil : await QuestionSubjectModel.forAppleTools.certainSubject(of: question)
            return fitting(ToolRetriever.ranked(byWords, ensuring: subject) { fitting($0).tools })
        }

        /// The latest user message and the user message before it.
        private static func relevanceQuery(from messages: [ChatTurn]) -> String {
            let userTexts = messages.filter { $0.role == .user }.suffix(2).map(\.text)
            return userTexts.reversed().joined(separator: " ")
        }
    #endif
}

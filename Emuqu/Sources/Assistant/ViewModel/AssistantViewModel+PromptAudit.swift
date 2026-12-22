// What the prompt audit records of a send: the conversation and tool rounds,
// and the tool list, in provider-agnostic shapes.

import Foundation

extension AssistantViewModel {
    // MARK: - Prompt-audit encoders
    //
    // Provider-agnostic serialisers used by the audit
    // hook in `runToolUseLoop`. We deliberately use these instead of
    // each provider's wire-format encoder because the audit's purpose
    // is "what did we ASK?" not "what did the API server receive?".
    // The provider's own transforms (cache markers, `<live_state>`
    // splice, Anthropic block-form) happen below this layer; the
    // audit captures the inputs handed across the boundary.

    /// The shapes the prompt-audit bundle serialises to. Local to the audit —
    /// deliberately not the wire types, so a provider-format change can't
    /// silently alter what the audit records.
    private struct AuditMessage: Encodable {
        let role: String
        let text: String
    }

    private struct AuditToolCall: Encodable {
        let name: String
        let arguments: String
        let result: String
    }

    private struct AuditToolRound: Encodable {
        let round: Int
        let calls: [AuditToolCall]
    }

    private struct AuditBundle: Encodable {
        let conversation: [AuditMessage]
        let toolRounds: [AuditToolRound]
    }

    static func auditEncodeMessages(_ outbound: [ChatTurn], toolRounds: [[ToolExchange]]) -> String {
        let bundle = AuditBundle(
            conversation: outbound.map {
                AuditMessage(role: $0.role == .user ? "user" : "assistant", text: $0.text)
            },
            toolRounds: toolRounds.enumerated().map { idx, round in
                AuditToolRound(
                    round: idx + 1,
                    calls: round.map {
                        AuditToolCall(name: $0.toolName, arguments: $0.inputJSON, result: $0.resultJSON)
                    }
                )
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = attempt("assistant.toolBundle.encode", { try encoder.encode(bundle) }),
              let s = String(data: data, encoding: .utf8) else { return "[encode failed]" }
        return s
    }

    static func auditEncodeTools(_ tools: [ToolSpec]) -> String {
        guard !tools.isEmpty else { return "" }
        struct AuditTool: Encodable {
            let name: String
            let description: String
        }
        // Full tool spec is huge; the audit page shows just name +
        // one-line description so the user can answer "which tools
        // did the model have access to?" without scrolling 30 KB.
        let summary = tools.map { spec in
            AuditTool(name: spec.name, description: spec.description)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = attempt("assistant.toolSummary.encode", { try encoder.encode(summary) }), let s = String(data: data, encoding: .utf8) {
            return s
        }
        return "[encode failed]"
    }
}

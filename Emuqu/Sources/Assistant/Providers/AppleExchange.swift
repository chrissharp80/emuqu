// A question and the Apple reply to it, as the session cache compares them.

import Foundation

/// A question and the Apple reply to it, as `AppleFoundationProvider`'s
/// session cache compares them: the question's turn id and the reply text,
/// trimmed. Equal only when the chat still holds exactly what the cached
/// session generated for exactly that question.
struct AppleExchange: Equatable, Sendable {
    let questionID: UUID
    let reply: String

    init(questionID: UUID, reply: String) {
        self.questionID = questionID
        self.reply = reply.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The question and Apple reply just before the latest question in
    /// `messages`, or nil when the turn before it is not an Apple reply to a
    /// question.
    static func before(latestQuestionIn messages: [ChatTurn]) -> AppleExchange? {
        let history = messages.dropLast()
        guard let reply = history.last, reply.role == .assistant, reply.providerID == .apple,
              let question = history.dropLast().last, question.role == .user else { return nil }
        return AppleExchange(questionID: question.id, reply: reply.text)
    }
}

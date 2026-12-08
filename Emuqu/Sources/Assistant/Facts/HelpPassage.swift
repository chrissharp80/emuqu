import Foundation

/// The Help Center text Apple's model answers a general question from. Left
/// to its own knowledge it gets them wrong (it has said adults need 6 to 8
/// hours of deep sleep).
@MainActor
enum HelpPassage {
    nonisolated static let notCovered = "NOT IN HELP"
    private static let articleLimit = 4_000

    /// The articles nearest an English question, as many as `count`; nil for a
    /// message that isn't a question or that no article touches.
    static func passage(for message: String, count: Int = 2) -> String? {
        guard QuestionSubjectModel.isEnglish(message), isQuestion(message) else { return nil }
        let articles = HelpContent.englishCategories().flatMap(\.articles).map {
            ToolSpec(name: "\($0.title) \($0.summary)", description: $0.readableText, inputSchema: .init(properties: [:], required: []))
        }
        let found = ToolRetriever.search(message, in: articles, limit: count)
        return found.isEmpty ? nil : found.map { String($0.description.prefix(articleLimit)) }.joined(separator: "\n\n")
    }

    nonisolated static func isQuestion(_ message: String) -> Bool {
        message.contains("?") || message.lowercased().starts(with: #/(?:hey |so |ok )?(?:what|how|why|when|where|which|who|is|are|does|do|can|will|should)(?:'?s)?\b/#)
    }

    /// An answer may be shown when it came from the text: it doesn't say the
    /// text lacks it, and every number in it is there.
    nonisolated static func supports(_ answer: String, passage: String) -> Bool {
        let stated = answer.matches(of: #/\d+(?:[.:]\d+)*/#).map { String($0.output) }
        let given = Set(passage.matches(of: #/\d+(?:[.:]\d+)*/#).map { String($0.output) })
        return !answer.isEmpty && !answer.localizedCaseInsensitiveContains(notCovered) && stated.allSatisfy(given.contains)
    }
}

import Foundation
import NaturalLanguage

/// Whether a model's rewording of an app-written answer may be shown.
enum RecordWording {
    /// It states the same numbers in the same order, the same days, and no
    /// noun, verb or describing word the answer doesn't have. Anything else,
    /// and the app's own sentence is shown: a model has put the question's day
    /// in place of "last night", and turned "averaged 74 over 27 nights" into
    /// "you tagged alcohol on 27 nights".
    static func keepsTheFacts(_ worded: String, of answer: String) -> Bool {
        numbers(in: worded) == numbers(in: answer) && days(in: worded) == days(in: answer) && content(of: worded).isSubset(of: content(of: answer).union(words(in: answer)))
    }

    private static func numbers(in text: String) -> [String] {
        text.matches(of: #/[+\-]?\d+(?:[.:]\d+)*/#).map { String($0.output) }
    }

    /// The words that place an answer in time, as the app's sentences write them.
    private static func days(in text: String) -> Set<String> {
        let words = #/last night|this morning|yesterday|today|the night you woke|(?:mon|tue|wed|thu|fri|sat|sun)[a-z]*|(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]* \d/#
        return Set(text.lowercased().matches(of: words).map { String($0.output) })
    }

    private static func words(in text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter }.map(String.init))
    }

    /// The words that carry meaning, by their dictionary form; "be" and "have" in any form carry none.
    private static func content(of text: String) -> Set<String> {
        let lowered = text.lowercased()
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        tagger.string = lowered
        tagger.setLanguage(.english, range: lowered.startIndex ..< lowered.endIndex)
        var found: Set<String> = []
        tagger.enumerateTags(in: lowered.startIndex ..< lowered.endIndex, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace, .omitPunctuation]) { tag, range in
            let lemma = tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue ?? String(lowered[range])
            let isContent = tag.map { [.noun, .verb, .adjective, .adverb, .otherWord].contains($0) } ?? true
            if isContent, lowered[range].contains(where: \.isLetter), !["be", "have"].contains(lemma) { found.insert(lemma) }
            return true
        }
        return found
    }
}

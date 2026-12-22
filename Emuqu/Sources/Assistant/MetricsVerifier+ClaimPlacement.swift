// Whether a claim is about the current value: ranges and deltas after it, and the
// time, target and referent words in its clause and the structure around it.

import Foundation
import os

extension MetricsVerifier {
    /// Whether `pattern` matches in the sentence holding `range` or in the
    /// structure around it (`enclosingStructure`): a "## Sleep on Nov 25"
    /// heading places the bullets under it as that night's sleep. With
    /// `throughClause`, the sentence is read only up to the end of the
    /// clause holding `range` (`clauseEnd`).
    static func sentence(
        containing range: Range<String.Index>, in text: String, matches pattern: String, throughClause: Bool = false
    ) -> Bool {
        let claim = NSRange(range, in: text)
        let structure = enclosingStructure(of: claim, in: text as NSString)
        let sentence = sentenceRange(containing: claim, in: structure.text)
        let end = throughClause ? clauseEnd(after: claim, in: sentence, ns: structure.text) : NSMaxRange(sentence)
        let span = NSRange(location: sentence.location, length: end - sentence.location)
        return anyMatches([pattern], in: structure.text, scopes: [span] + structure.scopes)
    }

    /// True when the words right after a claim make its number one end of a
    /// range, a clock time, a minute mark or a difference rather than a
    /// reading: "TSB -10 to -30", "ACWR 0.8-1.3", "recovery of 2:00",
    /// "recovery 2' jog", "your HR is 12 bpm higher", "your power is 20 W
    /// down on the first rep", "you slept 1 hour longer". Correcting such a
    /// number to the live value would make the sentence false. A slash before
    /// 10 or 100 names the score's scale ("recovery 85/100"), not the other
    /// end of a range, so that claim is still checked.
    static func isRangeOrDelta(after claim: NSRange, in ns: NSString) -> Bool {
        let tail = NSRange(location: NSMaxRange(claim), length: ns.length - NSMaxRange(claim))
        return DebugLogger.compiledPattern(notAReadingAfter, options: [.caseInsensitive])?
            .firstMatch(in: ns as String, options: [.anchored], range: tail) != nil
    }

    private static let notAReadingAfter = "(?:" + [
        #"\s*(?:[-–—]|/(?!\s*10{1,2}\b)|to|or)\s*[-−+]?\d"#,
        #"\s*:\d"#,
        #"\s*['’′″"]"#,
        #"(?:\s*(?:points?|pts?|bpm|beats?|ms|w|watts?|%|percent|h|hrs?|hours?|m|mins?|minutes?))?"#
            + #"\s+(?:higher|lower|more|less|fewer|better|worse|faster|slower|longer|shorter|above|below|ahead|behind|times)\b"#,
        #"(?:\s*(?:points?|pts?|bpm|beats?|ms|w|watts?|%|percent|h|hrs?|hours?|m|mins?|minutes?))?"#
            + #"\s+(?:up|down)(?=\s+(?:from|on|over|vs|versus|compared|since|by)\b|\s*[.,;!?]|\s*$)"#
    ].joined(separator: "|") + ")"

    /// False when the sentence holding the claim places it in the past, in a
    /// comparison, or in a target: "recovery 3 days ago was 55", "your
    /// average HR is 140 bpm", "keep your HR 150 bpm or lower". Every check
    /// compares against the latest value only, so those sentences would be
    /// rewritten into something false.
    ///
    /// Only the sentence up to the end of the claim's own clause is read. A
    /// marker in a later clause is about another number: the prompt's own
    /// headline "Recovery 72, slightly down from 76 yesterday" states today's
    /// value first and must still be checked. A marker before the claim
    /// ("Yesterday, recovery was 55") still applies to it.
    ///
    /// For an overnight value "last night" is now: "your RMSSD last night was
    /// 48 ms" and "last night you slept 6 hours" are claims about the night
    /// the check reads.
    ///
    /// The clause must also be about the entity the check reads. A nap, a
    /// quick or live reading, or a workout has its own RMSSD and its own
    /// sleep, so a number placed on one of them is not the overnight value;
    /// sleep or rest is not the live workout; and a value the user reported
    /// or another device showed is theirs to state. When the clause names
    /// another referent the claim is left as written.
    ///
    /// The sentence is not the whole of what places a claim. The structure
    /// around it does too (`enclosingStructure`): the heading or bold label
    /// over it, the lead-in its list or table hangs from, the items it is
    /// nested under, its table column's header and row label, and the line
    /// before when a sentence wraps. A time or a referent named in any of
    /// them leaves the claim as written: "Night before (Nov 25)" over "-
    /// Recovery score: 55" says the 55 is not today's. The structure names a
    /// target by a noun that names one, a condition or a time ahead
    /// (`sectionTargetMarkers`); the other small words of a sentence ("plan",
    /// "try", "not") read there would leave every number under a "## Training
    /// plan" heading unchecked.
    static func isAboutTheCurrentValue(_ range: NSRange, in ns: NSString, referent: ClaimReferent) -> Bool {
        let place = claimPlace(range, in: ns)
        let times = referent == .overnight ? [earlierTimeMarkers] : [earlierTimeMarkers, lastNightMarker]
        let referents = otherReferentMarkers(referent) + [reportedElsewhereMarkers]
        return !anyMatches(times + [targetMarkers] + referents, in: place.text, scopes: clauseWithoutScale(place.clause, claim: range, in: place.text))
            && !anyMatches(times + [sectionTargetMarkers] + referents, in: place.text, scopes: place.structure)
    }

    /// What places the claim at `range`: the text the scopes index (soft
    /// wraps joined), the claim's clause up to its own end, and the
    /// structure around it (`enclosingStructure`).
    private static func claimPlace(_ range: NSRange, in ns: NSString) -> (text: NSString, clause: NSRange, structure: [NSRange]) {
        let structure = enclosingStructure(of: range, in: ns)
        let sentence = sentenceRange(containing: range, in: structure.text)
        let clause = NSRange(location: sentence.location, length: clauseEnd(after: range, in: sentence, ns: structure.text) - sentence.location)
        return (structure.text, clause, structure.scopes)
    }

    /// The words that put a claim on another thing than `referent`. Training
    /// load is a day's value, so a nap, a workout or "this morning" does not
    /// move it.
    private static func otherReferentMarkers(_ referent: ClaimReferent) -> [String] {
        switch referent {
        case .live: [notTheWorkoutMarkers]
        case .trainingLoad: []
        case .overnight: [notTheOvernightMarkers]
        }
    }

    /// Whether the claim at `range` is placed at now by its own clause or the
    /// structure around it: "Your TSB today is -30", "RMSSD now 25 ms", a
    /// "## Today" heading. For an overnight value "last night" is now too.
    /// When the user's turn asks about another time, only these claims are
    /// checked (`appStateDiscrepancies`).
    static func isPlacedAtNow(_ range: NSRange, in ns: NSString, overnight: Bool) -> Bool {
        let place = claimPlace(range, in: ns)
        return anyMatches([overnight ? overnightNowMarkers : nowMarkers], in: place.text, scopes: [place.clause] + place.structure)
    }

    /// The clause with the score's own scale right after the claim left out:
    /// in "Recovery 5/10" the "5/10" is a score on its scale
    /// (`isRangeOrDelta`, `statedScale`), not a date, so it is not read as
    /// another day. The rest of the clause is still read on both sides.
    private static func clauseWithoutScale(_ clause: NSRange, claim: NSRange, in ns: NSString) -> [NSRange] {
        let end = NSMaxRange(claim)
        guard let scale = DebugLogger.compiledPattern(#"\s*/\s*(?:10|100)\b"#, options: [])?
            .firstMatch(in: ns as String, options: [.anchored], range: NSRange(location: end, length: ns.length - end)),
            end >= clause.location, NSMaxRange(scale.range) <= NSMaxRange(clause) else { return [clause] }
        let after = NSMaxRange(scale.range)
        return [NSRange(location: clause.location, length: end - clause.location), NSRange(location: after, length: NSMaxRange(clause) - after)]
    }

    /// Whether any of `patterns` matches inside any of `scopes` of `ns`.
    private static func anyMatches(_ patterns: [String], in ns: NSString, scopes: [NSRange]) -> Bool {
        patterns.contains { pattern in
            guard let regex = DebugLogger.compiledPattern(pattern, options: [.caseInsensitive]) else { return false }
            return scopes.contains { regex.firstMatch(in: ns as String, range: $0) != nil }
        }
    }

    /// Where the clause holding `range` ends: the first clause separator
    /// after it in `sentence`, else the sentence end.
    private static func clauseEnd(after range: NSRange, in sentence: NSRange, ns: NSString) -> Int {
        let tail = NSRange(location: NSMaxRange(range), length: max(0, NSMaxRange(sentence) - NSMaxRange(range)))
        let separator = DebugLogger.compiledPattern(clauseSeparators, options: [.caseInsensitive])?
            .firstMatch(in: ns as String, range: tail)
        return separator?.range.location ?? NSMaxRange(sentence)
    }

    /// The sentence that holds `range`, by Foundation's sentence rules (which
    /// do not split "17.2"). Falls back to the match itself.
    private static func sentenceRange(containing range: NSRange, in ns: NSString) -> NSRange {
        var found = range
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.bySentences, .substringNotRequired]) { _, sentence, _, stop in
            guard NSLocationInRange(range.location, sentence) else { return }
            found = NSUnionRange(sentence, range)
            stop.pointee = true
        }
        return found
    }
}

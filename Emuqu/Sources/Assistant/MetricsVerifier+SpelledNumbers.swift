// Spelled-number normalisation for voice replies, and mapping a correction's
// range back from the digit-form copy to the original text.

import Foundation
import os

extension MetricsVerifier {
    // MARK: - Spelled-number normalisation (voice-mode discrepancy capture)
    //
    // The verifier's main regexes look for digit characters
    // (`\d+(?:\.\d+)?`). In voice mode the AI replies conversationally
    // — "TSB negative thirty-one point seven" — and zero digits appear, so
    // the checks run on `SpelledNumberNormalizer`'s digit-form copy of the
    // reply and each correction is mapped back to the original text.

    /// Returns `text` with sequences like "negative thirty-one point
    /// seven" rewritten to "-31.7" (`SpelledNumberNormalizer`). Idempotent:
    /// digit-form text passes through unchanged. Case-insensitive.
    static func normalizeSpelledNumbers(_ text: String) -> String {
        SpelledNumberNormalizer.normalizeWithRewrites(text).text
    }

    /// `discrepancy` with its range moved from the normalized text to the
    /// original. A claim that covers a rewritten number covers all of the
    /// words it came from, so "negative thirty-one point seven" is replaced
    /// whole.
    static func remap(
        _ discrepancy: Discrepancy,
        from normalized: String,
        to original: String,
        rewrites: [SpelledNumberNormalizer.Rewrite]
    ) -> Discrepancy? {
        let inNormalized = NSRange(discrepancy.range, in: normalized)
        let start = SpelledNumberNormalizer.originalOffset(of: inNormalized.location, rewrites: rewrites, snapToEnd: false)
        let end = SpelledNumberNormalizer.originalOffset(of: NSMaxRange(inNormalized), rewrites: rewrites, snapToEnd: true)
        guard let range = Range(NSRange(location: start, length: end - start), in: original) else {
            debugLog("[MetricsVerifier] dropped a \(discrepancy.metric) correction: its range did not map back to the reply", level: .warning)
            return nil
        }
        return Discrepancy(
            metric: discrepancy.metric, claimed: discrepancy.claimed, actual: discrepancy.actual,
            absoluteDelta: discrepancy.absoluteDelta, range: range, sensitivity: discrepancy.sensitivity
        )
    }
}

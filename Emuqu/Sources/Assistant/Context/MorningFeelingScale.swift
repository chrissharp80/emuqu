// The words for the 1-5 morning-feeling rating.

import Foundation

/// The 1–5 morning-feeling rating's words, as the rating control writes it.
enum MorningFeelingScale {
    /// The words for ratings 1 through 5.
    static let labels = ["Terrible", "Poor", "OK", "Good", "Great"]

    /// The word for `rating`; nil (logged) for a stored rating outside 1–5,
    /// which the rating control never writes. The stored value is untouched.
    static func label(for rating: Int) -> String? {
        guard labels.indices.contains(rating - 1) else {
            debugLog("[MorningFeelingScale] stored feeling \(rating) is outside 1–5; shown without a label", level: .info)
            return nil
        }
        return labels[rating - 1]
    }
}

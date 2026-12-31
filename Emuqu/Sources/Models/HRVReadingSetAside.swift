// Why the score left a reading's HRV out.

import Foundation
import UIKit

/// Why the score left a night's HRV reading out
/// (`HRVDataQuality.scoresHRVAtBaseline`). Nil from `init` when the reading
/// was used.
enum HRVReadingSetAside: Equatable, Sendable {
    /// `.insufficient`: the recording was too short or too noisy to trust.
    case tooShortOrNoisy
    /// `.preSleep`: the recording did not overlap sleep.
    case beforeSleep

    init?(_ quality: HRVDataQuality?) {
        guard HRVDataQuality.scoresHRVAtBaseline(quality) else { return nil }
        self = quality == .preSleep ? .beforeSleep : .tooShortOrNoisy
    }

    /// The reason when the score replaced the reading with the baseline: set
    /// aside, and a baseline there to stand in. With no baseline the score
    /// uses the reading as recorded, so nil.
    static func replacedByBaseline(_ quality: HRVDataQuality?, baselineKnown: Bool) -> HRVReadingSetAside? {
        baselineKnown ? HRVReadingSetAside(quality) : nil
    }
}

// One pause in a recorded workout.

import Foundation

/// One pause in a recorded workout, as `PauseTimeline.Span` records it.
struct WorkoutPauseSpan: Codable, Equatable, Sendable {
    /// The active (pause-excluded) second the pause began at.
    let atElapsed: Int
    /// The pause's wall-clock length in seconds.
    let seconds: Double

    /// A recording's pauses for `WorkoutMetadata.pauseSpans`; nil when there
    /// were none.
    static func spans(of timeline: PauseTimeline) -> [WorkoutPauseSpan]? {
        let spans = timeline.spans.map { WorkoutPauseSpan(atElapsed: $0.atElapsed, seconds: $0.seconds) }
        return spans.isEmpty ? nil : spans
    }
}

// Apple's cumulative reply snapshots as text deltas, a sentence at a time.

import Foundation

/// Turns Apple's cumulative reply snapshots into text deltas, a complete
/// sentence or line at a time. The unfinished tail is held back until it
/// is finished or the reply ends; `finish()` then shows it, unless the
/// reply ran into the token cap mid-sentence (`AppleReplyTrimmer.finalText`).
struct AppleReplyRelay {
    /// The text yielded so far.
    private(set) var shown = ""
    private var latest = ""
    private let emit: (String) -> Void

    init(emit: @escaping (String) -> Void) {
        self.emit = emit
    }

    mutating func receive(_ snapshot: String) {
        latest = snapshot
        show(AppleReplyTrimmer.completePrefix(of: snapshot))
    }

    /// Everything the model generated, including a tail `finish()` dropped.
    var generated: String {
        latest
    }

    /// Shows the rest of the reply.
    mutating func finish() {
        show(AppleReplyTrimmer.finalText(latest))
    }

    /// Yields what `text` adds past the length already shown. Snapshots
    /// normally extend the shown text, and then that is exactly the new part.
    /// The chat appends deltas and cannot retract one, so a snapshot that
    /// rewrote text already shown cannot be shown as written: only what lies
    /// past the shown length is added, and nothing is repeated.
    private mutating func show(_ text: String) {
        guard text.count > shown.count else { return }
        let delta = String(text.dropFirst(shown.count))
        emit(delta)
        shown += delta
    }
}

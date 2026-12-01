import Foundation

// The collector's work, by job. Each coordinator is built once, in
// `RRCollector`, over the parts it uses; callers name the job they ask for.

extension RRCollector {
    /// The review card's Discard: the night saved for review leaves the
    /// archive and the baseline first, while `currentSession` still names it,
    /// and a strap download the review held is set aside from the automatic
    /// merges (`setAsideDeclinedDownload`); then the review state is cleared.
    /// When the night could not leave the archive the review stays as it
    /// was, with the error shown, and this returns false.
    @discardableResult
    func rejectSession() async -> Bool {
        guard morning.discardReviewArchivedSession() else { return false }
        morning.setAsideDeclinedDownload()
        await morning.rejectSession()
        return true
    }

    /// Whether morning processing fetches the strap's own recording.
    enum DeviceFetchPolicy {
        /// Fetch the strap's internal recording (the default).
        case automatic
        /// Skip it: the user asked for streaming-only analysis.
        case skipByUser
    }
}

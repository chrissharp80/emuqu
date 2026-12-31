// The dashboard's feedback chip. Small inline pill: 😊 "Felt good · Edit", or
// "Tap how you feel" when unset. Reads / writes the same `morningFeeling` field
// on the overnight session that the pre-score prompt captures, so the heatmap on
// Trends, the assistant and the dashboard chip all read the same answer.

import SwiftUI

extension DashboardV2View {
    @ViewBuilder
    var feedbackChipSection: some View {
        if let session = latestOvernightComplete {
            DashboardMorningFeelingChip(session: session) { value, tags in
                applyMorningFeeling(value: value, tags: tags, session: session)
            }
        }
    }

    /// Only the feeling is written, onto the archived copy: the dashboard's
    /// copy can predate a score or sleep update.
    /// The archive write runs off the main actor; a failure shows a toast so
    /// the user knows to answer again.
    func applyMorningFeeling(value: Int, tags: [MorningFeelingTag], session: HRVSession) {
        let feelingTags = tags.isEmpty ? nil : tags
        let id = session.id
        let archive = collector.archive
        Task {
            let saved = await Task.detached {
                Self.storeMorningFeeling(value, tags: feelingTags, id: id, archive: archive)
            }.value
            guard !saved else { return }
            toast = ToastPayload(
                glyph: "exclamationmark.triangle",
                message: String(localized: "Couldn't save how you felt. Try again.", bundle: LanguageManager.appBundle),
                tint: AppTheme.alert
            )
        }
    }

    /// Returns false when the write failed. Written to the session that
    /// holds the night now (`SessionArchive.archivedId(of:)`): a recording
    /// folded into a night already archived, or a duplicate retired while the
    /// card was shown, takes the answer on the night that kept it.
    nonisolated private static func storeMorningFeeling(_ value: Int, tags: [MorningFeelingTag]?, id: UUID, archive: SessionArchive) -> Bool {
        do {
            try archive.update(archive.archivedId(of: id)) { stored in
                stored.morningFeeling = value
                stored.morningFeelingTags = tags
            }
            return true
        } catch {
            debugLog("[Dashboard] Morning feeling not persisted for \(id.uuidString.prefix(8)): \(error.localizedDescription)", level: .warning)
            return false
        }
    }
}

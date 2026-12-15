import CoreLocation
import SwiftUI

// The editable surface, pack and poles of a saved walk, hike or run.

extension FitnessPostSummaryView {
    /// Shown for a walk, hike or run once it is in the archive: an unsaved
    /// workout has no archived copy to write the tags to.
    @ViewBuilder
    var effortTagsSection: some View {
        if let sport = session.workoutMetadata?.sport, sport.takesEffortTags, !isNotSavedYet, !isNotArchived {
            WorkoutEffortTagsCard(
                stored: session.workoutMetadata?.effortTags ?? WorkoutEffortTags(),
                isImperial: units.resolved == .imperial,
                save: { tags in await saveEffortTags(tags) }
            )
        }
    }

    /// Writes the tags into the archived copy off the main actor, as the
    /// feeling is saved, and remembers a chosen surface for where the
    /// workout started (`WorkoutSurfaceMemory`). Cleared tags are stored as
    /// answered-empty, not removed, so an older build's copy from iCloud,
    /// which carries none, does not bring the old ones back
    /// (`CloudSessionPayload.restoringLocalOnlyFields`).
    func saveEffortTags(_ tags: WorkoutEffortTags) async -> Bool {
        let archive = dependencies.storage.sessionArchive
        let id = session.id
        let start = track.first.map { (latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) }
        let updated = await Task.detached(priority: .userInitiated) {
            Self.persistEffortTags(tags, id: id, archive: archive, start: start)
        }.value
        guard let updated else { return false }
        refreshedSession = updated
        collector.archiveSignal.notifyChanged()
        return true
    }

    /// Nil when nothing was written: no archived copy, or one without
    /// workout metadata to hold the tags.
    nonisolated private static func persistEffortTags(
        _ tags: WorkoutEffortTags, id: UUID, archive: SessionArchive, start: (latitude: Double, longitude: Double)?
    ) -> HRVSession? {
        do {
            let updated = try FitnessSummaryCards.updateArchived(id, in: archive) { stored in
                stored.workoutMetadata?.effortTags = tags
            }
            guard let updated, updated.workoutMetadata != nil else { return nil }
            if let surface = tags.surface, let start {
                WorkoutSurfaceMemory.app.remember(surface, at: .init(latitude: start.latitude, longitude: start.longitude))
            }
            return updated
        } catch {
            debugLog("[WorkoutEffortTags] save failed: \(error)", level: .warning)
            return nil
        }
    }
}

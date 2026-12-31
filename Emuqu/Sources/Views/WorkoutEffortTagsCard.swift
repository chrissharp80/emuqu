import SwiftUI

/// The surface, pack and poles of a saved walk, hike or run, editable on its
/// summary. Each change is handed to `save`; one that was not saved is
/// undone on the card and says so, so the card never shows tags the archive
/// does not hold.
struct WorkoutEffortTagsCard: View {
    /// The tags the archived copy holds; the card follows them as they change.
    let stored: WorkoutEffortTags
    let isImperial: Bool
    /// Writes the tags; false when they were not saved.
    let save: (WorkoutEffortTags) async -> Bool

    @State private var draft = WorkoutEffortTags()
    @State private var saveFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Surface, pack and poles", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            WorkoutEffortTagsPicker(tags: $draft, isImperial: isImperial)
            if saveFailed { failureNote }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground)
        .cornerRadius(12)
        .onAppear { draft = stored }
        .onChange(of: stored) { _, newValue in draft = newValue }
        .onChange(of: draft) { _, newValue in commit(newValue) }
        .accessibilityIdentifier("fitness.summary.effortTags")
    }

    private var failureNote: some View {
        Text(String(localized: "Couldn't save that change. Try again.", bundle: LanguageManager.appBundle))
            .font(.footnote)
            .foregroundStyle(.orange)
    }

    /// Writes a change the user made; the card's own copy of `stored` is no
    /// change.
    private func commit(_ tags: WorkoutEffortTags) {
        guard tags != stored else { return }
        Task {
            let saved = await save(tags)
            saveFailed = !saved
            if !saved { draft = stored }
        }
    }
}

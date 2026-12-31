import CoreLocation
import SwiftUI

/// The start screen's effort-tag row for a walk, hike or run
/// (`WorkoutEffortTagsPicker`). When the phone knows where the user is, the
/// surface chosen there before is picked already
/// (`WorkoutSurfaceMemory`); the user can change or clear it.
struct WorkoutEffortTagsRow: View {
    @Environment(\.dependencies) private var dependencies
    @Bindable var plan: WorkoutPlanModel

    var body: some View {
        WorkoutEffortTagsPicker(tags: $plan.effortTags, isImperial: UnitsPreferenceStore.current.resolved == .imperial)
            .task { suggestRememberedSurface() }
    }

    /// At most once per workout, and only while no surface is picked: a
    /// location up to ten minutes old places the user well enough for a
    /// 500 m square.
    private func suggestRememberedSurface() {
        guard !plan.surfaceSuggested, plan.effortTags.surface == nil else { return }
        guard let here = dependencies.location.ambientLocationService.cachedLocation(maxAgeSec: 600) else { return }
        plan.surfaceSuggested = true
        plan.effortTags.surface = WorkoutSurfaceMemory.app.surface(near: here.coordinate)
    }
}

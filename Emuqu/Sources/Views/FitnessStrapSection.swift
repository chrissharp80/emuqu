import CoreLocation
import SwiftUI

/// The hero, recent-workout and workout-history surfaces on the fitness
/// tab.
///
/// Deliberately NOT a `View`: it returns view trees into the host view's
/// body, so SwiftUI identity, animation and `@State` stay the host's; the
/// snapshot suite pins that.
@MainActor
struct FitnessStrapSection {
    let collector: RRCollector
    let archiveSignal: ArchiveSignal
    let units: UnitsPreference
    let trainingCache: TrainingMetricsCache
    /// Read for the training-load pause (integration off or a break).
    let settings: UserSettings

    /// Date helpers and the delete request stay owned by the view and arrive
    /// as closures — they read view state this type does not hold.
    /// `requestDeleteWorkout` only asks: the view confirms before deleting.
    let recentWorkoutEntries: () -> [SessionArchiveEntry]
    let withinDays: (Date, Int) -> Bool
    let relativeDate: (Date) -> String
    let formattedDate: (Date) -> String
    let requestDeleteWorkout: (UUID) -> Void

    // `HeapBinding`: a `Binding` would carry each session inline.
    @HeapBinding var lastCompletedSession: HRVSession?
    @HeapBinding var latestWorkoutSession: HRVSession?
    /// The newest workout's decoded GPS route, loaded with it, for the hero's
    /// trace.
    @Binding var latestWorkoutRoute: [CLLocation]
    /// The newest workout's file couldn't be read; the hero says so instead
    /// of spinning.
    @Binding var latestWorkoutLoadFailed: Bool
    @HeapBinding var selectedHistorySession: HRVSession?
    /// A tapped recent workout's file couldn't be read; the tab alerts.
    @Binding var recentWorkoutLoadFailed: Bool
    @Binding var meanHRR1m7d: HRRWeekMeans
}

// MARK: - Host accessor

// The strap and workout-history surfaces of the fitness tab.
// `strapSection` is rebuilt on each access from the
// view's live state, and every mutation travels back through a binding.

extension FitnessTabView {
    var strapSection: FitnessStrapSection {
        FitnessStrapSection(
            collector: collector,
            archiveSignal: archiveSignal,
            units: units,
            trainingCache: trainingCache,
            settings: settingsManager.settings,
            recentWorkoutEntries: { recentWorkoutEntries() },
            withinDays: { withinDays($0, $1) },
            relativeDate: { relativeDate($0) },
            formattedDate: { formattedDate($0) },
            requestDeleteWorkout: { pendingRecentDeleteId = $0 },
            lastCompletedSession: HeapBinding($lastCompletedSession),
            latestWorkoutSession: HeapBinding($latestWorkoutSession),
            latestWorkoutRoute: $latestWorkoutRoute,
            latestWorkoutLoadFailed: $latestWorkoutLoadFailed,
            selectedHistorySession: HeapBinding($selectedHistorySession),
            recentWorkoutLoadFailed: $recentWorkoutLoadFailed,
            meanHRR1m7d: $meanHRR1m7d
        )
    }

    func heroCard(latest: SessionArchiveEntry?) -> some View {
        strapSection.heroCard(latest: latest)
    }

    var trajectoryLinkCard: some View { strapSection.trajectoryLinkCard }

    func summaryTileGrid(entries: [SessionArchiveEntry]) -> some View {
        strapSection.summaryTileGrid(entries: entries)
    }

    func recentWorkoutsList(entries: [SessionArchiveEntry]) -> some View {
        strapSection.recentWorkoutsList(entries: entries)
    }
}

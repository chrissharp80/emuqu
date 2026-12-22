// The route-history card: today's pace and HR against earlier runs of the
// same saved route, and the off-main archive walk that builds the comparison.

import Charts
import CoreLocation
import MapKit
import MessageUI
import SwiftUI

extension FitnessSummaryCards {
    /// Route history baseline card. Shows today's
    /// pace + HR side-by-side with the average of past sessions on
    /// the same saved route, plus deltas. Reads
    /// `workoutMetadata.recognizedRouteName` (set on finalize) and
    /// walks the archive for prior sessions tagged with the same
    /// route. Renders nothing when (a) no route was bound, (b) this
    /// is the first run on the route, or (c) there's no usable
    /// pace/HR data on the prior sessions.
    ///
    /// Reads the `routeHistory` @State populated by
    /// `FitnessPostSummaryView.loadRouteHistorySummary()` instead of running the archive walk
    /// inline. While the async load is in flight `routeHistory` is nil,
    /// which renders the same nothing-at-all as the nil-summary cases
    /// above — no separate loading UI.
    @ViewBuilder
    var routeHistoryBaselineCard: some View {
        if let routeName = session.workoutMetadata?.recognizedRouteName,
           !routeName.isEmpty,
           let summary = routeHistory {
            routeHistoryBody(routeName, summary: summary)
        }
    }

    private func routeHistoryBody(_ routeName: String, summary: RouteHistorySummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            routeHistoryHeader(routeName, priorCount: summary.priorCount)
            if let row = summary.paceRow {
                routeHistoryRow(label: String(localized: "Pace", bundle: LanguageManager.appBundle), today: row.today, baseline: row.baseline, deltaCaption: row.deltaCaption)
            }
            if let row = summary.hrRow {
                routeHistoryRow(label: String(localized: "Avg HR", bundle: LanguageManager.appBundle), today: row.today, baseline: row.baseline, deltaCaption: row.deltaCaption)
            }
            if summary.unreadableWorkouts > 0 {
                routeHistoryUnreadableCaption(priorCount: summary.priorCount, unreadable: summary.unreadableWorkouts)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    func routeHistoryRow(label: String, today: String, baseline: String, deltaCaption: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(AppTheme.textPrimary)
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                routeHistoryValues(today: today, baseline: baseline)
                Text(deltaCaption)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textTertiary)
            }
        }
    }

    struct RouteHistorySummary {
        let priorCount: Int
        /// Workouts the walk could not read; whether they were on this route
        /// is unknowable, since the route name is only in the decoded session.
        let unreadableWorkouts: Int
        let paceRow: ComparisonRow?
        let hrRow: ComparisonRow?

        struct ComparisonRow {
            let today: String
            let baseline: String
            let deltaCaption: String
        }
    }

    /// Pure summary walk — static with explicit
    /// inputs so `FitnessPostSummaryView.loadRouteHistorySummary()` can run it off the main
    /// thread without capturing the view.
    nonisolated static func routeHistorySummary(
        routeName: String,
        session: HRVSession,
        unitsResolved: UnitsPreference,
        archive: SessionArchive
    ) -> RouteHistorySummary? {
        let prior = priorRuns(ofRoute: routeName, excluding: session.id, archive: archive)
        let candidates = prior.runs
        guard !candidates.isEmpty else { return nil }
        let baseline = RouteBaseline(priorRuns: candidates)
        return RouteHistorySummary(
            priorCount: candidates.count,
            unreadableWorkouts: prior.unreadableWorkouts,
            paceRow: paceComparisonRow(session: session, baseline: baseline, unitsResolved: unitsResolved),
            hrRow: hrComparisonRow(session: session, baseline: baseline)
        )
    }

    /// The prior runs a route comparison is made from, and how many workouts
    /// on the way could not be read.
    struct PriorRuns {
        let runs: [HRVSession]
        let unreadableWorkouts: Int
    }

    /// How many prior runs of a route the comparison uses.
    nonisolated static let routeComparisonRunLimit = 20

    /// The most recent `routeComparisonRunLimit` other workouts the route
    /// recogniser matched to the same named route, newest first. `entries` is
    /// newest first, so decoding stops once enough matches are found. A
    /// workout that cannot be read is counted, not skipped silently.
    nonisolated static func priorRuns(ofRoute routeName: String, excluding sessionId: UUID, archive: SessionArchive) -> PriorRuns {
        var runs: [HRVSession] = []
        var unreadable = 0
        for entry in archive.store.entries where entry.sessionType == .workout && entry.sessionId != sessionId {
            guard runs.count < routeComparisonRunLimit else { break }
            guard let run = archive.retrieveLightweightOrLog(entry.sessionId, caller: "FitnessSummaryCards.priorRuns") else {
                unreadable += 1
                continue
            }
            if run.workoutMetadata?.recognizedRouteName == routeName { runs.append(run) }
        }
        return PriorRuns(runs: runs.sorted { $0.startDate > $1.startDate }, unreadableWorkouts: unreadable)
    }

    /// Today's pace from this session's metadata, against the weighted baseline.
    nonisolated private static func paceComparisonRow(session: HRVSession, baseline: RouteBaseline, unitsResolved: UnitsPreference) -> RouteHistorySummary.ComparisonRow? {
        guard baseline.totalDistance > WorkoutFigureMinimums.paceMeters,
              let todayDist = session.workoutMetadata?.distanceMeters, todayDist > WorkoutFigureMinimums.paceMeters,
              let todayDur = session.activeWorkoutSeconds, todayDur > WorkoutFigureMinimums.rateSeconds
        else { return nil }
        let todayPaceSecPerKm = todayDur * 1_000.0 / todayDist
        let priorPaceSecPerKm = baseline.totalDuration * 1_000.0 / baseline.totalDistance
        return .init(
            today: unitsResolved.formatPace(secondsPerMeter: todayPaceSecPerKm / 1_000) ?? "—",
            baseline: unitsResolved.formatPace(secondsPerMeter: priorPaceSecPerKm / 1_000) ?? "—",
            deltaCaption: paceDeltaCaption(secPerKmDelta: todayPaceSecPerKm - priorPaceSecPerKm, unitsResolved: unitsResolved)
        )
    }

    /// Convert the per-km delta to the user's own pace unit before wording it.
    nonisolated private static func paceDeltaCaption(secPerKmDelta delta: Double, unitsResolved: UnitsPreference) -> String {
        let bundle = LanguageManager.appBundle
        let displayDelta = unitsResolved == .imperial ? delta * 1.609344 : delta
        let sec = abs(Int(displayDelta.rounded()))
        switch (unitsResolved == .imperial, displayDelta < 0) {
        case (true, true): return String(localized: "\(sec) s/mi faster than usual", bundle: bundle)
        case (true, false): return String(localized: "\(sec) s/mi slower than usual", bundle: bundle)
        case (false, true): return String(localized: "\(sec) s/km faster than usual", bundle: bundle)
        case (false, false): return String(localized: "\(sec) s/km slower than usual", bundle: bundle)
        }
    }

    /// Today's avg HR from samples, falling back to the session's mean HR.
    /// Zero readings (strap dropouts) are left out, as the baseline does.
    nonisolated private static func hrComparisonRow(session: HRVSession, baseline: RouteBaseline) -> RouteHistorySummary.ComparisonRow? {
        guard baseline.hrCount > 0 else { return nil }
        let todayHRSamples = (session.workoutMetadata?.samples ?? []).compactMap(\.heartRate).filter { $0 > 0 }
        let todayAvgHR = todayHRSamples.isEmpty
            ? session.meanHR
            : Double(todayHRSamples.reduce(0, +)) / Double(todayHRSamples.count)
        guard let todayAvgHR else { return nil }
        let priorAvgHR = baseline.hrSum / Double(baseline.hrCount)
        return .init(
            today: bpmText(todayAvgHR),
            baseline: bpmText(priorAvgHR),
            deltaCaption: hrDeltaCaption(todayAvgHR - priorAvgHR)
        )
    }

    nonisolated private static func bpmText(_ bpm: Double) -> String {
        String(localized: "\(Int(bpm.rounded())) bpm", bundle: LanguageManager.appBundle)
    }

    nonisolated private static func hrDeltaCaption(_ delta: Double) -> String {
        let bpm = abs(Int(delta.rounded()))
        return delta < 0
            ? String(localized: "\(bpm) bpm lower than usual", bundle: LanguageManager.appBundle)
            : String(localized: "\(bpm) bpm higher than usual", bundle: LanguageManager.appBundle)
    }
}

@MainActor
private func routeHistoryHeader(_ routeName: String, priorCount: Int) -> some View {
    HStack {
        Image(systemName: "arrow.triangle.2.circlepath")
            .foregroundStyle(AppTheme.primary)
        Text(String(localized: "On \(routeName)", bundle: LanguageManager.appBundle))
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AppTheme.textSecondary)
        Spacer()
        Text(String(localized: "vs your last \(priorCount)", bundle: LanguageManager.appBundle))
            .font(.caption)
            .foregroundStyle(AppTheme.textTertiary)
    }
}

/// Says the comparison is based on the runs read, and how many workouts
/// could not be read.
@MainActor
private func routeHistoryUnreadableCaption(priorCount: Int, unreadable: Int) -> some View {
    Text(String(localized: "Runs compared: \(priorCount). Workouts that couldn't be read: \(unreadable).", bundle: LanguageManager.appBundle))
        .font(.caption2)
        .foregroundStyle(AppTheme.textTertiary)
}

@MainActor
private func routeHistoryValues(today: String, baseline: String) -> some View {
    HStack(spacing: 6) {
        Text(today)
            .font(.subheadline.weight(.semibold))
        Text(String(localized: "/", bundle: LanguageManager.appBundle))
            .font(.caption)
            .foregroundStyle(AppTheme.textTertiary)
        Text(baseline)
            .font(.subheadline)
            .foregroundStyle(AppTheme.textSecondary)
    }
}

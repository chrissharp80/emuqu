// The summary tile grid: workout counts, the weekly load and the mean
// one-minute HRR over the last seven days.

import Charts
import CoreLocation
import SwiftUI

extension FitnessStrapSection {
    @ViewBuilder
    func summaryTileGrid(entries: [SessionArchiveEntry]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            summaryTile(title: String(localized: "Workouts (7d)", bundle: LanguageManager.appBundle), value: "\(entries.filter { withinDays($0.date, 7) }.count)")
            summaryTile(title: String(localized: "Workouts (30d)", bundle: LanguageManager.appBundle), value: "\(entries.filter { withinDays($0.date, 30) }.count)")
            weeklyLoadTile
            meanHRRTile
        }
    }

    /// computeWeeklyTrimp sums the daily effectiveLoad
    /// (power/HR TSS-preferred), same metric as the Load & Trajectory weekly
    /// card → "LOAD", not "TRIMP".
    private var weeklyLoadTile: some View {
        if TrainingLoadVisibility.isPaused(settings) {
            return summaryTile(
                title: String(localized: "Weekly LOAD", bundle: LanguageManager.appBundle),
                value: "—",
                note: String(localized: "Paused", bundle: LanguageManager.appBundle)
            )
        }
        let weeklyTrimp = computeWeeklyTrimp()
        return summaryTile(
            title: String(localized: "Weekly LOAD", bundle: LanguageManager.appBundle),
            value: weeklyTrimp.map { "\(Int($0.rounded()))" } ?? "—",
            note: weeklyTrimp == nil ? String(localized: "no workouts in 7d", bundle: LanguageManager.appBundle) : String(localized: "last 7 days", bundle: LanguageManager.appBundle)
        )
    }

    /// Reads the value computed off the render path in
    /// `loadWorkoutElevationTotals`.
    ///
    /// The mean is measured from the reference Settings has now
    /// (`HRRWeekMeans`); from the peak, the note says so.
    private var meanHRRTile: some View {
        let fromPeak = settings.hrrBaseline == .peak
        let meanHRR = meanHRR1m7d.mean(from: settings.hrrBaseline)
        return summaryTile(
            title: String(localized: "Mean HRR@1m", bundle: LanguageManager.appBundle),
            value: meanHRR.map { String(localized: "\(Int($0.rounded())) bpm", bundle: LanguageManager.appBundle) } ?? "—",
            note: Self.meanHRRNote(hasMean: meanHRR != nil, fromPeak: fromPeak)
        )
    }

    private static func meanHRRNote(hasMean: Bool, fromPeak: Bool) -> String {
        switch (hasMean, fromPeak) {
        case (true, false): String(localized: "last 7 days", bundle: LanguageManager.appBundle)
        case (false, false): String(localized: "no HRR captured 7d", bundle: LanguageManager.appBundle)
        case (true, true): String(localized: "last 7 days, from peak", bundle: LanguageManager.appBundle)
        case (false, true): String(localized: "none from peak in 7d", bundle: LanguageManager.appBundle)
        }
    }

    /// Sum of TRIMP across the last 7 days from the training-metrics cache.
    /// Returns nil when the cache is cold OR there are zero workouts in
    /// the window — distinct from "0 trimp" which would imply we recorded
    /// workouts but they all somehow had TRIMP=0.
    func computeWeeklyTrimp() -> Double? {
        let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: Date())
            ?? Date().addingTimeInterval(-7 * 24 * 3600)
        let samples = trainingCache.samplesSince(cutoff)
        let withWork = samples.filter { $0.trimp > 0 }
        guard !withWork.isEmpty else { return nil }
        return withWork.reduce(0.0) { $0 + $1.trimp }
    }

    func summaryTile(title: String, value: String, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
            Text(value)
                .font(.title2.weight(.semibold))
            if let note {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textTertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(AppTheme.cardBackground)
        .cornerRadius(12)
    }
}

// The Splits card: splits resolved to the user's distance unit off the main
// thread, and one row per split.

import Charts
import CoreLocation
import MapKit
import MessageUI
import SwiftUI
import UIKit

extension FitnessSummaryCards {
    /// `splits` is already resolved to the user's unit, so the unit label is
    /// worked out once here rather than per row.
    func splitsCard(_ resolved: ResolvedSplits) -> some View {
        let unitLabel = resolved.isMile
            ? String(localized: "mi", bundle: LanguageManager.appBundle)
            : String(localized: "km", bundle: LanguageManager.appBundle)
        return VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Splits", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            ForEach(resolved.splits, id: \.index) { split in
                splitRow(split, unitLabel: unitLabel)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// The splits the summary renders and the unit they are bucketed in.
    struct ResolvedSplits {
        let splits: [Split]
        let isMile: Bool
    }

    /// Bucket unit of stored splits from the LONGEST split: full splits are
    /// ~1 609 m (mile) or ~1 000 m (km), and the tail split is a partial of
    /// any length. Nil when there is no full split to tell by (a walk shorter
    /// than one split) — a lone 1.2 km partial could be either.
    nonisolated static func storedSplitsAreMiles(_ splits: [Split]) -> Bool? {
        let longest = splits.map(\.distanceMeters).max() ?? 0
        if longest > 1500 { return true }
        if longest >= 900 { return false }
        return nil
    }

    /// The splits the summary should render, in the user's unit. Stored
    /// splits are used when their bucket matches the preference; otherwise
    /// (or when the bucket can't be told) they are re-bucketed from the GPS
    /// track. Without a track (indoor) whatever is stored is kept. Runs once
    /// per load, off the main thread, not on every render.
    nonisolated static func resolveSplits(
        stored: [Split]?, track: [CLLocation], rrPoints: [RRPoint], startDate: Date, wantsMile: Bool
    ) -> ResolvedSplits? {
        let storedSplits = (stored ?? []).isEmpty ? nil : stored
        if let storedSplits, storedSplitsAreMiles(storedSplits) == wantsMile {
            return ResolvedSplits(splits: storedSplits, isMile: wantsMile)
        }
        let recomputed = track.isEmpty ? [] : WorkoutAnalyzer.computeSplits(
            track: track, rrPoints: rrPoints, startDate: startDate,
            splitDistanceMeters: wantsMile ? UnitConstants.metersPerMile : 1000.0
        )
        if !recomputed.isEmpty { return ResolvedSplits(splits: recomputed, isMile: wantsMile) }
        return storedSplits.map { ResolvedSplits(splits: $0, isMile: storedSplitsAreMiles($0) ?? wantsMile) }
    }

    /// `unitLabel` comes from the whole series (`ResolvedSplits.isMile`,
    /// resolved once by `splitsCard`), not this row: the LAST split is
    /// always partial (e.g. 400 m on a 3.95 mi walk binned by mile), and a
    /// per-row threshold would mislabel it "km".
    func splitRow(_ split: Split, unitLabel: String) -> some View {
        HStack {
            Text(verbatim: "\(unitLabel) \(split.index)")
                .foregroundStyle(AppTheme.textSecondary)
                .frame(width: 60, alignment: .leading)
            Spacer()
            splitPaceText(split)
            if let hr = split.averageHR {
                Text(String(localized: "\(Int(hr.rounded())) bpm", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                    .frame(width: 70, alignment: .trailing)
            }
        }
        .padding(.vertical, 2)
    }

    /// Pace is stored as sec/km; convert to sec/m for the units helper.
    @ViewBuilder
    private func splitPaceText(_ split: Split) -> some View {
        if let pace = split.averagePaceSecPerKm,
           let formatted = units.formatPace(secondsPerMeter: pace / 1_000) {
            Text(formatted)
                .font(.subheadline.monospacedDigit())
        }
    }
}

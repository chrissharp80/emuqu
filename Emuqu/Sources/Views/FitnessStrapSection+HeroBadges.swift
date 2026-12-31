// The hero's row of metric pills: peak HR, elevation, α1, training load
// (coloured by the hard-session band) and HRSS.

import Charts
import CoreLocation
import SwiftUI

extension FitnessStrapSection {
    /// A row of compact metric pills for the hero. Only renders the ones
    /// we actually have data for — short walks with no HR still get a
    /// clean hero instead of "— — —" placeholders.
    func heroBadgesRow(
        peakHR: String?,
        elevation: Double?,
        alpha1Avg: Double?,
        trimp: Double?,
        loadSource: WorkoutMetadata.TrainingLoadSource?,
        hrTSS: Double?
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            heroBadges(
                peakHR: peakHR, elevation: elevation, alpha1Avg: alpha1Avg,
                trimp: trimp, loadSource: loadSource, hrTSS: hrTSS
            )
        }
    }

    @ViewBuilder
    private func heroBadges(
        peakHR: String?,
        elevation: Double?,
        alpha1Avg: Double?,
        trimp: Double?,
        loadSource: WorkoutMetadata.TrainingLoadSource?,
        hrTSS: Double?
    ) -> some View {
        HStack(spacing: 8) {
            if let peakHR {
                heroBadge(icon: "heart.fill", label: peakHR, color: AppTheme.fitnessAccent)
            }
            if let elevation, elevation >= 5 {
                heroBadge(icon: "mountain.2.fill", label: units.formatElevation(meters: elevation), color: AppTheme.sage)
            }
            if let alpha1Avg {
                heroBadge(icon: "waveform.path.ecg", label: String(format: "α1 %.2f", locale: LanguageManager.appLocale, alpha1Avg), color: AppTheme.dustyRose)
            }
            if let trimp {
                loadBadge(trimp: trimp, loadSource: loadSource)
            }
            if let hrTSS {
                heroBadge(icon: "speedometer", label: String(format: "HRSS %ld", locale: LanguageManager.appLocale, Int(hrTSS.rounded())), color: AppTheme.fitnessAccent)
            }
        }
    }

    /// Load color is data-driven, not a fixed orange.
    /// Users read orange as "warning", so colouring every moderate session
    /// orange misleads. Only flips to amber for a genuinely
    /// fitness-accent palette as the rest of the badge row.
    ///
    /// This value is preferredTrainingLoad (power/HR
    /// TSS-preferred, every tier on the TSS scale), labelled by its source's
    /// `displayLabel` to match the post-summary tile.
    private func loadBadge(trimp: Double, loadSource: WorkoutMetadata.TrainingLoadSource?) -> some View {
        let trimpColor: Color = trimp >= Self.hardSessionLoad ? AppTheme.wongCaution : AppTheme.fitnessAccent
        let label = String(localized: "\(loadSource?.displayLabel ?? "LOAD") \(Int(trimp.rounded()))", bundle: LanguageManager.appBundle)
        return heroBadge(icon: "flame.fill", label: label, color: trimpColor)
    }

    /// Where a session counts as hard: the start of the hard band every
    /// load label uses (`TrainingLoadBands`). The badge shows the load on the
    /// TSS scale (100 = one hour at threshold) whatever its source.
    static let hardSessionLoad = TrainingLoadBands.hardFrom

    func heroBadge(icon: String, label: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.caption.weight(.semibold))
            Text(label).font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .foregroundStyle(color)
        .background(color.opacity(0.12))
        .clipShape(Capsule())
    }
}

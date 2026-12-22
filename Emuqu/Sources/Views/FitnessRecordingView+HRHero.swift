// The heart-rate hero card: current heart rate, its zone pill, peak and the
// spoken label.

import CoreLocation
import MapKit
import SwiftUI
import UIKit

extension FitnessRecordingView {
    var hrHeroCard: some View {
        let zone = HRZone.classify(hr: recorder.workoutHR.currentHR ?? 0, userMaxHR: userMaxHR)
        let zoneColor = zone?.color ?? AppTheme.fitnessAccent
        let hrText = recorder.workoutHR.currentHR.map(String.init) ?? "—"
        return VStack(spacing: 4) {
            hrHeroHeader(zone: zone, zoneColor: zoneColor)
            hrHeroReadout(hrText: hrText, zoneColor: zoneColor)
            peakHRLabel
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .background(hrHeroBackground(zoneColor))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(heartRateAccessibilityLabel(hrText: hrText, zone: zone, peakHR: recorder.workoutHR.peakHR))
        .accessibilityAddTraits(.updatesFrequently)
    }

    /// Full HR + zone + peak as a single VoiceOver utterance so the color
    /// of the zone pill isn't the only signal. VoiceOver users got "140"
    /// and nothing about Zone 3 of 5.
    private func heartRateAccessibilityLabel(hrText: String, zone: HRZone?, peakHR: Int) -> String {
        var parts: [String] = []
        if hrText == "—" {
            parts.append(String(localized: "Heart rate not available", bundle: LanguageManager.appBundle))
        } else {
            parts.append(String(localized: "Heart rate \(hrText) beats per minute", bundle: LanguageManager.appBundle))
        }
        if let zone {
            parts.append(zone.localizedLabel)
        }
        if peakHR > 0 {
            parts.append(String(localized: "peak \(peakHR)", bundle: LanguageManager.appBundle))
        }
        return parts.joined(separator: ", ")
    }

    /// Card ground for the HR hero, outlined in the current zone's colour.
    private func hrHeroBackground(_ zoneColor: Color) -> some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(AppTheme.cardBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(zoneColor.opacity(0.3), lineWidth: 1)
            )
    }

    private func hrHeroHeader(zone: HRZone?, zoneColor: Color) -> some View {
        HStack {
            Text(labels.heartRate)
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.textSecondary)
            Spacer()
            hrZonePill(zone: zone, zoneColor: zoneColor)
        }
    }

    @ViewBuilder
    private func hrZonePill(zone: HRZone?, zoneColor: Color) -> some View {
        if let zone {
            Text(zone.localizedLabel)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(zoneColor.opacity(0.2)))
                .foregroundStyle(zoneColor)
        }
    }

    private func hrHeroReadout(hrText: String, zoneColor: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(hrText)
                .scaledFont(size: 68, weight: .bold)
                .monospacedDigit()
                .foregroundStyle(zoneColor)
                .contentTransition(.numericText())
            Text(labels.bpm)
                .font(.title3.weight(.medium))
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    @ViewBuilder
    private var peakHRLabel: some View {
        if recorder.workoutHR.peakHR > 0 {
            Text(String(localized: "peak \(recorder.workoutHR.peakHR)", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }
}

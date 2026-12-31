// The live workout's header bar: sport title, beat count, mute button and
// the recording / paused pill.

import CoreLocation
import MapKit
import SwiftUI
import UIKit

extension FitnessRecordingView {
    var headerBar: some View {
        headerBarContent
    }

    private var headerBarContent: some View {
        HStack(spacing: 12) {
            sportTitle
            Spacer()
            beatCountPill
            muteButton
            recordingPill
        }
    }

    @ViewBuilder
    private var sportTitle: some View {
        if let sport {
            Image(systemName: sport.icon)
                .font(.title3)
                .foregroundStyle(AppTheme.fitnessAccent)
            Text(sport.localizedName)
                .font(.headline)
        }
    }

    @ViewBuilder
    private var beatCountPill: some View {
        if recorder.workoutHR.beatCount > 0 {
            HStack(spacing: 4) {
                Image(systemName: "heart.fill")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.fitnessAccent)
                Text("\(recorder.workoutHR.beatCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(AppTheme.textSecondary)
            }
        }
    }

    private var muteButton: some View {
        Button {
            coach.isMuted.toggle()
        } label: {
            Image(systemName: coach.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.subheadline)
                .foregroundStyle(coach.isMuted ? AppTheme.textTertiary : AppTheme.primary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(AppTheme.cardBackground.opacity(0.6)))
                // The circle stays 30 pt; the tap target is the 44 pt minimum,
                // which matters mid-workout with a sweaty finger.
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(coach.isMuted
            ? String(localized: "Unmute coach", bundle: LanguageManager.appBundle)
            : String(localized: "Mute coach", bundle: LanguageManager.appBundle))
    }

    /// REC, SAVING, or — while the clock is stopped — Paused / Auto-paused,
    /// so the user knows why the elapsed time isn't moving.
    private var recordingPill: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(.white)
                .frame(width: 6, height: 6)
                .opacity(recorder.lifecycle.phase == .finalizing || lifecycle.isPaused ? 0.5 : 1)
            Text(recordingPillText)
                .font(.caption2.weight(.bold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(lifecycle.isPaused ? AppTheme.textSecondary : AppTheme.fitnessAccent))
    }

    private var recordingPillText: String {
        if recorder.lifecycle.phase == .finalizing { return labels.saving }
        guard lifecycle.isPaused else { return labels.rec }
        return lifecycle.autoPaused
            ? String(localized: "Auto-paused", bundle: LanguageManager.appBundle)
            : String(localized: "Paused", bundle: LanguageManager.appBundle)
    }
}

// The voice coach bar: the talk toggle and stop buttons with their icon,
// label and color.

import CoreLocation
import MapKit
import SwiftUI

extension FitnessRecordingView {
    var voiceBar: some View {
        HStack(spacing: 10) {
            voiceToggleButton

            voiceStopButton
        }
    }

    @ViewBuilder
    private var voiceStopButton: some View {
        if conversation.state != .idle {
            Button {
                conversation.stop()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(AppTheme.textSecondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Close", bundle: LanguageManager.appBundle))
        }
    }

    private var voiceToggleButton: some View {
        Button {
            conversation.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: voiceButtonIcon)
                Text(voiceButtonLabel)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(voiceButtonColor)
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    var voiceButtonIcon: String {
        switch conversation.state {
        case .idle: "mic.circle.fill"
        case .starting: "ellipsis.circle.fill"
        case .listening: "waveform.circle.fill"
        case .speaking: "speaker.wave.3.fill"
        case .triggerSpeaking: "exclamationmark.circle.fill"
        }
    }

    var voiceButtonLabel: String {
        switch conversation.state {
        case .idle: String(localized: "Talk", bundle: LanguageManager.appBundle)
        case .starting: String(localized: "Connecting…", bundle: LanguageManager.appBundle)
        case .listening: String(localized: "Listening…", bundle: LanguageManager.appBundle)
        case .speaking: String(localized: "Tap to interrupt", bundle: LanguageManager.appBundle)
        case .triggerSpeaking: String(localized: "Alert", bundle: LanguageManager.appBundle)
        }
    }

    @MainActor var voiceButtonColor: Color {
        switch conversation.state {
        case .idle: AppTheme.primary
        case .starting: AppTheme.mist
        case .listening: AppTheme.sage
        case .speaking: AppTheme.dustyRose
        case .triggerSpeaking: AppTheme.fitnessAccent
        }
    }
}

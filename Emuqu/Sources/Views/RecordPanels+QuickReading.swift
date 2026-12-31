// The quick-reading panel: 2, 3 and 5-minute readings, their battery guard
// and the live badge.

import SwiftUI

extension RecordPanels {
    var quickReadingSection: some View {
        VStack(spacing: 16) {
            quickReadingHeader

            if deviceStatus.isStreaming, !streamingLifecycle.isOvernightStreaming, morningCoordination.morningStatus == nil {
                streamingProgressPanel
            } else if !deviceStatus.isRecordingOnDevice, deviceStatus.recordingState == .idle, !streamingLifecycle.isOvernightStreaming {
                quickReadingOptions
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    @ViewBuilder
    private var streamingProgressPanel: some View {
        StreamingProgressPanel(
            collector: collector,
            streamingLifecycle: streamingLifecycle,
            polarManager: collector.polarManager,
            breathingAudio: breathingAudio,
            stopStreaming: stopStreaming
        )
    }

    @ViewBuilder
    private var quickReadingOptions: some View {
        VStack(spacing: 12) {
            Text(String(localized: "For daytime checks, post-workout recovery, or if you can't do overnight", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.textSecondary)
                .multilineTextAlignment(.center)

            quickReadingButtonsOrWarning
        }
    }

    @ViewBuilder
    private var quickReadingButtonsOrWarning: some View {
        if isBatteryCritical {
            batteryTooLowNote
        } else {
            quickReadingChoices
        }
    }

    @ViewBuilder
    private var batteryTooLowNote: some View {
        HStack(spacing: 6) {
            Image(systemName: "battery.0")
                .foregroundColor(AppTheme.alert)
            Text(String(localized: "Battery too low — charge above 10%", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.alert)
        }
    }

    @ViewBuilder
    private var quickReadingChoices: some View {
        quickReadingButtonRow

        batteryLowWarning
    }

    @ViewBuilder
    private var batteryLowWarning: some View {
        if isBatteryLow {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(AppTheme.warning)
                Text(String(localized: "Battery is low (\(deviceStatus.batteryLevel ?? 0)%)", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .foregroundColor(AppTheme.warning)
            }
        }
    }

    private var quickReadingButtonRow: some View {
        HStack(spacing: 12) {
            twoMinuteButton

            threeMinuteButton

            fiveMinuteButton
        }
    }

    private var fiveMinuteButton: some View {
        QuickReadingButton(
            duration: String(localized: "5 min", bundle: LanguageManager.appBundle),
            description: String(localized: "Full", bundle: LanguageManager.appBundle),
            icon: "clock.badge.checkmark",
            color: AppTheme.primary,
            action: { startStreaming(300) }
        )
    }

    private var threeMinuteButton: some View {
        QuickReadingButton(
            duration: String(localized: "3 min", bundle: LanguageManager.appBundle),
            description: String(localized: "Standard", bundle: LanguageManager.appBundle),
            icon: "clock.fill",
            color: AppTheme.sage,
            action: { startStreaming(180) }
        )
    }

    private var twoMinuteButton: some View {
        QuickReadingButton(
            duration: String(localized: "2 min", bundle: LanguageManager.appBundle),
            description: String(localized: "Basic", bundle: LanguageManager.appBundle),
            icon: "clock",
            color: AppTheme.mist,
            action: { startStreaming(120) }
        )
    }

    private var quickReadingHeader: some View {
        HStack {
            quickReadingHeaderText
            Spacer()
            liveBadge
        }
    }

    private var quickReadingHeaderText: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(localized: "Quick Reading", bundle: LanguageManager.appBundle))
                .font(.headline)
            Text(String(localized: "Spot check - keep app open during recording", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.textSecondary)
        }
    }

    @ViewBuilder
    private var liveBadge: some View {
        if deviceStatus.isStreaming {
            HStack(spacing: 6) {
                Circle()
                    .fill(AppTheme.sage)
                    .frame(width: 8, height: 8)
                Text(String(localized: "Live", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .foregroundColor(AppTheme.sageText)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(AppTheme.sectionTint)
            .clipShape(Capsule())
        }
    }

    private struct QuickReadingButton: View {
        let duration: String
        let description: String
        let icon: String
        let color: Color
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                buttonTile
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(String(localized: "\(duration) quick reading", bundle: LanguageManager.appBundle))
            .accessibilityValue(description)
            .accessibilityHint(String(localized: "Start a quick HRV reading of this duration", bundle: LanguageManager.appBundle))
        }

        private var buttonTile: some View {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundColor(color)
                Text(duration)
                    .font(.subheadline.bold())
                    .foregroundColor(AppTheme.textPrimary)
                Text(description)
                    .font(.caption2)
                    .foregroundColor(AppTheme.textTertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(AppTheme.cardBackground)
            .cornerRadius(AppTheme.smallCornerRadius)
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius)
                    .stroke(color.opacity(0.3), lineWidth: 1)
            )
        }
    }
}

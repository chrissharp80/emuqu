// The overnight action buttons by state (idle, streaming, paused) with
// discard, the connection and battery warnings, and the note under Start.

import SwiftUI

extension RecordPanels {
    var overnightActionButtons: some View {
        VStack(spacing: 12) {
            // === STATE: Paused ===
            if streamingLifecycle.isPaused {
                pausedStateButtons
            } else if streamingLifecycle.isOvernightStreaming && morningCoordination.morningStatus == nil {
                streamingStateButtons
            } else if deviceStatus.isRecordingOnDevice || deviceStatus.recordingState == .recording {
                legacyRecordingButtons
            } else {
                idleStateButtons
            }

            if isActionDisabled {
                ProgressView()
                    .scaleEffect(0.8)
            }
        }
    }

    @ViewBuilder
    private var pausedStateButtons: some View {
        pausedScorePreview

        resumeButton

        if deviceStatus.connectionState != .connected {
            Text(String(localized: "Reconnect device to resume", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.textSecondary)
        }

        finishFromPauseButton

        discardButton
    }

    private var finishFromPauseButton: some View {
        Button(action: finalizeFromPause) {
            Label(String(localized: "Done", bundle: LanguageManager.appBundle), systemImage: "checkmark.circle.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.zen(AppTheme.sage))
        .accessibilityLabel(String(localized: "Finish session", bundle: LanguageManager.appBundle))
        .accessibilityHint(String(localized: "End the paused session and analyze results", bundle: LanguageManager.appBundle))
    }

    private var resumeButton: some View {
        Button(action: resumeRecording) {
            Label(String(localized: "Resume Recording", bundle: LanguageManager.appBundle), systemImage: "play.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.zen(AppTheme.primary))
        .disabled(deviceStatus.connectionState != .connected || sessionState.blocksStart())
        .accessibilityLabel(String(localized: "Resume Recording", bundle: LanguageManager.appBundle))
        .accessibilityHint(String(localized: "Continue the paused HRV recording session", bundle: LanguageManager.appBundle))
    }

    @ViewBuilder
    private var streamingStateButtons: some View {
        // === STATE: Overnight streaming active ===
        // Connection health warning — device may be unreachable
        connectionLostWarning

        imUpButton

        Button(action: pauseRecording) {
            Label(String(localized: "Pause & Resume Later", bundle: LanguageManager.appBundle), systemImage: "pause.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(AppTheme.warning)
        .disabled(isActionDisabled)
        .accessibilityLabel(String(localized: "Pause and Resume Later", bundle: LanguageManager.appBundle))
        .accessibilityHint(String(localized: "Pause the recording so you can continue it later", bundle: LanguageManager.appBundle))

        discardButton
    }

    /// Discard for the recording in progress, the paused night, or the strap's
    /// own recording. Nothing is removed until the user confirms.
    private var discardButton: some View {
        Button(role: .destructive) {
            showingDiscardConfirm = true
        } label: {
            Label(String(localized: "Discard Recording", bundle: LanguageManager.appBundle), systemImage: "trash")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .disabled(isActionDisabled || isDiscarding)
        .accessibilityHint(String(localized: "End this recording without saving it", bundle: LanguageManager.appBundle))
        .confirmationDialog(
            String(localized: "Discard this recording?", bundle: LanguageManager.appBundle),
            isPresented: $showingDiscardConfirm,
            titleVisibility: .visible
        ) {
            discardConfirmActions
        } message: {
            Text(String(localized: "Nothing from it is saved: no score and no backup. This can't be undone.", bundle: LanguageManager.appBundle))
        }
    }

    @ViewBuilder
    private var discardConfirmActions: some View {
        if streamingLifecycle.isPaused {
            Button(String(localized: "Discard Night", bundle: LanguageManager.appBundle), role: .destructive) { discardPausedNight() }
        } else {
            recordingDiscardActions
        }
        Button(role: .cancel) {} label: {
            Text(streamingLifecycle.isPaused
                ? String(localized: "Cancel", bundle: LanguageManager.appBundle)
                : String(localized: "Keep Recording", bundle: LanguageManager.appBundle))
        }
    }

    /// The choices for a recording in progress: Discard, and Discard and
    /// Start Over when the recording stands alone.
    @ViewBuilder
    private var recordingDiscardActions: some View {
        Button(String(localized: "Discard", bundle: LanguageManager.appBundle), role: .destructive) { discardRecording(false) }
        if canStartOverAfterDiscard {
            Button(String(localized: "Discard and Start Over", bundle: LanguageManager.appBundle), role: .destructive) { discardRecording(true) }
        }
    }

    /// A resumed segment returns to its paused night when discarded, so a
    /// fresh start would leave that night behind; it is offered only for a
    /// recording that stands alone.
    private var canStartOverAfterDiscard: Bool {
        sessionState.currentSession?.linkedSessionIds?.isEmpty ?? true
    }

    private var imUpButton: some View {
        Button(action: stopAndFetch) {
            Label(String(localized: "I'm Up", bundle: LanguageManager.appBundle), systemImage: "sunrise.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.zen(AppTheme.sage))
        .disabled(isActionDisabled)
        .accessibilityLabel(String(localized: "I'm Up", bundle: LanguageManager.appBundle))
        .accessibilityHint(String(localized: "End overnight recording and analyze your HRV", bundle: LanguageManager.appBundle))
    }

    @ViewBuilder
    private var connectionLostWarning: some View {
        if collector.polarManager.connectionHealthWarning || deviceStatus.connectionState == .disconnected {
            connectionLostBanner
        } else if collector.polarManager.isBatteryReadingStale {
            staleBatteryBanner
        }
    }

    /// The device may be unreachable; data up to the disconnect is already saved.
    private var connectionLostBanner: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "antenna.radiowaves.left.and.right.slash")
                    .foregroundColor(AppTheme.alert)
                Text(String(localized: "Device connection lost", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundColor(AppTheme.alert)
            }
            Text(String(localized: "Your data up to the disconnect has been saved. Tap \"I'm Up\" to process what was captured.", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundColor(AppTheme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(10)
        .background(AppTheme.alert.opacity(0.08))
        .cornerRadius(8)
    }

    private var staleBatteryBanner: some View {
        HStack(spacing: 6) {
            // Stale battery warning
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(AppTheme.warning)
            Text(String(localized: "Battery reading may be outdated — device hasn't reported an update in hours", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.warning)
        }
        .padding(10)
        .background(AppTheme.warning.opacity(0.08))
        .cornerRadius(8)
    }

    @ViewBuilder
    private var legacyRecordingButtons: some View {
        Button(action: stopAndFetch) {
            // === STATE: Legacy internal recording active ===
            Label(String(localized: "Wake Up - Get Results", bundle: LanguageManager.appBundle), systemImage: "sunrise.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.zen(AppTheme.sage))
        .disabled(isActionDisabled)
        .accessibilityLabel(String(localized: "Wake Up — get results", bundle: LanguageManager.appBundle))
        .accessibilityHint(String(localized: "Stop the device recording and download data for analysis", bundle: LanguageManager.appBundle))

        discardButton
    }

    @ViewBuilder
    private var idleStateButtons: some View {
        // === STATE: Not recording ===
        Button(action: startOvernightRecording) {
            Label(String(localized: "Start Extended Recording", bundle: LanguageManager.appBundle), systemImage: "moon.zzz.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.zen(AppTheme.primary))
        .disabled(isActionDisabled || deviceStatus.connectionState != .connected || isBatteryCritical)
        .accessibilityLabel(String(localized: "Start Extended Recording", bundle: LanguageManager.appBundle))
        .accessibilityHint(String(localized: "Begin an overnight HRV recording session", bundle: LanguageManager.appBundle))

        idleStateNote
    }

    /// The one note under the Start button, most urgent first.
    @ViewBuilder
    private var idleStateNote: some View {
        if deviceStatus.connectionState != .connected {
            connectDevicePrompt
        } else if isBatteryCritical {
            batteryCriticalNote
        } else if strapMayRefuseToRecord {
            strapBatteryRefusalNote
        } else if isBatteryLow {
            batteryLowNote
        } else if collector.strapGuards.hasUnrecoveredData {
            unrecoveredDataNote
        }
    }

    private var connectDevicePrompt: some View {
        Text(String(localized: "Connect to Polar device first", bundle: LanguageManager.appBundle))
            .font(.caption)
            .foregroundColor(AppTheme.textSecondary)
    }

    private var batteryCriticalNote: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "battery.0")
                    .foregroundColor(AppTheme.alert)
                Text(String(localized: "Battery too low to record", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundColor(AppTheme.alert)
            }
            Text(String(localized: "Charge your device above 10% before starting", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundColor(AppTheme.textSecondary)
        }
    }

    /// An H10 low enough on battery that it may refuse to record to its own
    /// memory (Polar's `BATTERY_TOO_LOW`). Only when this night would arm it;
    /// the night still starts.
    private var strapMayRefuseToRecord: Bool {
        extendedCaptureMode != .streaming && StrapRecordingPolicy.strapMayRefuseToRecord(
            batteryLevel: deviceStatus.batteryLevel, deviceType: deviceStatus.connectedDeviceType
        )
    }

    private var strapBatteryRefusalNote: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "battery.25")
                .foregroundColor(AppTheme.warning)
            Text(String(localized: "Strap battery at \(deviceStatus.batteryLevel ?? 0)%: the strap may refuse to record to its own memory tonight. The night still records from the live stream. Replace the strap's battery (CR2025) soon.", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.warning)
        }
    }

    private var batteryLowNote: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(AppTheme.warning)
            Text(String(localized: "Battery is low (\(deviceStatus.batteryLevel ?? 0)%) — recording may not last all night", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.warning)
        }
    }

    private var unrecoveredDataNote: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                Text(String(localized: "Unrecovered data on device", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundColor(.orange)
            }
            Text(String(localized: "Recover or discard before starting new recording", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundColor(AppTheme.textSecondary)
        }
    }
}

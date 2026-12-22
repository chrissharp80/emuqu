// Capture-mode choice for the connected device, and the recording badge,
// status text and help that describe it.

import SwiftUI

extension RecordPanels {
    /// Capture modes offered for the connected device. The Verity Sense hardware
    /// physically cannot stream live AND record to internal memory at the same
    /// time (one radio mode at a time), so `.both` — which exists only to merge
    /// the H10's parallel internal backup into the live stream — is never a real
    /// option for it. Offering it would be a lie: the backend already coerces it
    /// to streaming-only for Verity. So drop it from the picker entirely and give
    /// Verity users a true "one or the other" choice.
    var availableCaptureModes: [RecordView.ExtendedCaptureMode] {
        if deviceStatus.connectedDeviceType == .veritySense {
            return [.streaming, .internalCapture]
        }
        return RecordView.ExtendedCaptureMode.allCases
    }

    var extendedCaptureModePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            captureModeSection

            captureModePicker

            Text(extendedCaptureModeHelpText)
                .font(.caption)
                .foregroundColor(AppTheme.textSecondary)
        }
    }

    private var captureModePicker: some View {
        Picker(String(localized: "Capture Mode", bundle: LanguageManager.appBundle), selection: $extendedCaptureMode) {
            ForEach(availableCaptureModes) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)
    }

    private var captureModeSection: some View {
        HStack {
            Text(String(localized: "Capture Mode", bundle: LanguageManager.appBundle))
                .font(.subheadline)
                .fontWeight(.semibold)

            Spacer()

            makeDefaultSection
        }
    }

    @ViewBuilder
    private var makeDefaultSection: some View {
        if extendedCaptureMode.rawValue != settingsManager.settings.defaultCaptureMode {
            Button {
                settingsManager.settings.defaultCaptureMode = extendedCaptureMode.rawValue
            } label: {
                Text(String(localized: "Make Default", bundle: LanguageManager.appBundle))
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.borderless)
            .tint(AppTheme.sage)
        }
    }

    var recordingStatusBadge: some View {
        HStack(spacing: 6) {
            if streamingLifecycle.isOvernightStreaming || deviceStatus.isRecordingOnDevice || deviceStatus.recordingState == .recording {
                Circle()
                    .fill(.red)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
            }
            Text(recordingStatusText)
                .font(.caption)
                .foregroundColor(AppTheme.textSecondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Color(.systemBackground))
        .clipShape(Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Status: \(recordingStatusText)", bundle: LanguageManager.appBundle))
    }

    var recordingStatusText: String {
        // Overnight streaming mode
        if streamingLifecycle.isOvernightStreaming {
            return String(localized: "Streaming overnight", bundle: LanguageManager.appBundle)
        }

        switch deviceStatus.recordingState {
        case .idle:
            return deviceStatus.isRecordingOnDevice
                ? String(localized: "Recording", bundle: LanguageManager.appBundle)
                : String(localized: "Ready", bundle: LanguageManager.appBundle)
        case .starting: return String(localized: "Starting...", bundle: LanguageManager.appBundle)
        case .recording: return String(localized: "Recording", bundle: LanguageManager.appBundle)
        case .stopping: return String(localized: "Stopping...", bundle: LanguageManager.appBundle)
        case .fetching: return String(localized: "Fetching Data...", bundle: LanguageManager.appBundle)
        }
    }

    var extendedRecordingSubtitle: String {
        if streamingLifecycle.isOvernightStreaming {
            return String(localized: "Live Bluetooth stream with automatic analysis", bundle: LanguageManager.appBundle)
        }
        if deviceStatus.isRecordingOnDevice {
            return String(localized: "Recording on device memory", bundle: LanguageManager.appBundle)
        }
        switch extendedCaptureMode {
        case .streaming:
            return String(localized: "Live Bluetooth stream only", bundle: LanguageManager.appBundle)
        case .internalCapture:
            return String(localized: "Record directly on device memory (no live stream)", bundle: LanguageManager.appBundle)
        case .both:
            return String(localized: "Live stream + strap internal backup", bundle: LanguageManager.appBundle)
        }
    }

    var extendedCaptureModeHelpText: String {
        let isVerity = deviceStatus.connectedDeviceType == .veritySense
        switch extendedCaptureMode {
        case .streaming:
            if isVerity {
                return String(localized: "Verity Sense streams optical intervals live. Internal recording cannot run at the same time.", bundle: LanguageManager.appBundle)
            }
            return String(localized: "Streaming only. Waking analysis uses BLE data and skips strap memory fetch.", bundle: LanguageManager.appBundle)
        case .internalCapture:
            return String(localized: "Battery-efficient device-only capture. Fetch and analyze when you wake up.", bundle: LanguageManager.appBundle)
        case .both:
            // Never shown for a Verity Sense: `availableCaptureModes` drops
            // `.both` and RecordView coerces it away when one connects.
            return String(localized: "Maximum recovery reliability: stream live and fetch strap memory in the morning.", bundle: LanguageManager.appBundle)
        }
    }
}

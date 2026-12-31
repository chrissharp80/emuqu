import SwiftUI

/// The record-tab panels: device status, capture-mode selection, the recording
/// controls, and the battery and fetch-failure banners.
///
/// The recording actions arrive as closures: they drive the session
/// lifecycle and belong with the view that owns it. This type holds only the
/// presentation of that state.
///
/// Deliberately NOT a `View`: it returns view trees into the host view's
/// body, so SwiftUI identity, animation and `@State` stay the host's; the
/// snapshot suite pins that.
@MainActor
struct RecordPanels {
    let collector: RRCollector
    let deviceStatus: DeviceStatus
    let morningCoordination: MorningCoordination
    let streamingLifecycle: StreamingLifecycle
    let sessionState: SessionState
    let settingsManager: SettingsManager
    /// Keeps the screen on while Recover downloads (`RecordingKeepAwake`).
    let screenWake: ScreenWakeController

    let isActivelyRecording: Bool
    let isBatteryLow: Bool
    let isBatteryCritical: Bool

    let startOvernightRecording: () -> Void
    let startLinkedRecording: (HRVSession) -> Void
    let pauseRecording: () -> Void
    let resumeRecording: () -> Void
    let finalizeFromPause: () -> Void
    let stopAndFetch: () -> Void
    /// Ends the recording in progress without keeping it; `true` starts a
    /// new one straight after.
    let discardRecording: (_ startOver: Bool) -> Void
    let discardPausedNight: () -> Void
    let startStreaming: (Int) -> Void
    let stopStreaming: () -> Void

    @Binding var extendedCaptureMode: RecordView.ExtendedCaptureMode
    @Binding var selectedTags: Set<ReadingTag>
    @Binding var sessionNotes: String
    @Binding var fetchFailed: Bool
    @Binding var showingDiscardConfirm: Bool
    let isDiscarding: Bool

    let breathingAudio: BreathingAudioManager
}

extension RecordPanels {
    var overnightRecordingSection: some View {
        VStack(spacing: 16) {
            overnightHeader

            if !isActivelyRecording, deviceStatus.fetchProgress == nil {
                extendedCaptureModePicker
            }

            overnightStreamingStatus

            deviceRecordingStatus

            fetchProgressSection

            overnightActionButtons

            overnightHintText
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    @ViewBuilder
    private var overnightHintText: some View {
        if !deviceStatus.isRecordingOnDevice, !streamingLifecycle.isOvernightStreaming, deviceStatus.recordingState == .idle, deviceStatus.fetchProgress == nil {
            VStack(spacing: 4) {
                Text(String(localized: "Start before bed - retrieve when you wake up", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .foregroundColor(AppTheme.textSecondary)
                Text(String(localized: "Analysis uses the strongest recovery window from the middle of your sleep", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .foregroundColor(AppTheme.textSecondary)
            }
        }
    }

    /// Fetch progress, with Cancel. Shown during overnight streaming too: arming
    /// the H10's backup first retrieves any recording still on the strap, and
    /// that download needs the same progress and the same way out.
    @ViewBuilder
    private var fetchProgressSection: some View {
        if let progress = deviceStatus.fetchProgress {
            FetchProgressCard(
                progress: progress,
                deviceName: deviceStatus.connectedDeviceType?.displayName ?? String(localized: "device", bundle: LanguageManager.appBundle),
                onCancel: { collector.polarManager.sensorActions.stopTransfer() }
            )
        }
    }

    /// Device-only recording mode (Verity Sense offline PPI or H10 internal).
    /// Shows after starting a recording, or after crash recovery when the device
    /// is still recording.
    @ViewBuilder
    private var deviceRecordingStatus: some View {
        if deviceStatus.isRecordingOnDevice, !streamingLifecycle.isOvernightStreaming, deviceStatus.fetchProgress == nil {
            DeviceRecordingStatus(
                deviceStatus: deviceStatus,
                persistedStartTime: collector.recordingStore.load()?.startTime
            )
        }
    }

    /// Overnight streaming mode active.
    @ViewBuilder
    private var overnightStreamingStatus: some View {
        if streamingLifecycle.isOvernightStreaming {
            OvernightStreamingStatus(
                streamingLifecycle: streamingLifecycle,
                polarManager: collector.polarManager,
                strapBackup: strapBackupState,
                sessionStartTime: collector.streamingLifecycle.sessionStartTime
            )
        }
    }

    /// What the H10's own recording is doing tonight, for the status card.
    private var strapBackupState: OvernightStreamingStatus.StrapBackup {
        guard collector.overnightRun.usesDeviceBackup, deviceStatus.connectedDeviceType != .veritySense else { return .notRequested }
        return collector.overnightRun.deviceBackupActive ? .recording : .starting
    }

    private var overnightHeader: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "Extended Recording", bundle: LanguageManager.appBundle))
                    .font(.headline)
                Text(extendedRecordingSubtitle)
                    .font(.caption)
                    .foregroundColor(AppTheme.textSecondary)
            }
            Spacer()
            recordingStatusBadge
        }
    }

    /// Also while an earlier session's work holds the recorder (a stop's
    /// analysis, the review's acceptance, a discard, a crash recovery,
    /// `SessionState.blocksStart`): a start then is refused, and the spinner
    /// shows that work is still running.
    var isActionDisabled: Bool {
        guard !sessionState.blocksStart() else { return true }
        switch deviceStatus.recordingState {
        case .starting, .stopping, .fetching: return true
        case .idle, .recording: return false
        }
    }
}

// The Record tab while a session records: the strap connection, the active
// session's controls, the live data panel and the morning processing card.

import SwiftUI

extension RecordView {
    /// Step 2: Connection Section (any session type that records from the strap)
    /// Hidden during: overnight streaming, morning acceptance, or morning
    /// processing (which includes the strap download, `.fetchingDevice`)
    @ViewBuilder
    var connectionSection: some View {
        if selectedSessionType != nil, !streamingLifecycle.isOvernightStreaming,
           !sessionState.needsAcceptance, morningCoordination.morningStatus == nil {
            let needsConnection = [SessionType.overnight, .nap, .quick].contains(selectedSessionType)
            if needsConnection, !deviceStatus.isStreaming {
                ConnectionPanel(polarManager: collector.polarManager, selectedSessionType: selectedSessionType)
            }
        }
    }

    /// Step 3: Active session controls (connected + streaming/recording/paused).
    @ViewBuilder
    var activeSessionSection: some View {
        if deviceStatus.isDeviceConnected || streamingLifecycle.isPaused,
           morningCoordination.morningStatus == nil, selectedSessionType != nil {
            // These sections are hidden during quick streaming to keep the live view at
            // the top, but stay visible during overnight streaming / paused so the user
            // still sees the status UI.
            if !deviceStatus.isStreaming || streamingLifecycle.isOvernightStreaming || streamingLifecycle.isPaused {
                retryFetchSection
                continueRecoverySection
                overnightRecordingSectionIfSelected
            }
            quickReadingSectionIfSelected
        }
    }

    @ViewBuilder
    var overnightRecordingSectionIfSelected: some View {
        if selectedSessionType == .overnight || selectedSessionType == .nap {
            panels.overnightRecordingSection
        }
    }

    /// Quick Reading Section
    @ViewBuilder
    var quickReadingSectionIfSelected: some View {
        if selectedSessionType == .quick {
            panels.quickReadingSection
        }
    }

    /// Morning Processing Card (shown during stop -> analyze flow)
    @ViewBuilder
    var morningProcessingSection: some View {
        if let status = morningCoordination.morningStatus {
            MorningProcessingCard(
                status: status,
                onSkipDeviceFetch: { collector.overnightRun.skipNightFetch() },
                onSkipSleepWait: {
                    collector.morningProcessingService.skipSleepWait = true
                }
            )
        }
    }

    /// Live Data Section (when quick streaming only - not overnight)
    /// Guard with morningStatus == nil to prevent flashing during
    /// the stop-overnight → morning-processing transition.
    @ViewBuilder
    var liveDataSection: some View {
        if deviceStatus.isStreaming, !streamingLifecycle.isOvernightStreaming, morningCoordination.morningStatus == nil {
            LiveDataPanel(polarManager: collector.polarManager)
        }
    }
}

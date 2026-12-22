// The card shown when downloading a recording from the strap failed, and its
// cancel and dismiss actions.

import SwiftUI

extension RecordView {
    /// Retry Fetch Section (shown when fetch failed)
    @ViewBuilder
    var retryFetchSection: some View {
        if fetchFailed {
            RetryFetchCard(
                isRetrying: isRetrying,
                isConnected: deviceStatus.connectionState == .connected,
                // Surface the specific reason for the most recent failure so the user
                // picks the right next step. Polar SDK errors get humanised; anything
                // else falls back to the platform localizedDescription.
                errorReason: sessionState.lastError.map { PolarErrorMessages.humanize($0) },
                onRetry: retryFetch,
                onCancelRetry: cancelFetchRetry,
                onDismiss: dismissFailedFetch
            )
        }
    }

    func cancelFetchRetry() {
        collector.polarManager.sensorActions.stopTransfer()
        isRetrying = false
    }

    func dismissFailedFetch() {
        fetchFailed = false
        collector.control.resetSession()
        selectedSessionType = nil
    }
}

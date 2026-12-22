// The Recover card for a night the strap still holds: recovering it,
// surfacing a failed recovery, and discarding the strap's copy.

import SwiftUI

extension RecordPanels {
    func continueRecoveryCard(session: HRVSession) -> some View {
        VStack(spacing: 12) {
            continueRecoveryHeader(session: session)
            continueRecoveryScoreLine(session: session)
            continueRecoveryButton(session: session)
            if deviceStatus.connectionState != .connected {
                Text(String(localized: "Connect device to resume", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .foregroundColor(AppTheme.textSecondary)
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(.secondarySystemGroupedBackground))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(AppTheme.primary.opacity(0.3), lineWidth: 1.5)
                )
        )
    }

    private func continueRecoveryButton(session: HRVSession) -> some View {
        Button {
            startLinkedRecording(session)
        } label: {
            Label(String(localized: "Continue Recording", bundle: LanguageManager.appBundle), systemImage: "play.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.zen(AppTheme.primary))
        .disabled(deviceStatus.connectionState != .connected || sessionState.blocksStart())
        .accessibilityLabel(String(localized: "Continue Recording", bundle: LanguageManager.appBundle))
        .accessibilityHint(String(localized: "Pick up the previous session and add more data", bundle: LanguageManager.appBundle))
    }

    func recoverStoredData() {
        Task { await performDeviceRecovery() }
    }

    /// Screen kept on per `RecordingKeepAwake`. A failed Recover leaves the
    /// Recover card in place to try again (it shows with no session type
    /// selected, where the Retry card, which re-runs a device-recording Stop,
    /// does not), and raises the error alert: a refusal or a failed download
    /// has set `lastError`; a recording too short to assemble only throws.
    private func performDeviceRecovery() async {
        await RecordingKeepAwake.during(settings: settingsManager.settings, screenWake: screenWake) {
            do {
                _ = try await collector.recovery.recoverFromDevice()
            } catch {
                surfaceRecoveryError(error)
            }
        }
    }

    /// Keeps the reason Recover already recorded; sets this one otherwise.
    private func surfaceRecoveryError(_ error: Error) {
        guard sessionState.lastError == nil else { return }
        sessionState.lastError = error
    }

    /// The Recover card's Discard, returning once the strap has answered.
    /// Asked again at the tap: a session may have taken the strap's recording
    /// since the card was drawn (`RRCollector.offersStrapRecovery`).
    func discardStrapCopy() async {
        guard collector.offersStrapRecovery else { return }
        do {
            try await collector.polarManager.sensorActions.eraseStoredRecordings()
        } catch {
            // `discardStoredExercises` doesn't set lastError itself.
            debugLog("[RecordView] ⚠️ Failed to discard stored recordings: \(error)", level: .warning)
            sessionState.lastError = error
        }
    }
}

// MARK: - File-scope helpers
//
// Kept out of RecordPanels. Each names no member of the type, so none needs
// to be inside it. `private` at file scope is fileprivate; every call site
// is in this file.

@MainActor
private func continueRecoveryHeader(session: HRVSession) -> some View {
    HStack {
        Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90")
            .font(.title3)
            .foregroundColor(AppTheme.primary)
        continueRecoveryTitle(session: session)
        Spacer()
    }
}

@ViewBuilder
@MainActor
private func continueRecoveryTitle(session: HRVSession) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        Text(String(localized: "Continue Recovery", bundle: LanguageManager.appBundle))
            .font(.headline)
            .foregroundColor(AppTheme.textPrimary)
        if let endDate = session.endDate {
            Text("Last segment ended \(endDate, style: .relative) ago", bundle: LanguageManager.appBundle)
                .font(.caption)
                .foregroundColor(AppTheme.textSecondary)
        }
    }
}

/// The night's recovery score so far, on the 0–100 scale the rest of the
/// app shows. Continuing links a new segment and the night is scored again.
@ViewBuilder
@MainActor
private func continueRecoveryScoreLine(session: HRVSession) -> some View {
    if let display = session.recoveryScore.flatMap({ ScoreVerdict.shownScore($0 * 10) }) {
        HStack(spacing: 4) {
            Text(String(localized: "Recovery so far: \(display)", bundle: LanguageManager.appBundle))
                .font(.subheadline)
                .foregroundColor(AppTheme.recoveryColor(Double(display)))
            Text(String(localized: "— recording the rest of the night re-scores it", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.textSecondary)
        }
    }
}

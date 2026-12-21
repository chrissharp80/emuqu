// The overnight strap re-merge card: pull a streaming-only night's full
// recording off the strap, merge it, re-score and show the outcome.

import SwiftUI

extension MorningReanalysisControls {
    /// Shown on a streaming-only overnight (e.g. Bluetooth dropped overnight so
    /// the morning device fetch was skipped). Pulls the H10's full-night file —
    /// still on the strap until a successful pull — merges it with the stream,
    /// and re-scores. Overnight sibling of the workout "Recover session" card.
    var overnightStrapMergeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            strapMergeHeader
            Text(String(localized: "This night was scored from the live stream only. Connect your strap to pull its complete overnight recording, merge it in, and re-score.", bundle: LanguageManager.appBundle))
                .font(.footnote)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            strapMergeStatus
            strapMergeButton
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.sage.opacity(0.08))
        .cornerRadius(10)
    }

    private var strapMergeHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.heart.fill")
                .foregroundStyle(AppTheme.sage)
            Text(String(localized: "Merge full night from strap", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
        }
    }

    @ViewBuilder
    private var strapMergeStatus: some View {
        if let strapMergeMessage {
            Text(strapMergeMessage)
                .font(.footnote.weight(.medium))
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var strapMergeButton: some View {
        Button {
            mergeOvernightFromStrap()
        } label: {
            overnightStrapMergeCardLabel
        }
        .buttonStyle(.plain)
        .disabled(strapMergeWorking)
    }

    private func mergeOvernightFromStrap() {
        strapMergeWorking = true
        strapMergeMessage = nil
        let sessionId = vm.displaySession.id
        Task {
            let result = await collector.recovery.augmentOvernightFromStrap(
                sessionId: sessionId, rescoringWith: sessionReanalysis
            )
            if case .merged = result { await showMergedSession(sessionId) }
            strapMergeWorking = false
            strapMergeMessage = Self.mergeOutcomeMessage(for: result)
        }
    }

    /// The archive observer skips a reload when the score and snapshots are
    /// unchanged, which a merge can leave as they were; the merged beats and
    /// data-source summary must still replace the old ones on screen.
    private func showMergedSession(_ sessionId: UUID) async {
        guard let merged = await collector.retrieveFullSessionAsync(sessionId) else { return }
        vm.reanalyzedSession = merged
    }

    private static func mergeOutcomeMessage(for result: SessionRecoveryCoordinator.OvernightAugmentResult) -> String {
        switch result {
        case let .merged(_, beats, score):
            guard let shown = score.flatMap({ ScoreVerdict.shownScore($0 * 10) }) else {
                return String(format: String(localized: "Merged — %d beats.", bundle: LanguageManager.appBundle), beats)
            }
            return String(format: String(localized: "Merged — %d beats, recovery %d.", bundle: LanguageManager.appBundle), beats, shown)
        case .notReachable:
            return String(localized: "Couldn't reach the strap — bring it close, make sure it's on, then try again.", bundle: LanguageManager.appBundle)
        case .noStrapData:
            return String(localized: "No overnight recording found on the strap for this night.", bundle: LanguageManager.appBundle)
        case .alreadyMerged:
            return String(localized: "This night already includes the strap recording.", bundle: LanguageManager.appBundle)
        case .failed:
            return String(localized: "Couldn't merge — try again.", bundle: LanguageManager.appBundle)
        }
    }

    private var overnightStrapMergeCardLabel: some View {
        HStack(spacing: 6) {
            if strapMergeWorking { ProgressView().scaleEffect(0.7) }
            Text(strapMergeWorking
                ? String(localized: "Pulling from strap…", bundle: LanguageManager.appBundle)
                : String(localized: "Pull from strap & merge", bundle: LanguageManager.appBundle))
        }
        .font(.subheadline.weight(.semibold))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(AppTheme.sage)
        .foregroundColor(.white)
        .cornerRadius(10)
    }
}

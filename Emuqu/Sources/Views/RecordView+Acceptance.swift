// The Save/Discard step a quick reading waits on: the acceptance section, its
// verification result and the discard wording.

import SwiftUI

extension RecordView {
    var acceptanceSection: some View {
        VStack(spacing: 12) {
            Text(String(localized: "Save this reading?", bundle: LanguageManager.appBundle))
                .font(.headline)

            Text(String(localized: "Accepting saves this reading to your history.", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.textSecondary)
                .multilineTextAlignment(.center)

            acceptanceButtons
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    private var acceptanceButtons: some View {
        HStack(spacing: 12) {
            readingDiscardButton

            Button(action: acceptSession) {
                Label(String(localized: "Save", bundle: LanguageManager.appBundle), systemImage: "checkmark")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    /// What Discard does to a reading awaiting review (`rejectSession`): one
    /// saved for review moves to the Trash and leaves the baseline; a night
    /// that was archived before the review is left as it was. The acceptance
    /// card and the morning report say it with the same words. A recording the
    /// archive folded into a night it already held cannot be taken back out
    /// of that night, and the message says so instead.
    var readingDiscardMessage: String {
        if sessionState.reviewFoldedIntoSessionId != nil {
            return String(
                localized: "This recording was added to a night already in your history, and that cannot be undone here. Discarding clears this review; the night stays in your history with this recording in it. To remove it, delete the night from History.",
                bundle: LanguageManager.appBundle
            )
        }
        return String(
            localized: "This discards the reading and leaves it out of your baseline. If it was already saved, it moves to the Trash, where you can restore it from Settings → More settings → iCloud & Data → Trash. A night that was in your history before this recording stays as it was.",
            bundle: LanguageManager.appBundle
        )
    }

    /// Discard asks first, and says what it does to the saved copy.
    private var readingDiscardButton: some View {
        Button(role: .destructive) {
            confirmingReadingDiscard = true
        } label: {
            Label(String(localized: "Discard", bundle: LanguageManager.appBundle), systemImage: "trash")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(.red)
        .confirmationDialog(
            String(localized: "Discard this reading?", bundle: LanguageManager.appBundle),
            isPresented: $confirmingReadingDiscard,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Discard", bundle: LanguageManager.appBundle), role: .destructive, action: rejectSession)
        } message: {
            Text(readingDiscardMessage)
        }
    }

    /// Verification Section (when pending acceptance)
    @ViewBuilder
    var verificationSectionIfPending: some View {
        if let verification = sessionState.verificationResult {
            RecordVerificationSection(
                verification: verification,
                recoveryWindow: sessionState.recoveryWindow,
                limits: verificationLimits
            )
        }
    }

    /// The limits the shown result was verified against: a quick reading by
    /// the relaxed streaming verifier (the only one that verifies `.quick`
    /// sessions), everything else by the overnight one.
    private var verificationLimits: Verification.Config {
        sessionState.currentSession?.sessionType == .quick
            ? collector.streamingVerification.config
            : collector.verification.config
    }

    /// Acceptance: quick readings need Save/Discard
    /// Overnight/nap sessions auto-accept via onChange handler.
    @ViewBuilder
    var acceptanceSectionIfNeeded: some View {
        if sessionState.needsAcceptance,
           let sessionType = sessionState.currentSession?.sessionType,
           sessionType != .overnight,
           sessionType != .nap {
            acceptanceSection
        }
    }
}

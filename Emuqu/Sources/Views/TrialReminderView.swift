import SwiftUI

/// A friendly once-a-day reminder shown in the last week of the free trial
/// (`PaywallGatePolicy.reminderWindowDays`), never earlier in it.
/// Must be dismissed by tapping "Continue" — not swipe-dismissible.
struct TrialReminderView: View {
    /// Reports "Unlock Now" to the app root, which swaps this cover for the
    /// paywall (`LaunchModalFlow.next`).
    let onEvent: (LaunchModalEvent) -> Void

    @Environment(SettingsManager.self) private var settingsManager
    @Environment(\.dismiss) private var dismiss

    /// Scrolls when the content outgrows the screen (the largest
    /// accessibility text sizes), so the message and the buttons are never
    /// clipped; at ordinary sizes it fills the screen and doesn't scroll.
    var body: some View {
        OnboardingFillingScroll {
            VStack(spacing: 0) {
                Spacer()

                freeTrialSection

                Spacer()

                bottomButtonsSection
            }
        }
        .background(AppTheme.background.ignoresSafeArea())
        .interactiveDismissDisabled()
    }

    @ViewBuilder
    private var freeTrialSection: some View {
        VStack(spacing: 24) {
            // Icon
            trialIntroContent
                .font(.subheadline)
                .foregroundColor(AppTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
        }
        .padding(32)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius)
                .fill(AppTheme.cardBackground)
                .shadow(color: AppTheme.cardShadow, radius: AppTheme.cardShadowRadius, x: 0, y: 4)
        )
        .padding(.horizontal, 24)
    }

    @ViewBuilder
    private var trialIntroContent: some View {
        iconSection

        // Title
        titleSection

        // Message
        Text(String(localized: "You have full access to Emuqu during your trial. After that, subscribe monthly or buy the lifetime unlock to keep going.", bundle: LanguageManager.appBundle))
    }

    private var iconSection: some View {
        ZStack {
            Circle()
                .fill(AppTheme.primary.opacity(0.12))
                .frame(width: 80, height: 80)

            Image(systemName: "clock.fill")
                .scaledFont(size: 36, weight: .medium)
                .foregroundColor(AppTheme.primary)
        }
    }

    private var titleSection: some View {
        VStack(spacing: 8) {
            Text(String(localized: "Free Trial", bundle: LanguageManager.appBundle))
                .font(.title2.bold())
                .foregroundColor(AppTheme.textPrimary)

            Text(daysRemainingText)
                .font(.headline)
                .foregroundColor(AppTheme.primaryText)
        }
    }

    private var bottomButtonsSection: some View {
        VStack(spacing: 12) {
            Button(String(localized: "Continue", bundle: LanguageManager.appBundle)) {
                settingsManager.recordTrialReminderShown()
                dismiss()
            }
            .buttonStyle(.zen(AppTheme.primary))

            Button(String(localized: "Unlock Now", bundle: LanguageManager.appBundle)) {
                // No `dismiss()`: the root replaces this cover with the
                // paywall, and a dismissal landing after that swap would
                // close the paywall.
                settingsManager.recordTrialReminderShown()
                onEvent(.trialUnlockTapped)
            }
            .font(.subheadline)
            .foregroundColor(AppTheme.textSecondary)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 40)
    }

    private var daysRemainingText: String {
        let days = settingsManager.trialDaysRemaining
        return String(localized: "\(days) days remaining", bundle: LanguageManager.appBundle)
    }
}

#Preview {
    TrialReminderView(onEvent: { _ in })
        .environment(AppDependencies().app.settingsManager)
}

// The dashboard's HealthKit-denied banner. Surfaces
// HealthKitAuthorization.inferredAuthorizationDenied (published for this view
// alone). Deep-links to Settings → the app's Health permissions, then clears the
// inferred flag so the banner doesn't linger after the user has been sent to fix
// it. Dismissible without leaving the app.

import SwiftUI

extension DashboardV2View {
    @ViewBuilder
    var healthKitDeniedBanner: some View {
        healthKitDeniedRow
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            // Reduce Transparency solid fallback.
            .background(
                reduceTransparency ? AppTheme.cardBackground : Color.orange.opacity(0.10),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.orange.opacity(0.30), lineWidth: 1)
            )
    }

    private var healthKitDeniedRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "heart.text.square")
                .scaledFont(size: 16, weight: .semibold)
                .foregroundStyle(.orange)
            healthKitDeniedCopy
            Spacer()
            healthKitDismissButton
        }
    }

    private var healthKitDeniedCopy: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Said as what is known: no sleep or HRV arrived. Denied access
            // and no data look the same from inside the app.
            Text(String(localized: "No sleep or HRV from Apple Health", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Text(String(localized: "None in the last two weeks. That's normal without an Apple Watch or a sleep schedule; if you expected some, check access in Settings.", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            openSettingsButton
                .buttonStyle(.plain)
                .padding(.top, 2)
        }
    }

    private var healthKitDismissButton: some View {
        Button {
            healthNoDataNoticeDismissed = true
            collector.healthKit.authorization.clearInferredDenial()
        } label: {
            Image(systemName: "xmark")
                .scaledFont(size: 12, weight: .semibold)
                .foregroundStyle(AppTheme.textSecondary)
                // 44pt min tap target for the icon-only dismiss.
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(String(localized: "Dismiss", bundle: LanguageManager.appBundle)))
    }

    private var openSettingsButton: some View {
        Button {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
            // Clear the inferred flag — the user is now en route to
            // fix it; if they come back still denied, the next probe
            // re-sets it.
            collector.healthKit.authorization.clearInferredDenial()
        } label: {
            Text(String(localized: "Open Settings", bundle: LanguageManager.appBundle))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
        }
    }
}

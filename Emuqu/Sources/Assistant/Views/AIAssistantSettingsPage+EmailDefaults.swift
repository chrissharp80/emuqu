// The email defaults section.

import SwiftUI

extension AIAssistantSettingsPage {
    /// Email defaults live in Settings →
    /// Profile (used app-wide: morning report PDF, workout
    /// PDF, AND the AI's email-compose action). Two categories
    /// — recovery and training — let the user route different
    /// email types to different recipients. Pointer below.
    var emailDefaultsSection: some View {
        Section {
            Text(String(localized: "Email defaults moved to Profile", bundle: LanguageManager.appBundle))
                .font(.callout.weight(.medium))
                .foregroundStyle(AppTheme.textPrimary)
            // NOTE: kept as a LocalizedStringKey literal (not String(localized:))
            // so SwiftUI still renders the **bold** markdown. The key is still
            // localizable via the app's .strings; wrapping in String(localized:)
            // would flatten the bold.
            Text("Set them in **Settings → Profile**. The defaults pre-fill the morning report PDF, the workout PDF, AND any email the AI composes — set once, every email surface knows.", bundle: LanguageManager.appBundle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

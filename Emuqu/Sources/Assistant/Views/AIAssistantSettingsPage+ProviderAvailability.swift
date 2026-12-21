// The provider availability section: per-provider flags and the medical
// guard status.

import SwiftUI

extension AIAssistantSettingsPage {
    /// Per-provider kill switches surfaced
    /// in-app. Toggling off a provider hides it from the picker
    /// (registry filters by FeatureFlags) so a user / support can
    /// disable a provider without uninstalling the app or rotating
    /// keys. The medical-query guard is shown as a read-only status
    /// row: nothing in the app switches it off.
    var providerAvailabilitySection: some View {
        Section {
            providerAvailabilityFields
        } header: {
            Text(String(localized: "Provider availability", bundle: LanguageManager.appBundle))
        } footer: {
            providerAvailabilityFooter
        }
    }

    @ViewBuilder
    var providerAvailabilityFields: some View {
        providerFlagToggleList
        medicalGuardStatusRow
    }

    var providerFlagToggleList: some View {
        providerFlagToggleRows
    }

    var providerFlagToggleRows: some View {
        ForEach(providerFlagToggles, id: \.flag) { entry in
            Toggle(isOn: bindingFor(flag: entry.flag)) {
                providerFlagToggleLabel(entry)
            }
        }
    }

    func providerFlagToggleLabel(_ entry: ProviderFlagEntry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.title).font(.body)
            Text(entry.subtitle).font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Shown only while `FeatureFlags.medicalGuardEnabled` — the flag the send
    /// path gates on — is on, so the row never claims a guard that is off.
    @ViewBuilder
    var medicalGuardStatusRow: some View {
        if dependencies.app.featureFlags.value(for: .medicalGuardEnabled) {
            medicalGuardActiveRow
        }
    }

    private var medicalGuardActiveRow: some View {
        HStack {
            Image(systemName: "checkmark.shield.fill")
                .foregroundStyle(Color.green)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Medical-query guard", bundle: LanguageManager.appBundle)).font(.body)
                Text(String(localized: "Active. Refuses AFib / arrhythmia / symptom queries before any provider call.", bundle: LanguageManager.appBundle))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    var providerAvailabilityFooter: some View {
        Text(String(localized: "Kill switches let you disable a cloud provider without removing its API key. Useful during a provider outage or terms-of-service change. Apple Intelligence runs on-device and has no switch.", bundle: LanguageManager.appBundle))
            .font(.footnote)
    }
}

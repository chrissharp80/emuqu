// The on-device model section and its toggle.

import SwiftUI

extension AIAssistantSettingsPage {
    var onDeviceSection: some View {
        Section {
            onDeviceFields
        } header: {
            Text(String(localized: "On-Device", bundle: LanguageManager.appBundle))
        } footer: {
            onDeviceFooter
        }
    }

    @ViewBuilder
    var onDeviceFields: some View {
        onDeviceToggle
    }

    var onDeviceToggle: some View {
        ForEach([ProviderID.apple], id: \.self) { providerID in
            onDeviceRow(providerID)
        }
    }

    func onDeviceRow(_ providerID: ProviderID) -> some View {
        HStack(spacing: 10) {
            Image(systemName: providerID.symbolName)
                .frame(width: 24)
                .foregroundStyle(Color.accentColor)
            onDeviceToggleLabel(providerID)
            Spacer()
        }
    }

    func onDeviceToggleLabel(_ providerID: ProviderID) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(providerID.displayName)
                .font(.body)
            Text(applePathStatus)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    var onDeviceFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Apple Intelligence runs entirely on this iPhone. No data leaves the device. Requires iOS 26 with Apple Intelligence enabled.", bundle: LanguageManager.appBundle))
            Text(String(localized: "With the phone locked or a workout running, Apple limits how many questions it answers in a row, then pauses it for a few minutes.", bundle: LanguageManager.appBundle))
        }
    }
}

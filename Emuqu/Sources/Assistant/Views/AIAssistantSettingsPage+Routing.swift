// The routing section: which model answers, and the notice when no cloud
// provider may answer.

import SwiftUI

extension AIAssistantSettingsPage {
    /// Three-mode routing picker (not a binary toggle).
    /// Quick / Auto / Deep / Manual maps to RoutingMode.
    var routingSection: some View {
        Section {
            routingFields
        } header: {
            Text(String(localized: "AI routing", bundle: LanguageManager.appBundle))
        } footer: {
            routingFooter
        }
    }

    @ViewBuilder
    var routingFields: some View {
        routingModePicker
        if registry.activeProvider.id == .apple {
            routingCaption(settingsManager.settings.routingMode.blurb)
            noCloudProviderNotice
        } else {
            routingCaption(String(
                localized: "\(registry.activeProvider.id.displayName) is selected, so every turn goes to it and the routing mode has no effect.",
                bundle: LanguageManager.appBundle
            ))
        }
    }

    func routingCaption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Routing only acts while Apple Intelligence is the selected model
    /// (`TurnRouter.preTierDecision` sends every turn to a selected cloud
    /// model), so the picker is disabled otherwise rather than offering
    /// modes that would do nothing.
    var routingModePicker: some View {
        Picker(String(localized: "AI routing", bundle: LanguageManager.appBundle), selection: Bindable(settingsManager).settings.routingMode) {
            ForEach(RoutingMode.allCases) { mode in
                Text(mode.displayName).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .disabled(registry.activeProvider.id != .apple)
    }

    /// "Every mode answers on Apple Intelligence" holds only when no cloud
    /// model may take a turn at all: none available, switched on AND with an
    /// accepted data-sharing notice (`TurnRouter` routes to consented clouds
    /// only). A saved key alone is not enough.
    @ViewBuilder
    var noCloudProviderNotice: some View {
        if settingsManager.settings.routingMode != .manual, !anyCloudMayAnswer {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                noCloudProviderText
            }
        }
    }

    private var anyCloudMayAnswer: Bool {
        let consent = dependencies.providers.providerConsentTracker
        return registry.allProviders.contains { provider in
            provider.id != .apple && provider.isAvailable && registry.isEnabled(provider.id)
                && !consent.requiresConsent(provider.id)
        }
    }

    var noCloudProviderText: some View {
        Text(String(localized: "No cloud model is set up, so every mode answers on Apple Intelligence.", bundle: LanguageManager.appBundle))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    var routingFooter: some View {
        Text(String(localized: """
            Routing applies while Apple Intelligence is the selected model. In Quick, Auto and Deep, voice \
            turns and web searches go to a cloud model whose \
            data-sharing notice you've accepted, if you have one. Manual keeps every turn on the selected model. \
            If the model a turn goes to fails, Auto and Deep may answer with another model whose notice you've \
            accepted, and Quick with Apple Intelligence; Manual and a selected cloud model never switch.
            """, bundle: LanguageManager.appBundle))
    }
}

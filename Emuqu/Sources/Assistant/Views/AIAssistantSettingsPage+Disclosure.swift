// The disclosure section at the foot of the page.

import SwiftUI

extension AIAssistantSettingsPage {
    var disclosureSection: some View {
        Section {
            Text(String(
                localized: "AI responses are informational coaching from the data this app collected. They are not medical diagnosis or treatment. For health decisions, talk to a qualified clinician.",
                bundle: LanguageManager.appBundle
            ) + " " + String(
                localized: "Emuqu screens questions and replies on this device for medical red flags and points you to a clinician, but it cannot control what those services do with your data or everything they say. Long-press any reply to report it.",
                bundle: LanguageManager.appBundle
            ))
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text(String(localized: "Disclosure", bundle: LanguageManager.appBundle))
        }
    }
}

// The input area: what it offers for the selected model, the setup bar, or
// `ChatInputBar`.
//
// The input bar and mic button live in `ChatInputBar`
// (AssistantChatSupport.swift) — keeping the input-owning state in a
// child view stops every keystroke from re-rendering the parent's chat
// ScrollView. The parent mounts it via `chatInputBar`.

import SwiftUI
import UniformTypeIdentifiers

extension AssistantChatView {
    /// What the input area offers for the selected model.
    var inputMode: FloInputMode {
        FloInputMode.resolve(activeProviderAvailable: registry.activeProviderAvailable, appleSelected: isAppleActive)
    }

    var isAppleActive: Bool {
        registry.activeProvider.id == .apple
    }

    /// Kept out of `body`: nested inside it, the closures and four
    /// parameters push the type-checker past its complexity limit.
    @ViewBuilder
    var chatInputBar: some View {
        if inputMode == .setup {
            setupInputBar
        } else {
            connectedInputBar
        }
    }

    /// With no model, chips and a text field would do nothing. An empty chat
    /// shows the setup screen in the transcript; with earlier messages on
    /// screen, this bar carries the same way in.
    @ViewBuilder
    private var setupInputBar: some View {
        if !viewModel.turns.isEmpty {
            Button { floSettingsPresented = true } label: {
                Label(String(localized: "Set up Flo", bundle: LanguageManager.appBundle), systemImage: "key")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .padding(12)
        }
    }

    private var connectedInputBar: some View {
        ChatInputBar(
            composerState: viewModel.composerState,
            isAppleActive: isAppleActive,
            audioSession: dependencies.services.audioSessionCoordinator,
            cueAudio: dependencies.collection.backgroundAudioManager,
            onSend: { viewModel.send(text: $0) },
            onSendPrefab: { viewModel.send(prefab: $0) }
        )
    }
}

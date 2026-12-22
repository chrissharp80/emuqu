// The bar above the transcript and its stop-generating button.

import SwiftUI
import UniformTypeIdentifiers

extension AssistantChatView {
    var topBar: some View {
        HStack {
            Spacer()
            stopGeneratingButton
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var stopGeneratingButton: some View {
        if viewModel.isStreaming {
            Button {
                viewModel.cancel()
            } label: {
                Label(String(localized: "Stop", bundle: LanguageManager.appBundle), systemImage: "stop.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            .accessibilityLabel(String(localized: "Stop generating", bundle: LanguageManager.appBundle))
            .accessibilityHint(String(localized: "Cancel the current AI response", bundle: LanguageManager.appBundle))
        }
    }
}

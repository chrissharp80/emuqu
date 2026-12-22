// The error banner above the input bar and its dismiss button.

import SwiftUI
import UniformTypeIdentifiers

extension AssistantChatView {
    /// Persistent error banner. Rendering errors only
    /// inside the empty-state body means that once the user has any
    /// chat history a failed send (out of credits, 401, 429, network) silently
    /// drops — they sit watching for a response that never comes. This banner
    /// sits right above the input bar so any error from the last send is
    /// impossible to miss.
    /// Persistent error banner sitting between the transcript and
    /// the input bar. Shows the last error in red, with a Dismiss
    /// button so the user can clear it once seen. It shows with or without
    /// history, so it is the one place an error appears (the empty state
    /// does not repeat it).
    @ViewBuilder
    var errorBanner: some View {
        if let error = viewModel.errorMessage, !error.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .scaledFont(size: 13, weight: .semibold)
                errorText(error)
                Spacer()
                dismissErrorButton
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.red.opacity(0.12))
        }
    }

    private func errorText(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(error)
                .scaledFont(size: 13)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var dismissErrorButton: some View {
        Button {
            viewModel.clearError()
        } label: {
            Image(systemName: "xmark")
                .scaledFont(size: 12, weight: .semibold)
                .foregroundStyle(.secondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Dismiss error", bundle: LanguageManager.appBundle))
    }
}

// One Share button that opens the list of share and export choices in place.

import SwiftUI

/// A single "Share" button. Tapping it shows `options` beneath it and tapping
/// again hides them, so the screen carries one button instead of a row per
/// format. It always opens closed.
struct ShareOptionsDisclosure<Options: View>: View {
    let accessibilityID: String
    @ViewBuilder let options: () -> Options

    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            shareButton
            if open { options() }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var shareButton: some View {
        Button(action: toggle) { shareLabel }
            .buttonStyle(.plain)
            .accessibilityIdentifier(accessibilityID)
            .accessibilityValue(Text(open ? "Expanded" : "Collapsed", bundle: LanguageManager.appBundle))
    }

    private func toggle() {
        withAnimation(.easeInOut(duration: 0.2)) { open.toggle() }
    }

    private var shareLabel: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.and.arrow.up")
                .font(.headline)
                .foregroundStyle(AppTheme.primary)
            Text(String(localized: "Share", bundle: LanguageManager.appBundle))
                .font(.headline)
                .foregroundStyle(AppTheme.textPrimary)
            Spacer()
            Image(systemName: "chevron.down")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.textTertiary)
                .rotationEffect(.degrees(open ? 0 : -90))
        }
        .contentShape(Rectangle())
    }
}

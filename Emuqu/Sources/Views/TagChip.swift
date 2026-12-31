// One reading tag as a selectable chip.

import SwiftUI

/// The tag's colour marks the chip but never carries the text: coloured text
/// on its own tint, or white on a light hue, fails contrast for most tags.
struct TagChip: View {
    let tag: ReadingTag
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            Text(tag.displayName)
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .foregroundStyle(AppTheme.textPrimary)
                .background(Capsule().fill(tag.color.opacity(isSelected ? 0.35 : 0.12)))
                .overlay(Capsule().strokeBorder(isSelected ? tag.color : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

}

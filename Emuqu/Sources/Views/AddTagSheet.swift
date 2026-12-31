// The sheet that adds a reading tag: name and color, refusing a name already in use.

import SwiftUI
import UIKit

struct AddTagSheet: View {
    @Binding var tagName: String
    @Binding var tagColor: Color
    let onSave: () -> Void
    /// Names already shown by a tag; Save is refused for any of them,
    /// compared trimmed and case-insensitively.
    var existingTagNames: [String] = []
    @Environment(\.dismiss) private var dismiss

    private let presetColors: [Color] = [
        .red, .orange, .yellow, .green, .mint, .teal,
        .cyan, .blue, .indigo, .purple, .pink, .brown
    ]

    var body: some View {
        NavigationStack {
            Form {
                tagNameSection
                tagColorSection
                tagPreviewSection
            }
            .zenFormBackground()
            .navigationTitle(String(localized: "New Tag", bundle: LanguageManager.appBundle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { addTagToolbar }
        }
    }

    private var tagNameSection: some View {
        Section(String(localized: "Tag Name", bundle: LanguageManager.appBundle)) {
            TextField(String(localized: "Enter tag name", bundle: LanguageManager.appBundle), text: $tagName)
        }
    }

    private var tagColorSection: some View {
        Section(String(localized: "Color", bundle: LanguageManager.appBundle)) {
            tagColorGrid
        }
    }

    private var tagColorGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 12) {
            tagColorSwatches
        }
        .padding(.vertical, 8)
    }

    private var tagColorSwatches: some View {
        ForEach(Array(presetColors.enumerated()), id: \.offset) { index, color in
            tagColorSwatch(color, name: Self.presetColorNames[index])
        }
    }

    /// VoiceOver names for `presetColors`, in the same order: without them the
    /// swatches are unlabelled circles, chosen by colour alone.
    private static var presetColorNames: [String] {
        let b = LanguageManager.appBundle
        return [
            String(localized: "Red", bundle: b), String(localized: "Orange", bundle: b),
            String(localized: "Yellow", bundle: b), String(localized: "Green", bundle: b),
            String(localized: "Mint", bundle: b), String(localized: "Teal", bundle: b),
            String(localized: "Cyan", bundle: b), String(localized: "Blue", bundle: b),
            String(localized: "Indigo", bundle: b), String(localized: "Purple", bundle: b),
            String(localized: "Pink", bundle: b), String(localized: "Brown", bundle: b)
        ]
    }

    private func tagColorSwatch(_ color: Color, name: String) -> some View {
        Circle()
            .fill(color)
            .frame(width: 40, height: 40)
            .overlay(
                Circle()
                    .stroke(Color.primary, lineWidth: tagColor == color ? 3 : 0)
            )
            // 44pt touch target around the 40pt swatch.
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .onTapGesture {
                tagColor = color
            }
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityAddTraits(tagColor == color ? [.isButton, .isSelected] : .isButton)
    }

    private var tagPreviewSection: some View {
        Section(String(localized: "Preview", bundle: LanguageManager.appBundle)) {
            HStack {
                Spacer()
                Text(tagName.isEmpty ? String(localized: "Tag Name", bundle: LanguageManager.appBundle) : tagName)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    // Drawn the way TagChip draws a selected tag on the Record tab:
                    // primary text on a tint, which stays readable on yellow,
                    // mint or cyan where white text does not.
                    .background(Capsule().fill(tagColor.opacity(0.35)))
                    .foregroundStyle(AppTheme.textPrimary)
                Spacer()
            }
        }
    }

    @ToolbarContentBuilder
    private var addTagToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Cancel", bundle: LanguageManager.appBundle)) { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button(String(localized: "Save", bundle: LanguageManager.appBundle)) {
                onSave()
                dismiss()
            }
            .disabled(!canSave)
        }
    }

    /// A name with something in it once trimmed, and not one a tag already has.
    private var canSave: Bool {
        let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return !existingTagNames.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(trimmed) == .orderedSame }
    }
}

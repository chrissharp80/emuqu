// The sheet that picks a reading's tags, system and custom, and its rows.

import SwiftUI

struct TagPickerSheet: View {
    @Binding var selectedTags: Set<ReadingTag>
    let availableTags: [ReadingTag]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                systemTagsSection
                customTagsSection
            }
            .navigationTitle(String(localized: "Select Tags", bundle: LanguageManager.appBundle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { doneToolbar }
        }
    }

    @ViewBuilder
    private var customTagsSection: some View {
        let customTags = availableTags.filter { !$0.isSystem }
        if !customTags.isEmpty {
            Section(String(localized: "Custom Tags", bundle: LanguageManager.appBundle)) {
                customTagRows(customTags)
            }
        }
    }

    private func customTagRows(_ tags: [ReadingTag]) -> some View {
        ForEach(tags) { tag in
            tagRow(tag)
        }
    }

    private func tagRow(_ tag: ReadingTag) -> some View {
        TagRow(tag: tag, isSelected: selectedTags.contains(tag)) {
            toggleTag(tag)
        }
    }

    @ToolbarContentBuilder
    private var doneToolbar: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button(String(localized: "Done", bundle: LanguageManager.appBundle)) { dismiss() }
        }
    }

    private var systemTagsSection: some View {
        Section(String(localized: "System Tags", bundle: LanguageManager.appBundle)) {
            ForEach(ReadingTag.systemTags) { tag in
                tagRow(tag)
            }
        }
    }

    private func toggleTag(_ tag: ReadingTag) {
        selectedTags.toggle(tag)
    }
}

private struct TagRow: View {
    let tag: ReadingTag
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            rowContent
        }
        // The checkmark is the only sign of selection; VoiceOver needs it too.
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var rowContent: some View {
        HStack {
            Circle()
                .fill(tag.color)
                .frame(width: 12, height: 12)

            Text(tag.displayName)
                .foregroundColor(.primary)

            Spacer()

            checkmark
        }
    }

    @ViewBuilder
    private var checkmark: some View {
        if isSelected {
            Image(systemName: "checkmark")
                .foregroundColor(.blue)
                .accessibilityHidden(true)
        }
    }
}

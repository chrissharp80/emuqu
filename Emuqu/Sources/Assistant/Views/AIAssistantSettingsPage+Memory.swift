// The memory section: remembered and suggested facts, adding and forgetting
// them, and the auto-remember toggle.

import SwiftUI

extension AIAssistantSettingsPage {
    var memorySection: some View {
        Section {
            memoryFields
        } header: {
            Text(String(localized: "What the AI Remembers", bundle: LanguageManager.appBundle))
        } footer: {
            memoryFooter
        }
    }

    @ViewBuilder
    var memoryFields: some View {
        rememberedFactsList
        suggestedFactRows
        addFactRow
        forgetEverythingButton
        autoRememberToggle
    }

    @ViewBuilder
    var rememberedFactsList: some View {
        rememberedFactsBody
    }

    @ViewBuilder
    var rememberedFactsBody: some View {
        if facts.facts.isEmpty {
            noRememberedFactsText
        } else {
            rememberedFactRows
        }
    }

    var noRememberedFactsText: some View {
        Text(String(localized: "Nothing remembered yet. Long-press any chat message and tap “Remember this” to add it here, or type a new fact below.", bundle: LanguageManager.appBundle))
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    var rememberedFactRows: some View {
        ForEach(facts.facts) { fact in
            rememberedFactRow(fact)
        }
        .onDelete(perform: forgetFacts)
    }

    func rememberedFactRow(_ fact: UserFactsStore.Fact) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(fact.text)
                .font(.callout)
            Text(fact.createdAt.formatted(date: .abbreviated, time: .omitted))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    /// Resolves every offset to its fact's id before removing any, so a
    /// multi-row delete doesn't index into an array already shifted. A fact
    /// the store could not erase stays listed, and the page says so.
    func forgetFacts(at indexSet: IndexSet) {
        let ids = indexSet.map { facts.facts[$0].id }
        let removed = ids.map { facts.remove($0) }
        if removed.contains(false) { factChangeFailed = true }
    }

    /// What auto-remember found, each saved only when the user taps Keep;
    /// Discard drops it.
    var suggestedFactRows: some View {
        ForEach(facts.suggestions) { suggestion in
            suggestedFactRow(suggestion)
        }
    }

    func suggestedFactRow(_ suggestion: UserFactsStore.Fact) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Suggested from your chats", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(suggestion.text)
                .font(.callout)
            suggestionButtons(suggestion.id)
        }
    }

    /// Borderless, so each button in the row takes its own tap.
    func suggestionButtons(_ id: UUID) -> some View {
        HStack(spacing: 16) {
            Button(String(localized: "Keep", bundle: LanguageManager.appBundle)) { keepSuggestion(id) }
            Button(String(localized: "Discard", bundle: LanguageManager.appBundle), role: .destructive) { facts.dismissSuggestion(id) }
        }
        .buttonStyle(.borderless)
        .font(.callout)
    }

    /// A suggestion the store could not save stays listed, and the page says so.
    func keepSuggestion(_ id: UUID) {
        if facts.acceptSuggestion(id) == .notSaved { factChangeFailed = true }
    }

    /// The draft is cleared only once the fact is saved.
    func addDraftFact() {
        guard facts.add(newFactText, origin: .user, sensitivity: nil) != .notSaved else {
            factChangeFailed = true
            return
        }
        newFactText = ""
    }

    var addFactRow: some View {
        HStack {
            TextField(String(localized: "Add a fact (e.g., \"I'm training for a marathon\")", bundle: LanguageManager.appBundle), text: $newFactText, axis: .vertical)
                .lineLimit(1 ... 3)
            Button {
                addDraftFact()
            } label: {
                Image(systemName: "plus.circle.fill")
                    .foregroundStyle(UserFactsStore.normalizedKey(newFactText).isEmpty ? Color(.tertiaryLabel) : Color.accentColor)
            }
            .disabled(UserFactsStore.normalizedKey(newFactText).isEmpty)
            .accessibilityLabel(String(localized: "Add fact", bundle: LanguageManager.appBundle))
        }
    }

    /// Shown whenever anything is stored, set-aside copies of an older facts
    /// file included, even with no fact listed.
    @ViewBuilder
    var forgetEverythingButton: some View {
        if facts.hasAnythingToForget {
            Button(role: .destructive) {
                showClearFactsConfirm = true
            } label: {
                Label(String(localized: "Forget everything", bundle: LanguageManager.appBundle), systemImage: "trash")
            }
        }
    }

    var autoRememberToggle: some View {
        Toggle(isOn: Bindable(facts).autoExtractEnabled) {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Auto-remember things", bundle: LanguageManager.appBundle))
                    .font(.body)
                Text(String(localized: "After each chat, ask the model for new facts about you. Each one is listed here, and the AI remembers it only once you tap Keep. Free on Apple, a fraction of a cent on connected models.", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    var memoryFooter: some View {
        Text(String(localized: "These notes are added to every AI conversation so the assistant has context across sessions. Stored on this device only — never sent anywhere except the AI provider you're chatting with at the time.", bundle: LanguageManager.appBundle))
    }
}

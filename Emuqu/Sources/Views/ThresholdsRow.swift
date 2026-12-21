// The pre-flight coaching row for free-text threshold cues.

import CoreLocation
import MapKit
import SwiftUI

struct ThresholdsRow: View {
    @Bindable var plan: WorkoutPlanModel
    @State var plainText: String = ""
    /// Set when the last text tried could not be read as a cue; cleared as
    /// soon as the text changes.
    @State var cueUnrecognized = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Smart cues", bundle: LanguageManager.appBundle))
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.textSecondary)
            cueList
            cueEntryRow
            unrecognizedCueNote
        }
        .onChange(of: plainText) { _, _ in cueUnrecognized = false }
    }

    @ViewBuilder
    private var unrecognizedCueNote: some View {
        if cueUnrecognized {
            Text(String(localized: "Couldn't read that cue. Include a number with a time, distance, climb, grade or heart rate, as in the example.", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundStyle(AppTheme.wongAttentionText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var cueEntryRow: some View {
        HStack(spacing: 6) {
            TextField(String(localized: "e.g. tell me when 30 minutes have passed", bundle: LanguageManager.appBundle), text: $plainText, axis: .vertical)
                .lineLimit(1 ... 2)
                .font(.caption2)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(AppTheme.background.opacity(0.5)))
            addCueButton
        }
    }

    private var addCueButton: some View {
        Button {
            addThreshold()
        } label: {
            Image(systemName: "plus.circle.fill")
                .foregroundStyle(plainText.trimmingCharacters(in: .whitespaces).isEmpty
                    ? AppTheme.textTertiary
                    : AppTheme.fitnessAccent)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Add cue", bundle: LanguageManager.appBundle))
        .disabled(plainText.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    private var cueList: some View {
        ForEach(plan.selectedThresholds) { t in
            cueRow(t)
        }
    }

    private func cueRow(_ t: WorkoutThreshold) -> some View {
        HStack {
            Text(summary(of: t))
                .font(.caption2)
                .foregroundStyle(AppTheme.textPrimary)
            Spacer()
            removeCueButton(t)
        }
    }

    private func removeCueButton(_ t: WorkoutThreshold) -> some View {
        Button {
            plan.selectedThresholds.removeAll { $0.id == t.id }
        } label: {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(AppTheme.textTertiary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Remove cue", bundle: LanguageManager.appBundle))
    }

    /// Only text the cue engine can evaluate is saved. Unparsed text is not
    /// kept as a natural-language cue, since nothing would ever fire it.
    private func addThreshold() {
        let raw = plainText.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { return }
        guard let new = WorkoutThreshold.parsePlainText(raw) else {
            cueUnrecognized = true
            return
        }
        plan.selectedThresholds.append(new)
        plainText = ""
    }

    /// The cue as the user typed it; a cue saved without its text reads as
    /// the line the coach would speak when it fires. Every cue here came
    /// through `parsePlainText`, so none is a natural-language cue.
    private func summary(of t: WorkoutThreshold) -> String {
        if let cue = t.userCue, !cue.isEmpty { return cue }
        return t.defaultCue(currentValue: t.value)
    }
}

// The biometrics form's "Fill from Apple Health" section: its button, label and
// the feedback line after a fill.

import SwiftUI

extension BiometricsSettingsPage {
    /// Fill from Apple Health
    /// Pulls body weight, biological sex, and birthday from
    /// Apple Health when available, ONLY into fields that
    /// haven't been set manually. Doesn't overwrite anything
    /// the user has already entered. Reads are permission-
    /// scoped — denied reads silently return nil and the
    /// remaining fields still fill.
    var appleHealthFillSection: some View {
        Section {
            fillFromAppleHealthButton
            fillFeedbackText
        } footer: {
            Text("Pulls body weight, biological sex, and birthday from Apple Health. Only fills fields you haven't set manually — your overrides are never overwritten.", bundle: LanguageManager.appBundle)
        }
    }

    var fillFromAppleHealthButton: some View {
        Button {
            Task { await fillFromAppleHealth() }
        } label: {
            fillFromAppleHealthLabel
        }
        .disabled(isFillingFromHealthKit)
    }

    @ViewBuilder
    var fillFeedbackText: some View {
        if let feedback = fillFeedback {
            Text(feedback)
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    var fillFromAppleHealthLabel: some View {
        HStack {
            if isFillingFromHealthKit {
                ProgressView().padding(.trailing, 4)
            } else {
                Image(systemName: "heart.text.square.fill")
                    .foregroundStyle(.pink)
            }
            Text("Fill from Apple Health", bundle: LanguageManager.appBundle)
                .fontWeight(.medium)
            Spacer()
        }
    }
}

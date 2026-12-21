// A paused night's score preview: the data-saved note, header and metric cards.

import SwiftUI

extension RecordPanels {
    @ViewBuilder
    var pausedScorePreview: some View {
        VStack(spacing: 12) {
            pausedHeader

            pausedMetricCards

            dataSavedNote
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(.secondarySystemGroupedBackground))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(AppTheme.warning.opacity(0.5), lineWidth: 1.5)
                )
        )
    }

    private var dataSavedNote: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark.shield.fill")
                .font(.caption)
                .foregroundColor(AppTheme.sage)
            Text(String(localized: "Your data is saved", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.sageText)
        }
    }

    @ViewBuilder
    private var pausedMetricCards: some View {
        if let session = streamingLifecycle.pausedSession, let result = session.analysisResult {
            MorningPreviewCards.metrics(result)
        }
    }

    private var pausedHeader: some View {
        HStack {
            Image(systemName: "pause.circle.fill")
                .font(.title2)
                .foregroundColor(AppTheme.warning)
            pausedHeaderText
            Spacer()
        }
    }

    private var pausedHeaderText: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(localized: "Recording Paused", bundle: LanguageManager.appBundle))
                .font(.headline)
                .foregroundColor(AppTheme.textPrimary)
            if let pausedDate = streamingLifecycle.pausedSession?.pausedDate {
                Text("Paused \(pausedDate, style: .relative) ago", bundle: LanguageManager.appBundle)
                    .font(.caption)
                    .foregroundColor(AppTheme.textSecondary)
            }
        }
    }
}

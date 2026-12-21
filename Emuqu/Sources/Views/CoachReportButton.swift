// The Generate & Email Coach Report button and the line saying how the
// last request went.

import Charts
import CoreLocation
import MapKit
import MessageUI
import SwiftUI

/// "Generate & Email Coach Report". The render takes seconds and stages an
/// email draft when done. While it runs the button says the report is being
/// prepared and is disabled, so repeated taps cannot stage several drafts;
/// once the draft is staged the button works again and the line under it
/// says whether the PDF made it in, so a failed render can be retried.
struct CoachReportButton: View {
    @Environment(SettingsManager.self) private var settingsManager
    @Environment(\.dependencies) private var dependencies
    let session: HRVSession
    @Binding var progress: CoachReportProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: request) {
                label
            }
            .disabled(progress == .preparing)
            if let outcome {
                Text(outcome)
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
        }
    }

    /// Stages the draft once per tap and waits for the render: the button
    /// comes back when the draft is staged, so a report whose PDF failed can
    /// be asked for again.
    private func request() {
        guard progress != .preparing else { return }
        progress = .preparing
        let render = WorkoutRecorder.scheduleCoachReportEmail(
            for: session, settings: settingsManager.settingsSnapshot, services: WorkoutServices(dependencies)
        )
        Task {
            progress = .staged(withPDF: await render.value)
        }
    }

    private var outcome: String? {
        switch progress {
        case .idle, .preparing: nil
        case .staged(withPDF: true):
            String(localized: "The coach report email is ready.", bundle: LanguageManager.appBundle)
        case .staged(withPDF: false):
            String(localized: "The PDF couldn't be made, so the email has the summary only. Tap to try again.", bundle: LanguageManager.appBundle)
        }
    }

    private var label: some View {
        HStack {
            if progress == .preparing {
                ProgressView()
                Text(String(localized: "Preparing the coach report…", bundle: LanguageManager.appBundle))
            } else {
                Image(systemName: "envelope.fill")
                Text(String(localized: "Generate & Email Coach Report", bundle: LanguageManager.appBundle))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color.accentColor.opacity(0.15))
        .foregroundStyle(Color.accentColor)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

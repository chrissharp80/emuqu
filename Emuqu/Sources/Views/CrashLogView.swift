// The crash log screen: the previous crash report, its export and clearing.

import SwiftUI
import UIKit

struct CrashLogView: View {
    @Environment(\.dependencies) var dependencies
    @State private var crashLog: String = ""
    @State private var showingClearConfirm = false
    @Environment(\.dismiss) private var dismiss

    @ViewBuilder
    var body: some View {
        List {
            crashDetailsSection
            crashActionsSection
        }
        .zenFormBackground()
        .navigationTitle(String(localized: "Crash Report", bundle: LanguageManager.appBundle))
        .task { await loadCrashLog() }
        .alert(String(localized: "Delete Crash Report?", bundle: LanguageManager.appBundle), isPresented: $showingClearConfirm) {
            deleteCrashAlertActions
        } message: {
            Text(String(localized: "The crash report will be permanently deleted.", bundle: LanguageManager.appBundle))
        }
    }

    @ViewBuilder
    private var deleteCrashAlertActions: some View {
        Button(String(localized: "Cancel", bundle: LanguageManager.appBundle), role: .cancel) {}
        Button(String(localized: "Delete", bundle: LanguageManager.appBundle), role: .destructive) {
            dependencies.app.crashLogManager.clearPreviousCrash()
            dismiss()
        }
    }

    private var crashDetailsSection: some View {
        Section {
            if crashLog.isEmpty {
                Text(String(localized: "No crash log available", bundle: LanguageManager.appBundle))
                    .foregroundColor(AppTheme.textSecondary)
            } else {
                Text(crashLog)
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
            }
        } header: {
            Text(String(localized: "Crash Details", bundle: LanguageManager.appBundle))
        } footer: {
            if !crashLog.isEmpty {
                Text(String(localized: "Share this with the developer to help investigate the issue.", bundle: LanguageManager.appBundle))
            }
        }
    }

    @ViewBuilder
    private var crashActionsSection: some View {
        if !crashLog.isEmpty {
            Section {
                shareCrashButton

                deleteCrashButton
            }
        }
    }

    /// The scrubbed copy is written off the main thread when the button is
    /// tapped and deleted when the share sheet closes.
    private var shareCrashButton: some View {
        let manager = dependencies.app.crashLogManager
        return FileShareButton(title: CrashReportExport.title, makeFile: { try CrashReportExport.makeFile(from: manager) }, label: {
            Label(String(localized: "Share Crash Report", bundle: LanguageManager.appBundle), systemImage: "square.and.arrow.up")
        })
    }

    private var deleteCrashButton: some View {
        Button(role: .destructive) {
            showingClearConfirm = true
        } label: {
            Label(String(localized: "Delete Crash Report", bundle: LanguageManager.appBundle), systemImage: "trash")
        }
    }

    /// Not `.onAppear { crashLog = ...previousCrashLog ?? "" }`:
    /// `previousCrashLog` reads a file from disk; on a cold open that is a
    /// 10–50 ms main-thread block. This runs the read off-main and assigns
    /// once, back on MainActor.
    private func loadCrashLog() async {
        let crashLogManager = dependencies.app.crashLogManager
        let log = await Task.detached(priority: .userInitiated) {
            crashLogManager.previousCrashLog ?? ""
        }.value
        crashLog = log
    }
}

// The debug log screen: the in-app log, its export and clearing.

import SwiftUI
import UIKit

struct DebugLogView: View {
    @Environment(\.dependencies) var dependencies
    var logger: DebugLogger { dependencies.app.debugLogger }
    @State private var showingClearConfirm = false
    /// Set when Clear could not remove the log file.
    @State private var clearFailed = false

    var body: some View {
        logList
            .toolbar { debugLogToolbar }
            .alert(String(localized: "Clear Debug Logs?", bundle: LanguageManager.appBundle), isPresented: $showingClearConfirm) {
                Button(String(localized: "Cancel", bundle: LanguageManager.appBundle), role: .cancel) {}
                Button(String(localized: "Clear", bundle: LanguageManager.appBundle), role: .destructive) {
                    clearFailed = !dependencies.app.debugLogger.clear()
                }
            } message: {
                Text(String(localized: "This will delete all \(logger.entries.count) log entries. You can't undo this.", bundle: LanguageManager.appBundle))
            }
            .alert(String(localized: "Some logs couldn't be deleted. Try again.", bundle: LanguageManager.appBundle), isPresented: $clearFailed) {
                Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) {}
            }
    }

    private var logList: some View {
        List {
            ForEach(logger.entries.reversed()) { entry in
                logRow(entry)
            }
        }
        .zenFormBackground()
        .navigationTitle(String(localized: "Debug Logs", bundle: LanguageManager.appBundle))
    }

    private func logRow(_ entry: DebugLogger.LogEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            logRowHeader(entry)
            Text(entry.message)
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.primary)
        }
        .padding(.vertical, 2)
    }

    private func logRowHeader(_ entry: DebugLogger.LogEntry) -> some View {
        HStack {
            Text(entry.category)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundColor(.accentColor)
            Spacer()
            Text(entry.timestamp, style: .time)
                .font(.caption2)
                .foregroundColor(AppTheme.textSecondary)
        }
    }

    @ToolbarContentBuilder
    private var debugLogToolbar: some ToolbarContent {
        clearLogsToolbarItem
        exportLogsToolbarItem
    }

    private var clearLogsToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            Button(role: .destructive) {
                showingClearConfirm = true
            } label: {
                Text(String(localized: "Clear", bundle: LanguageManager.appBundle))
            }
        }
    }

    private var exportLogsToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            exportLogsButton
        }
    }

    /// The same export as Settings › Diagnostics: the log file is written when
    /// the button is tapped and deleted when the share sheet closes.
    private var exportLogsButton: some View {
        FileShareButton(title: DiagnosticLogExport.title, makeFile: { [logger] in try await DiagnosticLogExport.makeFile(logger: logger) }, label: {
            Label(String(localized: "Export Diagnostic Log", bundle: LanguageManager.appBundle), systemImage: "square.and.arrow.up")
        })
    }
}

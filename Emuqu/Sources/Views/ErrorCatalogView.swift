// The error catalog screen: the errors the app has recorded, their export and clearing.

import SwiftUI
import UIKit

@MainActor
struct ErrorCatalogView: View {
    @Environment(\.dependencies) var dependencies
    var logger: DebugLogger { dependencies.app.debugLogger }
    @State private var showingClearConfirm = false

    @ViewBuilder
    var body: some View {
        List {
            errorSummarySection
            errorListSection
        }
        .zenFormBackground()
        .navigationTitle(String(localized: "Error Catalog", bundle: LanguageManager.appBundle))
        .toolbar { exportErrorsToolbarItem }
        .alert(String(localized: "Clear All Errors?", bundle: LanguageManager.appBundle), isPresented: $showingClearConfirm) {
            clearErrorsAlertActions
        } message: {
            Text(String(localized: "This will permanently delete all \(logger.errorCatalog.count) error records.", bundle: LanguageManager.appBundle))
        }
    }

    @ViewBuilder
    private var clearErrorsAlertActions: some View {
        Button(String(localized: "Cancel", bundle: LanguageManager.appBundle), role: .cancel) {}
        Button(String(localized: "Clear \(logger.errorCatalog.count) Errors", bundle: LanguageManager.appBundle), role: .destructive) {
            let cleared = logger.errorCatalog.count
            dependencies.app.debugLogger.clearErrorCatalog()
            debugLog("[ErrorCatalog] Cleared \(cleared) errors")
        }
    }

    private var errorSummarySection: some View {
        // Always show count at top
        Section {
            HStack {
                Text(String(localized: "Total Errors", bundle: LanguageManager.appBundle))
                Spacer()
                Text("\(logger.errorCatalog.count)")
                    .foregroundColor(.red)
            }

            clearErrorsButton
        }
    }

    /// Inline rather than toolbar-only, for reliability.
    private var clearErrorsButton: some View {
        // Clear button inline for reliability
        Button(role: .destructive) {
            showingClearConfirm = true
        } label: {
            HStack {
                Image(systemName: "trash")
                Text(String(localized: "Clear All Errors", bundle: LanguageManager.appBundle))
            }
        }
        .disabled(logger.errorCatalog.isEmpty)
    }

    @ViewBuilder
    private var errorListSection: some View {
        if logger.errorCatalog.isEmpty {
            noErrorsPlaceholder
        } else {
            recentErrorsSection
        }
    }

    private var noErrorsPlaceholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .scaledFont(size: 48)
                .foregroundColor(.green)
            Text(String(localized: "No Errors Recorded", bundle: LanguageManager.appBundle))
                .font(.headline)
            Text(String(localized: "All systems running smoothly", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundColor(AppTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    private var recentErrorsSection: some View {
        Section(String(localized: "Recent Errors (newest first)", bundle: LanguageManager.appBundle)) {
            ForEach(logger.errorCatalog.suffix(100).reversed()) { entry in
                errorRow(entry)
            }
        }
    }

    private func errorRow(_ entry: DebugLogger.LogEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(entry.category)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.red)
                Spacer()
                Text(entry.timestamp, style: .date)
                    .font(.caption2)
                    .foregroundColor(AppTheme.textSecondary)
                Text(entry.timestamp, style: .time)
                    .font(.caption2)
                    .foregroundColor(AppTheme.textSecondary)
            }
            Text(entry.message)
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.primary)
                .lineLimit(3)
        }
        .padding(.vertical, 2)
    }

    private var exportErrorsToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) { exportErrorsButton }
    }

    /// The scrubbed catalog is built and written when the button is tapped
    /// and deleted when the share sheet closes.
    @ViewBuilder
    private var exportErrorsButton: some View {
        if !logger.errorCatalog.isEmpty {
            FileShareButton(title: ErrorCatalogExport.title, makeFile: { [logger] in try await ErrorCatalogExport.makeFile(from: logger) }, label: {
                Image(systemName: "square.and.arrow.up")
            })
        }
    }
}

import SwiftUI

// The reading's RR export: its beats as the Emuqu RR CSV, the same file
// Settings → Export Data writes for every session (`ExportDataView.rrCSVRows`).

extension MorningReanalysisControls {
    /// Writes this reading's CSV to tmp and opens it; `onFailure` receives
    /// the user-facing reason when there is no series or the write fails.
    /// The rows of a full night (tens of thousands of beats) are built and
    /// written on a detached task; the file name, which reads the view
    /// model, is made here first.
    func exportRRData(onFailure: @escaping @MainActor (String) -> Void) {
        let failure = String(localized: "Couldn't create the CSV file.", bundle: LanguageManager.appBundle)
        let session = vm.displaySession
        guard let series = session.rrSeries else {
            debugLog("[MorningResultsView] ERROR: No rrSeries in vm.displaySession", level: .error)
            return onFailure(failure)
        }
        debugLog("[MorningResultsView] Exporting RR data: \(series.points.count) points")
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(rrExportFilename())
        Task {
            let written = await Task.detached(priority: .userInitiated) {
                writeRRCSV(session, series: series, to: tempURL)
            }.value
            if written {
                exportURL = IdentifiableURL(url: tempURL)
            } else {
                onFailure(failure)
            }
        }
    }

    private func rrExportFilename() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd_HHmm"
        return "Emuqu_RR_\(formatter.string(from: vm.displaySession.startDate)).csv"
    }
}

// MARK: - File-scope helpers

/// Writes the session's rows under the export header to `url`; false
/// (logged) when the write throws. Off the main actor.
private func writeRRCSV(_ session: HRVSession, series: RRSeries, to url: URL) -> Bool {
    let csv = RRDataImporter.emuquRRExportHeader + "\n" + ExportDataView.rrCSVRows(for: session, series: series)
    do {
        try csv.write(to: url, atomically: true, encoding: .utf8)
        debugLog("[MorningResultsView] RR data exported to: \(url.path)")
        return true
    } catch {
        debugLog("[MorningResultsView] Failed to write RR data: \(error)")
        return false
    }
}

// GPX import: the file picker and Apple Health import sheets, and reading
// a picked GPX file into the archive off the main actor.

import Charts
import CoreLocation
import MapKit
import SwiftUI

extension FitnessTabView {
    func withFitnessImports(_ content: some View) -> some View {
        content
            .sheet(isPresented: $showHealthImport) { healthImportSheet }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.xml, .data],
                allowsMultipleSelection: false
            ) { result in
                handleImportResult(result)
            }
            .alert(String(localized: "Import", bundle: LanguageManager.appBundle), isPresented: Binding(
                get: { importMessage != nil },
                set: { if !$0 { importMessage = nil } }
            )) {
                Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) { importMessage = nil }
            } message: {
                if let m = importMessage { Text(m) }
            }
    }

    /// Handle a GPX file picked via `.fileImporter`. Parses → builds an
    /// HRVSession → writes to the archive so the imported workout appears
    /// in History. HR / cadence / altitude samples are reconstructed if the
    /// GPX had them (Strava / Garmin exports usually do).
    func handleImportResult(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            importGPX(from: url)
        case .failure(let error):
            importMessage = String(localized: "Couldn't open file: \(error.localizedDescription)", bundle: LanguageManager.appBundle)
        }
    }

    /// `.fileImporter` returns a security-scoped URL; the read must be wrapped
    /// in start/stopAccessingSecurityScopedResource. The file is read as a
    /// recorded workout (`GPXImporter.parseWorkout`): one with no timestamps
    /// is refused rather than dated to the moment of import. A GPX whose start time
    /// matches an archived workout (the same file twice, or Emuqu's own
    /// export) is not imported again — the same start-time check the Apple
    /// Health import uses — so it can't count twice in training load. The
    /// reported duration is capped at 48 h like the session's samples, so one
    /// bad timestamp can't print millions of minutes.
    ///
    /// The read, parse and archive write run on a detached task
    /// (`importGPXFile`), not the main actor; only the message lands here.
    private func importGPX(from url: URL) {
        let archive = collector.archive
        let starts = archive.store.entries.filter { $0.sessionType == .workout }.map(\.date)
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                Self.importGPXFile(url, archive: archive, existingStarts: starts)
            }.value
            switch outcome {
            case .duplicate:
                importMessage = String(localized: "This workout is already in your history, so it wasn't imported again.", bundle: LanguageManager.appBundle)
            case .imported(let sport, let dur, let points):
                collector.archiveSignal.notifyChanged()
                importMessage = String(localized: "Imported \(sport.localizedName) (\(dur) min, \(points) GPS points).", bundle: LanguageManager.appBundle)
            case .failed(let reason):
                importMessage = String(localized: "Import failed: \(reason)", bundle: LanguageManager.appBundle)
            }
        }
    }

    /// Reads the security-scoped file, parses it as a recorded workout,
    /// refuses one whose start matches `existingStarts`, and archives the
    /// rest. Off the main actor.
    nonisolated private static func importGPXFile(_ url: URL, archive: SessionArchive, existingStarts: [Date]) -> GPXImportOutcome {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let parsed = try GPXImporter.parseWorkout(data: try GPXImporter.readFile(at: url))
            guard !HealthWorkoutImporter.isAlreadyArchived(start: parsed.startDate, existingStarts: existingStarts) else { return .duplicate }
            _ = try archive.archive(GPXImporter.buildSession(from: parsed))
            let dur = try ImportedWorkoutBuilder.durationSeconds(from: parsed.startDate, to: parsed.endDate) / 60
            return .imported(sport: parsed.sport, minutes: dur, points: parsed.track.count)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

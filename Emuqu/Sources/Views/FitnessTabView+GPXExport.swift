// GPX download: finding the newest workout with a route, writing its file,
// the preview sheet, and handing the file to the system share sheet.

import Charts
import CoreLocation
import MapKit
import SwiftUI

extension FitnessTabView {
    func withGPXSheets(_ content: some View) -> some View {
        content
            // GPX preview sheet. Shows the decoded route
            // on a map + summary stats; "Send" inside the sheet opens
            // the system share once the preview has gone. Dismissing
            // without tapping Send deletes the .gpx file.
            .sheet(item: $gpxPreviewPayload, onDismiss: { presentPendingGPXShare() }, content: { gpxPreviewSheet($0) })
            .alert(String(localized: "Export", bundle: LanguageManager.appBundle), isPresented: Binding(
                get: { exportMessage != nil },
                set: { if !$0 { exportMessage = nil } }
            )) {
                Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) { exportMessage = nil }
            } message: {
                if let m = exportMessage { Text(m) }
            }
    }

    private func gpxPreviewSheet(_ payload: GPXPreviewPayload) -> some View {
        GPXPreviewSheet(payload: payload) { shareGPXAfterPreview(payload) }
    }

    /// Send tapped: note it and dismiss the preview. The share sheet is
    /// presented from the preview's `onDismiss`, once its dismissal has
    /// finished, rather than after a guessed delay.
    private func shareGPXAfterPreview(_ payload: GPXPreviewPayload) {
        gpxFile = payload.url
        gpxSendTapped = true
        gpxPreviewPayload = nil
    }

    /// Preview dismissed: after Send, the file goes to the system share sheet
    /// (`presentFileShareSheet`), which deletes it once it closes; after a
    /// plain dismissal, or with nothing to present from, it is deleted now.
    private func presentPendingGPXShare() {
        guard let file = gpxFile else { return }
        let send = gpxSendTapped
        gpxFile = nil
        gpxSendTapped = false
        guard send, let presenter = topmostPresenter() else {
            _ = attempt("FitnessTabView.removeUnsentGPX") { try FileManager.default.removeItem(at: file) }
            return
        }
        presentFileShareSheet(file, title: nil, from: presenter)
    }

    /// Trailing toolbar GPX download. Pulls the
    /// latest workout with a GPS polyline, writes it to a temp file
    /// via `GPXExporter`, and presents the share sheet. Generation is
    /// off-main; the share sheet trigger flips on the main actor.
    ///
    /// The user explicitly asked for a preview BEFORE the
    /// share sheet. The sheet shows the route on a map + summary stats; sharing
    /// happens from a Send button inside it. A direct-to-share flow
    /// gives users zero way to verify what they are about to send to Strava /
    /// WhatsApp / wherever.
    @MainActor
    func exportLatestGPX() async {
        let entries = recentWorkoutEntries()
        guard !entries.isEmpty else {
            exportMessage = String(localized: "No workouts yet. Record one to enable GPX export.", bundle: LanguageManager.appBundle)
            return
        }
        switch await latestTrackedWorkout(entries: entries) {
        case .none(let unreadable):
            exportMessage = Self.noTrackMessage(unreadable: unreadable)
        case .found(let session, let polyline, let unreadableNewer):
            await previewGPX(session: session, polyline: polyline, unreadableNewer: unreadableNewer)
        }
    }

    /// Why no route was found: none of the recent workouts has a GPS track,
    /// or some could not be read and none of the rest has one.
    private static func noTrackMessage(unreadable: Int) -> String {
        guard unreadable > 0 else {
            return String(localized: "None of your recent workouts have a GPS track. Indoor / treadmill workouts can't export GPX.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "\(unreadable) recent workouts couldn't be read, and none of the rest has a GPS track.", bundle: LanguageManager.appBundle)
    }

    /// Writes the route's GPX file and opens the preview.
    @MainActor
    private func previewGPX(session: HRVSession, polyline: Data, unreadableNewer: Int) async {
        let (track, urlOpt) = await Self.writeGPX(session: session, polyline: polyline)
        guard let url = urlOpt else {
            exportMessage = String(localized: "Couldn't decode GPS track for export.", bundle: LanguageManager.appBundle)
            return
        }
        gpxFile = url
        gpxSendTapped = false
        gpxPreviewPayload = GPXPreviewPayload(url: url, track: track, session: session, unreadableNewer: unreadableNewer)
    }

    /// Not `retrieveFullSessionAsync` x20
    /// sequentially: full retrieve decrypts + JSON-decodes the ENTIRE session
    /// including the rrSeries blob (overnight sessions ship 17K+ RR points =
    /// ~100 KB JSON each). 20 of those sequentially on slow flash + AES = 10–30 s
    /// of "down arrow waits forever." Lightweight retrieve skips rrSeries
    /// entirely (the polyline is on `workoutMetadata`, which the lightweight
    /// path keeps), and the lookup moves off the main actor so the UI doesn't
    /// block.
    @MainActor
    private func latestTrackedWorkout(entries: [SessionArchiveEntry]) async -> LatestRoute {
        let archive = collector.archive
        return await Task.detached(priority: .userInitiated) { () -> LatestRoute in
            Self.firstEntryWithPolyline(entries, archive: archive)
        }.value
    }

    /// How many recent workouts the GPX export looks through for a route.
    nonisolated static let gpxRecentWorkoutLimit = 20

    /// The newest of the last `gpxRecentWorkoutLimit` entries that carries a
    /// route, with how many newer ones could not be read. An unreadable
    /// workout is counted and the walk goes on: whether it had a route is
    /// unknowable, since the polyline is only in the decoded session.
    nonisolated static func firstEntryWithPolyline(
        _ entries: [SessionArchiveEntry],
        archive: SessionArchive
    ) -> LatestRoute {
        var unreadable = 0
        for entry in entries.prefix(gpxRecentWorkoutLimit) {
            guard let session = archive.retrieveLightweightOrLog(entry.sessionId, caller: "FitnessTabView.firstEntryWithPolyline") else {
                unreadable += 1
                continue
            }
            guard let polyline = session.workoutMetadata?.gpsPolyline, !polyline.isEmpty else { continue }
            return .found(session: session, polyline: polyline, unreadableNewer: unreadable)
        }
        return .none(unreadable: unreadable)
    }

    private static func writeGPX(session: HRVSession, polyline: Data) async -> ([CLLocation], URL?) {
        let startDate = session.startDate
        let duration = session.duration
        return await Task.detached(priority: .userInitiated) { () -> ([CLLocation], URL?) in
            let track = GPXExporter.decode(polyline: polyline, startDate: startDate, duration: duration)
            guard !track.isEmpty else { return ([], nil) }
            return (track, attempt("FitnessTabView.write") { try GPXExporter.writeToTempFile(session: session, track: track) })
        }.value
    }
}

// The Recap Card: the share row, rendering the 1080x1920 image with its
// route map, writing the PNG, and the alert when the render fails.

import Charts
import CoreLocation
import MapKit
import MessageUI
import SwiftUI
import UIKit

extension FitnessSummaryCards {
    /// Recap Card share button. Tap to render the
    /// 1080×1920 social artifact (recovery card + workout polyline) and present
    /// the system share sheet. The image generation is detached so the UI stays
    /// responsive; the route-map snapshotter is async by nature.
    @ViewBuilder
    var recapCardShareButton: some View {
        Button {
            Task { await generateRecapCard() }
        } label: {
            recapShareLabel
        }
        .buttonStyle(.plain)
        .disabled(recapGenerating)
        .sheet(isPresented: $recapSharePresented) {
            // Share filename: prefer the file URL so the
            // attachment shows as "emuqu-{sport}-{date}.png" in
            // Photos / Files / Mail / Strava rather than the iOS
            // auto-generated "Image" / "IMG_XXXX.png".
            if let url = recapImageURL {
                ShareSheet(activityItems: [url])
            } else if let img = recapImage {
                ShareSheet(activityItems: [img])
            }
        }
    }

    private var recapShareLabel: some View {
        HStack(spacing: 12) {
            if recapGenerating {
                ProgressView().scaleEffect(0.9)
            } else {
                Image(systemName: "rectangle.stack.fill")
                    .font(.title3)
                    .foregroundStyle(AppTheme.dustyRose)
                    .frame(width: 28)
            }
            recapShareText
            Spacer()
            if !recapGenerating {
                Image(systemName: "square.and.arrow.up")
                    .foregroundStyle(AppTheme.textTertiary)
            }
        }
    }

    private var recapShareText: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(recapGenerating
                ? String(localized: "Building card…", bundle: LanguageManager.appBundle)
                : String(localized: "Share Recap Card", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Text(String(localized: "Vertical 9:16 — Instagram Story / Reels ready", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    /// Render the workout RecapCard variant to a 1080×1920 PNG and
    /// present the share sheet. Runs on the main actor: `ImageRenderer` and
    /// the route-map overlay are main-actor APIs; only the map snapshot
    /// itself is produced asynchronously by MapKit. A render that yields no
    /// image raises the "Export failed" alert instead of ending silently.
    @MainActor
    func generateRecapCard() async {
        guard !recapGenerating else { return }
        recapGenerating = true
        defer { recapGenerating = false }
        let meta = session.workoutMetadata
        let mapImage = await renderTrackImage()
        // Closed while the map rendered: write no file for nobody to delete.
        guard reportShare.summaryOnScreen else { return }
        let card = recapCard(meta: meta, routeMap: mapImage)
        guard let img = card.renderImage() else {
            reportShare.error = String(localized: "Couldn't build recap card. Try again.", bundle: LanguageManager.appBundle)
            return
        }
        recapImage = img
        recapImageURL = writeRecapPNG(img, meta: meta)
        recapSharePresented = true
    }

    /// The workout variant of the recap card for this session.
    private func recapCard(meta: WorkoutMetadata?, routeMap: UIImage?) -> RecapCard {
        RecapCard(variant: .workout(
            distance: recapDistance(meta: meta),
            duration: recapDuration(),
            pace: recapPace(meta: meta),
            verdict: recapVerdict(meta: meta),
            summary: recapSummary(meta: meta),
            date: session.startDate,
            routeMap: routeMap
        ))
    }

    /// Seconds of active (un-paused) workout, floored at zero: the figure the
    /// summary hero shows (`WorkoutActiveTime`), so a paused workout's recap
    /// card carries the same duration and pace.
    private var recapActiveSeconds: TimeInterval {
        max(0, WorkoutActiveTime.seconds(metadata: session.workoutMetadata, wallClock: session.duration) ?? 0)
    }

    private func recapDuration() -> String {
        let secs = recapActiveSeconds
        guard secs > 0 else { return "—" }
        return LocalizedDuration.hoursMinutes(minutes: Int(secs / 60))
    }

    private func recapPace(meta: WorkoutMetadata?) -> String {
        let secs = recapActiveSeconds
        guard let m = meta?.distanceMeters, m > 0, secs > 0 else { return "—" }
        return UnitsPreferenceStore.current.formatPace(secondsPerMeter: secs / m) ?? "—"
    }

    /// Use `preferredTrainingLoad` so power-equipped sessions show
    /// their TSS instead of an HR-only estimate; every tier is on the TSS
    /// scale, so every one reads "Load".
    private func recapSummary(meta: WorkoutMetadata?) -> String {
        let anchors = WorkoutLoadRestingHR.anchors
        guard let load = meta?.preferredTrainingLoad(ftp: .current(settingsManager.settings), heartRate: anchors), load.value > 0 else { return "Emuqu" }
        // Round to match other load displays
        return "\(String(localized: "Load", bundle: LanguageManager.appBundle)) \(Int(load.value.rounded()))"
    }

    /// The route map for the recap card, nil without a track. MapKit takes
    /// the snapshot asynchronously; the polyline overlay is drawn on the main
    /// actor, where `RecapCard.renderRouteMap` is isolated.
    private func renderTrackImage() async -> UIImage? {
        guard !track.isEmpty else { return nil }
        let coords = track.map(\.coordinate)
        let starts = session.workoutMetadata?.gpsSegmentStarts(count: coords.count) ?? []
        return await RecapCard.renderRouteMap(coordinates: coords, segmentStarts: starts, tint: UIColor(AppTheme.primary))
    }

    /// Write to temp file with meaningful name so the share sheet
    /// doesn't auto-label it "Image". Sport name + date gives users a
    /// human-readable filename in Photos / Strava. The date is a machine
    /// format (POSIX locale, Gregorian calendar) whatever the language.
    private func writeRecapPNG(_ img: UIImage, meta: WorkoutMetadata?) -> URL? {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.calendar = Calendar(identifier: .gregorian)
        df.dateFormat = "yyyy-MM-dd"
        let sport = meta?.sport.rawValue ?? "workout"
        let stem = "emuqu-\(sport)-\(df.string(from: session.startDate))"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(stem).png")
        guard let pngData = img.pngData(), attempt("share.png.write", { try pngData.write(to: url) }) != nil else { return nil }
        return url
    }

    /// The alert for a failed recap-card render (kept out of `exportError`,
    /// which every export rebuild rewrites).
    func withRecapAlert(_ content: some View) -> some View {
        content
            .alert(String(localized: "Export failed", bundle: LanguageManager.appBundle), isPresented: reportShareErrorBinding) {
                Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) {}
            } message: {
                Text(reportShare.error ?? "")
            }
    }

    private var reportShareErrorBinding: Binding<Bool> {
        Binding(
            get: { reportShare.error != nil },
            set: { if !$0 { reportShare.error = nil } }
        )
    }
}

private func recapDistance(meta: WorkoutMetadata?) -> String {
    guard let m = meta?.distanceMeters, m > 0 else { return "—" }
    return UnitsPreferenceStore.current.formatDistance(meters: m)
}

private func recapVerdict(meta: WorkoutMetadata?) -> String {
    if let peak = meta?.samples?.compactMap({ $0.heartRate }).max() {
        return String(localized: "Peak HR \(peak)", bundle: LanguageManager.appBundle)
    }
    return String(localized: "Workout", bundle: LanguageManager.appBundle)
}

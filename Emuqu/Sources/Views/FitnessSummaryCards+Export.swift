// The Export card: the recap-card and PDF report rows, and the GPX, CSV and
// TCX files built in memory and written only when shared.

import Charts
import CoreLocation
import MapKit
import MessageUI
import SwiftUI
import UIKit

extension FitnessSummaryCards {
    /// `recapCardShareButton` is the Recap Card: a
    /// 1080×1920 social artifact built from the workout's distance / duration /
    /// pace + route polyline. Designed to be screenshot-worthy out of the box;
    /// this is the app's primary growth vector. Renders on tap (lazy because
    /// MKMapSnapshotter is async).
    ///
    /// `pdfShareButton` is the full visual PDF report — rendered on demand (the
    /// async MKMapSnapshotter call can take 1–2 s and would stall the
    /// export-file pre-generation path).
    var exportCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            exportHeader
            recapCardShareButton
            pdfShareButton
            gpxShareRow
            csvShareRow
            tcxShareRow
            exportErrorNote
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private var exportErrorNote: some View {
        if let err = exportError {
            Text(err)
                .font(.caption2)
                .foregroundStyle(.red)
        }
    }

    private var tcxShareRow: some View {
        shareRow(
            icon: "doc.text",
            title: "TCX",
            subtitle: "TrainingPeaks, Final Surge, Garmin Connect",
            export: tcxExport
        )
    }

    private var csvShareRow: some View {
        shareRow(
            icon: "tablecells",
            title: "CSV",
            subtitle: "Numbers, Excel, Google Sheets",
            export: csvExport
        )
    }

    private var gpxShareRow: some View {
        shareRow(
            icon: "map",
            title: "GPX",
            subtitle: "Strava, Garmin Connect, WorkOutDoors, Dropbox",
            export: gpxExport
        )
    }

    private var exportHeader: some View {
        HStack {
            Text(String(localized: "Export", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            Spacer()
            if !exportsReady {
                ProgressView()
                    .scaleEffect(0.7)
            }
        }
    }

    /// The workout's PDF report: opens the Reports screen on this workout's
    /// report, where it is previewed, emailed or copied as text. Its
    /// failures are shown there; the recap card's render failure keeps its
    /// own alert here.
    var pdfShareButton: some View {
        withRecapAlert(
            Button {
                reportRequest = ReportRequest(kind: .workout, sessionID: session.id)
            } label: {
                sharePDFLabel
            }
            .buttonStyle(.plain)
            .sheet(item: $reportRequest) { ReportsSheet(request: $0) }
        )
    }

    private var sharePDFLabel: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.richtext.fill")
                .font(.title3)
                .foregroundStyle(AppTheme.primary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Share PDF Report", bundle: LanguageManager.appBundle))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                Text(String(localized: "α1 centerpiece · route map · charts · splits", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            Spacer()
            Image(systemName: "square.and.arrow.up")
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    /// Share row for an export built in memory when the summary opened. The
    /// file is written only when the row is tapped and deleted when the share
    /// sheet closes (`FileShareButton`), so the GPS track and heart rate are
    /// not left in tmp. The sheet is presented straight from the topmost view
    /// controller: a `UIActivityViewController` in a SwiftUI `.sheet(item:)`
    /// hangs for 1–2 minutes cold-starting its extension scan. Disabled +
    /// dimmed until the background build finishes (usually <100ms, visible
    /// only for very long tracks).
    @ViewBuilder
    func shareRow(icon: String, title: String, subtitle: String, export: ExportFile.Pending?) -> some View {
        if let export {
            // The file itself is shared, so Strava / Garmin Connect /
            // TrainingPeaks — all of which register as handlers for .gpx /
            // .tcx — appear directly in the share sheet without the "More…"
            // dance. The title is what shows at the top of the system sheet;
            // keeping it short + recognisable ("Emuqu · Walk · 2.3 mi")
            // reads better than the raw filename.
            FileShareButton(title: previewTitle(title: title), iconName: icon, makeFile: { try export.write() }, label: {
                shareRowLabel(icon: icon, title: title, subtitle: subtitle)
            })
            .buttonStyle(.plain)
        } else {
            shareRowLabel(icon: icon, title: title, subtitle: subtitle)
                .opacity(0.4)
        }
    }

    /// Builds "Emuqu · Walk · 2.3 mi" — used as the SharePreview
    /// title so the share sheet shows a meaningful preview instead of the
    /// raw filename.
    func previewTitle(title: String) -> String {
        var parts: [String] = ["Emuqu"]
        if let sport = session.workoutMetadata?.sport { parts.append(sport.localizedName) }
        if let dist = session.workoutMetadata?.distanceMeters, dist > 0 {
            parts.append(UnitsPreferenceStore.current.formatDistance(meters: dist))
        }
        parts.append(title)
        return parts.joined(separator: " · ")
    }

    func shareRowLabel(icon: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(AppTheme.primary)
                .frame(width: 22)
            shareRowCaption(title: title, subtitle: subtitle)
            Spacer()
            Image(systemName: "square.and.arrow.up")
                .font(.subheadline)
                .foregroundStyle(AppTheme.primary)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(AppTheme.primary.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

@MainActor
private func shareRowCaption(title: String, subtitle: String) -> some View {
    VStack(alignment: .leading, spacing: 1) {
        Text(String(localized: "Share as \(title)", bundle: LanguageManager.appBundle))
            .font(.subheadline.weight(.medium))
            .foregroundStyle(AppTheme.textPrimary)
        Text(subtitle)
            .font(.caption2)
            .foregroundStyle(AppTheme.textTertiary)
            .lineLimit(1)
    }
}

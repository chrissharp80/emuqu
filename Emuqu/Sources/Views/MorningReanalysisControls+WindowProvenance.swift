// Where the analysis comes from: the scored window's clock times and the
// sleep segment it sits in.

import SwiftUI

extension MorningReanalysisControls {
    @ViewBuilder
    var provenanceView: some View {
        VStack(alignment: .leading, spacing: 4) {
            windowProvenanceRow
            segmentProvenanceRow
        }
    }

    /// Wall-clock times, so data gaps don't shift the displayed window.
    @ViewBuilder
    private var windowProvenanceRow: some View {
        let result = vm.displayResult
        if let startTime = result.windowStartMs, let endTime = result.windowEndMs,
           let series = vm.displaySession.rrSeries {
            let startDate = series.wallClockTime(forTMs: startTime)
            let endDate = series.wallClockTime(forTMs: endTime)
            provenanceRow(
                glyph: "waveform.path.ecg",
                text: String(localized: "Window: \(Self.clockTime(startDate)) – \(Self.clockTime(endDate))", bundle: LanguageManager.appBundle)
            )
        }
    }

    @ViewBuilder
    private var segmentProvenanceRow: some View {
        if let segmentLabel = vm.displayResult.analysisSegmentLabel {
            provenanceRow(
                glyph: "moon.stars",
                text: String(localized: "From: \(segmentLabel)", bundle: LanguageManager.appBundle)
            )
        }
    }

    /// A time of day in the app language.
    private static func clockTime(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(LanguageManager.appLocale))
    }
}

@MainActor
private func provenanceRow(glyph: String, text: String) -> some View {
    HStack(spacing: 4) {
        Image(systemName: glyph)
            .font(.caption2)
            .foregroundColor(AppTheme.textTertiary)
        Text(text)
            .font(.caption)
            .foregroundColor(AppTheme.textTertiary)
    }
}

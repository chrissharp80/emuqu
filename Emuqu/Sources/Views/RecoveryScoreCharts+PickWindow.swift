// The inline Pick Window control under the HRV chart: the slider that moves
// the preview band, its clock readout, Cancel, and re-analysis at the picked spot.

import Charts
import SwiftUI

extension RecoveryScoreCharts {
    // Inline Pick Window slider beneath the chart.
    // When the user picks "Pick Window" in the segmented
    // control above, this slot expands. Drag → updates
    // `previewWindowMs` → green preview band moves on the
    // chart in real time. Apply commits to reanalysis.
    @ViewBuilder
    var hrvPickWindowSlot: some View {
        if selectedWindowSegment == .pickWindow,
           let startMs = recordingStartMs,
           let endMs = recordingEndMs,
           endMs > startMs {
            inlinePickWindowControl(startMs: startMs, endMs: endMs)
                .padding(.top, 8)
        }
    }

    /// Preview-window date range derived from the slider
    /// state. 5-minute window centered on `previewWindowMs`. Returns
    /// nil when no preview is active.
    var previewWindowDateRange: (start: Date, end: Date, center: Date)? {
        guard let centerMs = previewWindowMs else { return nil }
        let halfMs: Int64 = 150_000  // 2.5 minutes
        let at = { (ms: Int64) in session.clockTime(forTMs: ms, series: rrSeries) }
        return (at(centerMs - halfMs), at(centerMs + halfMs), at(centerMs))
    }

    /// Clock-time string for the inline Pick Window label. A separate function
    /// so the @ViewBuilder above doesn't need to construct a
    /// DateFormatter inline (Swift's view builder forbids non-view
    /// statements like `f.dateStyle = .none` between `let` bindings).
    func pickWindowClockText(forMs ms: Int64) -> String {
        LocalizedDateFormat.string(from: session.clockTime(forTMs: ms, series: rrSeries), template: "jmm")
    }

    /// Inline replacement for the modal Pick Window sheet: a slider
    /// glued to the chart above. As the user drags, `previewWindowMs`
    /// moves and the chart redraws the preview band live, so the
    /// "line in the chart matches the slider" — the user's exact ask.
    @ViewBuilder
    func inlinePickWindowControl(startMs: Int64, endMs: Int64) -> some View {
        let mid = startMs + (endMs - startMs) / 2
        let currentMs = previewWindowMs ?? mid
        VStack(alignment: .leading, spacing: 8) {
            pickWindowReadout(startMs: startMs, currentMs: currentMs)
            Slider(
                value: Binding(
                    get: { Double(previewWindowMs ?? mid) },
                    set: { previewWindowMs = Int64($0) }
                ),
                in: Double(max(startMs, 0))...Double(max(endMs, startMs + 1)),
                step: 60_000
            )
            .disabled(isReanalyzing)
            pickWindowButtons
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(AppTheme.sectionTint)
        )
    }

    private func pickWindowReadout(startMs: Int64, currentMs: Int64) -> some View {
        let durationMin = Int(((Double(currentMs) - Double(startMs)) / 60_000).rounded())
        return HStack(alignment: .firstTextBaseline) {
            Text(verbatim: pickWindowClockText(forMs: currentMs))
                .scaledFont(size: 22, weight: .semibold, design: .rounded, monospacedDigit: true)
            Spacer()
            Text(String(localized: "\(durationMin) min in", bundle: LanguageManager.appBundle))
                .scaledFont(size: 12)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    private var pickWindowButtons: some View {
        HStack {
            Button(role: .cancel) {
                // Back to the segment left for Pick Window, without re-running
                // its analysis: Cancel never replaces the session's window.
                previewWindowMs = nil
                restoringSegment = true
                selectedWindowSegment = segmentBeforePick
            } label: {
                Text(String(localized: "Cancel", bundle: LanguageManager.appBundle)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            Button {
                runInlineReanalysis()
            } label: {
                Text(String(localized: "Analyze here", bundle: LanguageManager.appBundle)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isReanalyzing)
        }
    }

    /// An untouched slider (or one reset by the previous Analyze) sits at
    /// the recording midpoint with no preview set, so that is the target.
    /// One that stored nothing keeps the slider where it was and says so
    /// (`reanalysisFailed`), so Analyze can be tried again.
    private func runInlineReanalysis() {
        guard let onReanalyzeAt, let target = previewWindowMs ?? pickWindowMidpointMs else { return }
        windowChangedHere = true
        Task {
            isReanalyzing = true
            reanalysisFailed = false
            let stored = await onReanalyzeAt(target)
            if stored { previewWindowMs = nil }
            reanalysisFailed = !stored
            isReanalyzing = false
        }
    }

    /// Middle of the recording, where the Pick Window slider sits until moved.
    private var pickWindowMidpointMs: Int64? {
        guard let startMs = recordingStartMs, let endMs = recordingEndMs, endMs > startMs else { return nil }
        return startMs + (endMs - startMs) / 2
    }
}

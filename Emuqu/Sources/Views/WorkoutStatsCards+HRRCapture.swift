// The heart-rate-recovery capture in flight: the keep-the-strap-on banner,
// its countdown, and the status chip.

import Charts
import CoreLocation
import MapKit
import MessageUI
import SwiftUI

extension WorkoutStatsCards {
    /// When the HRR capture stopped (or would have): the session's end, or
    /// start + last sample offset for older sessions without an end date.
    var hrrStopDate: Date {
        session.endDate
            ?? session.workoutMetadata?.samples?.last.map { session.startDate.addingTimeInterval(Double($0.offsetSec)) }
            ?? session.startDate
    }

    /// What the HRR card shows: the workout's readings, or where this
    /// process's capture for it stands (`HRRCardState.resolve`).
    var hrrCardState: HRRCardState {
        HRRCardState.resolve(samples: hrrReadings, capture: hrrCapture)
    }

    /// Top-of-sheet "keep the strap on" banner. Renders ONLY while the
    /// HRR capture is in flight (no samples persisted yet AND we're within
    /// the capture window). Counts down so the user can see how much longer
    /// to wait; the check runs inside the 1 Hz timeline so the banner leaves
    /// on time without another redraw. A session whose window had already
    /// closed when the sheet rendered (an old or imported one) gets no
    /// timeline at all.
    @ViewBuilder
    var hrrCaptureBanner: some View {
        if session.workoutMetadata?.hrrSamples == nil,
           Date().timeIntervalSince(hrrStopDate) < Double(HRRSample.captureWindowSec) {
            let stoppedAt = hrrStopDate
            TimelineView(.periodic(from: stoppedAt, by: 1.0)) { ctx in
                hrrCountdownTick(now: ctx.date, stoppedAt: stoppedAt)
            }
        }
    }

    @ViewBuilder
    private func hrrCountdownTick(now: Date, stoppedAt: Date) -> some View {
        let remaining = HRRSample.captureWindowSec - Int(now.timeIntervalSince(stoppedAt))
        if remaining > 0 {
            hrrCountdownRow(remaining: remaining)
        }
    }

    private func hrrCountdownRow(remaining liveRemaining: Int) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "heart.text.square.fill")
                .font(.title3)
                .foregroundStyle(AppTheme.fitnessAccent)
            hrrCountdownText(remaining: liveRemaining)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(AppTheme.fitnessAccent.opacity(0.12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(AppTheme.fitnessAccent.opacity(0.4), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func hrrCountdownText(remaining: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(localized: "Keep your strap on for \(formatMMSS(remaining)) more", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Text(String(localized: "Capturing your heart rate recovery — drops at +1 min and +2 min after you stopped. Stand or sit still and let the strap finish.", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Status chip at the top-right of the HRR card. Four states:
    /// `capturing MM:SS` (countdown at `now`, which the card's 1-Hz timeline
    /// advances), `no signal` (capture failed), the reading's chip
    /// (`hrrReadingChip`), or `not captured` when readings came back with
    /// none at one minute.
    @ViewBuilder
    func hrrStatusChip(
        captureFinished: Bool,
        captureFailed: Bool,
        readingChip: (text: String, color: Color)?,
        now: Date
    ) -> some View {
        if !captureFinished {
            hrrCountdownChip(now: now)
        } else if captureFailed {
            Text(String(localized: "no signal", bundle: LanguageManager.appBundle))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
                .accessibilityLabel(Text(String(localized: "Heart rate recovery capture failed, no signal", bundle: LanguageManager.appBundle)))
        } else if let chip = readingChip {
            Text(chip.text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(chip.color)
        } else {
            Text(String(localized: "not captured", bundle: LanguageManager.appBundle))
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    /// Time left at `now` until the end of the capture window from
    /// `hrrStopDate`. The format is a localized key of its own (minutes and
    /// zero-padded seconds), so it is not `formatMMSS`.
    private func hrrCountdownChip(now: Date) -> some View {
        let captureEnd = hrrStopDate.addingTimeInterval(Double(HRRSample.captureWindowSec))
        let remaining = max(0, Int(captureEnd.timeIntervalSince(now)))
        return HStack(spacing: 4) {
            ProgressView().scaleEffect(0.7)
            Text(String(format: NSLocalizedString("capturing · %d:%02d", bundle: LanguageManager.appBundle, comment: ""), remaining / 60, remaining % 60))
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
                .monospacedDigit()
        }
        .accessibilityLabel(Text(String(localized: "Capturing heart rate recovery, \(remaining) seconds remaining", bundle: LanguageManager.appBundle)))
    }
}
